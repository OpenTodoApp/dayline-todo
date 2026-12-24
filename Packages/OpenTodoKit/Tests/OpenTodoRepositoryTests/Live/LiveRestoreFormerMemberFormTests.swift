import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81, with three accounts: `u-first` shares `reno` with this account and with `u-other`. The
/// restored server doesn't have the project. `u-other` sends its copy first and shares it with this
/// account, so the same IDs are another owner's project now. This account keeps nothing aside. Text
/// from a form that was open before was typed for the first owner's project, and must not go to the
/// other one unless the user chooses that.
extension LiveRestoreOpenFormTests {
    /// How the project comes to this device under its next owner.
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The first answer after the restore lists it already.
        case firstAnswer
        /// Answers without it come first.
        case afterGap
        /// The first owner had ended the access before the restore.
        case accessEndedBefore
        var testDescription: String { rawValue }
    }

    private func makeMember(_ kind: StoreKind) async throws -> Harness {
        try await makeAccount(kind, owner: "u-first")
    }

    /// The server comes back without `reno`, and then lists it as `owner`'s, with the same name and
    /// section.
    private static func takeOver(
        _ h: Harness, _ course: Course, owner: String = "u-other", generation: Int = 2,
        hearing repository: LiveRepository? = nil
    ) async throws {
        if course == .accessEndedBefore {
            h.server.update { $0.memberships = [] }
            try await settle(h, repository)
        }
        h.server.restoreEmptyBackup(generation: "generation-\(generation)")
        h.server.update { $0.memberships = [] }
        if course != .firstAnswer {
            try await settle(h, repository)
            #expect(try await h.store.read { try $0.project("reno") } == nil)
        }
        h.server.update { $0.memberships = [membership(owner: owner)] }
        h.server.write("project", "reno", "name", .string("reno"), ts: 2)
        h.server.write("project", "reno", "position", .number(1), ts: 2)
        writeSection(h)
        try await settle(h, repository)
        #expect(try await h.store.read { try $0.project("reno") }?.name == "reno")
        #expect(try await h.store.read { try $0.section("walls") }?.projectID == "reno")
    }

    /// The other owner's project has nothing of what was typed, and nothing else has it either.
    private func expectNothingSent(_ h: Harness, since before: Written) async throws {
        #expect(try await Written(h) == before)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent)
        #expect(h.server.taskIDs.isEmpty)
    }

    // MARK: - Quick Add

    @Test(
        "Former member: an open Quick Add writes nothing to the next owner's project, however often Add is pressed",
        arguments: Choice.allCases, Course.allCases)
    func formerMemberQuickAdd(_ choice: Choice, _ course: Course) async throws {
        for (kind, isScoped) in [(StoreKind.inMemory, false), (.sqlite, false), (.sqlite, true)] {
            let h = try await makeMember(kind)
            let model = try await quickAdd(h, isScoped: isScoped)
            await fill(model, choice)
            try await Self.takeOver(h, course)
            let before = try await Written(h)

            for _ in 1...2 {
                #expect(await model.save() == false)
                expectKept(model)
                #expect(model.attachedNotes == QuickAddNotes(Self.notes))
                try await hear(model, h)
                #expect(model.projectName == nil, "The other project is not named as the target")
                #expect(!model.isRecognised(.project))
            }
            try await expectNothingSent(h, since: before)
        }
    }

    @Test(
        "Former member: a Quick Add draft from before writes nothing after a relaunch",
        arguments: Choice.allCases, Course.allCases)
    func formerMemberDraft(_ choice: Choice, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: url) }
            await fill(try await quickAdd(h, store: FileQuickAddDraftStore(url: url)), choice)
            try await Self.takeOver(h, course)
            let before = try await Written(h)

            let model = try await quickAdd(h, repository: h.repository(), store: FileQuickAddDraftStore(url: url))
            #expect(model.presentRestoredDraft())
            await model.parseNow()
            #expect(await model.save() == false)

            expectKept(model)
            #expect(FileQuickAddDraftStore(url: url).load()?.savedTitle == Self.title)
            try await expectNothingSent(h, since: before)
        }
    }

    /// What an earlier version stored with a draft.
    enum Earlier: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// Not when its project was chosen.
        case noMark
        /// Only what was kept aside of the account's own then.
        case markWithoutOwners
        var testDescription: String { rawValue }
    }

    @Test(
        "Former member: a draft that an earlier version stored is read, and is from before the restore",
        arguments: Earlier.allCases, Choice.allCases)
    func formerMemberEarlierDraft(_ earlier: Earlier, _ choice: Choice) async throws {
        let h = try await makeMember(.sqlite)
        let filled = try await quickAdd(h)
        await fill(filled, choice)
        var fields = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(filled.draft)) as? [String: Any])
        for key in ["projectMark", "initialProjectMark"] {
            guard var mark = fields[key] as? [String: Any] else { continue }
            var value = try #require(mark["value"] as? [String: Any])
            let known: Set = ["generation", "guarded", "withheld"]
            value = value.filter { known.contains($0.key) }
            #expect(Set(value.keys) == known)
            mark["value"] = value
            fields[key] = earlier == .noMark ? nil : mark
        }
        let draft = try JSONDecoder().decode(
            QuickAddDraft.self, from: JSONSerialization.data(withJSONObject: fields))
        #expect(draft.savedTitle == Self.title)
        try await Self.takeOver(h, .afterGap)
        let before = try await Written(h)

        let model = try await quickAdd(h, store: InMemoryQuickAddDraftStore(draft: draft))
        #expect(model.presentRestoredDraft())
        #expect(await model.save() == false)

        expectKept(model)
        try await expectNothingSent(h, since: before)
    }

    @Test(
        "Former member: a restore right before the write keeps the draft out of the next owner's project",
        arguments: Choice.allCases, Course.allCases)
    func formerMemberBeforeWrite(_ choice: Choice, _ course: Course) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            let held = HeldStore(h.store)
            let model = try await quickAdd(h, repository: h.repository(store: held))
            await fill(model, choice)
            await held.hold.arm()
            let saving = Task { await model.save() }
            try await held.hold.reached()
            try await Self.takeOver(h, course)
            let before = try await Written(h)
            await held.hold.release()

            #expect(await saving.value == false)

            expectKept(model)
            try await expectNothingSent(h, since: before)
        }
    }

    @Test(
        "Former member: after the refusal the text goes where the user sends it, the next owner's project included",
        arguments: Choice.allCases, Next.allCases)
    func formerMemberChosenAgain(_ choice: Choice, _ next: Next) async throws {
        for course in Course.allCases {
            let h = try await makeMember(.sqlite)
            let model = try await quickAdd(h, isScoped: course == .afterGap)
            await fill(model, choice)
            try await Self.takeOver(h, course)
            #expect(await model.save() == false)
            try await hear(model, h)

            model.projectID = next.project

            #expect(model.failure == nil)
            #expect(model.projectName == next.project?.rawValue)
            #expect(await model.save())
            let id = try #require(model.lastSaved?.task.id)
            let task = try #require(try await h.task(id))
            #expect(task.title.hasPrefix(Self.title))
            #expect(task.notes == Self.notes)
            #expect(task.projectID == next.project)
            await h.repository.flush()
            #expect(try await h.outbox().isEmpty)
            #expect(h.server.entity("task", id.rawValue)?["title"] == .string(task.title))
        }
    }

    @Test(
        "Former member: a form opened in the next owner's project saves there, also after a relaunch",
        arguments: Choice.allCases, Course.allCases)
    func formerMemberOpenedAfterwards(_ choice: Choice, _ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let first = try await quickAdd(h)
        // Left empty before the restore, in the same place.
        first.present(in: .project("reno"))
        first.cancel()
        try await Self.takeOver(h, course)
        try await hear(first, h)

        for model in [first, try await quickAdd(h, repository: h.repository())] {
            for title in ["Buy paint", "Buy brushes"] {
                await choose(choice, in: model, title: title)
                #expect(await model.save())
                #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "reno")
            }
        }
    }

    @Test(
        "Former member: a save that failed before is not repeated in the next owner's project",
        arguments: Next.allCases, Course.allCases)
    func formerMemberFailedBefore(_ next: Next, _ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let held = HeldStore(h.store)
        let model = try await quickAdd(h, repository: h.repository(store: held))
        await fill(model, .opened)
        await held.hold.arm()
        let saving = Task { await model.save() }
        try await held.hold.reached()
        await held.hold.release(failing: LocalStoreError.corruptValue("synthetic"))
        #expect(await saving.value == false)
        #expect(model.failure?.needsAnotherTarget == false)
        try await Self.takeOver(h, course)
        let before = try await Written(h)

        #expect(await model.save() == false)
        expectKept(model)
        try await expectNothingSent(h, since: before)

        try await hear(model, h)
        model.projectID = next.project
        #expect(await model.save())
        #expect(try await Written(h).tasks.map(\.title) == [Self.title])
    }

    @Test(
        "Former member: a draft whose task was stored before never brings it into the next owner's project",
        arguments: [true, false], Course.allCases)
    func formerMemberStoredBefore(wasSent: Bool, _ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let first = try await quickAdd(h)
        await fill(first, .opened)
        var draft = first.draft
        if wasSent { draft.sent = draft }
        #expect(await first.save())
        await h.repository.flush()
        try await Self.takeOver(h, course)
        #expect(try await h.task(draft.taskID) == nil)
        let before = try await Written(h)

        let model = try await quickAdd(h, repository: h.repository(), store: InMemoryQuickAddDraftStore(draft: draft))
        await model.waitUntilReady()
        if model.isEdited {
            #expect(model.presentRestoredDraft())
            #expect(await model.save() == false)
            expectKept(model)
        }
        try await expectNothingSent(h, since: before)
        guard model.isEdited else { return }
        try await hear(model, h)
        model.projectID = "reno"
        #expect(await model.save())
        #expect(try await Written(h).tasks.map(\.title) == [Self.title])
    }

    // MARK: Whose project it is

    /// Who has the project after a further restore.
    enum Later: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case sameOwner, third, first
        var testDescription: String { rawValue }
        var owner: String {
            switch self {
            case .sameOwner: "u-other"
            case .third: "u-third"
            case .first: "u-first"
            }
        }
    }

    @Test(
        "Former member: a form for the next owner's project outlives a further restore only if the owner stays",
        arguments: Later.allCases, [Course.firstAnswer, .afterGap])
    func formerMemberFurtherRestore(_ later: Later, _ course: Course) async throws {
        for choice in Choice.allCases {
            let h = try await makeMember(.sqlite)
            try await Self.takeOver(h, .afterGap)
            let model = try await quickAdd(h)
            await fill(model, choice)
            try await Self.takeOver(h, course, owner: later.owner, generation: 3)
            let before = try await Written(h)

            guard later != .sameOwner else {
                #expect(await model.save(), "\(choice)")
                #expect(try await Written(h).tasks.map(\.title) == [Self.title], "\(choice)")
                continue
            }
            #expect(await model.save() == false, "\(choice)")
            expectKept(model)
            try await expectNothingSent(h, since: before)
        }
    }

    /// The project stays the same one.
    enum Same: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case atOnce, afterGap
        /// Without a restore.
        case transferred
        var testDescription: String { rawValue }
    }

    @Test(
        "Member: under the same owner, or given away without a restore, the project takes the draft",
        arguments: Choice.allCases, Same.allCases)
    func sameProject(_ choice: Choice, _ same: Same) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeMember(kind)
            let model = try await quickAdd(h)
            await fill(model, choice)
            switch same {
            case .atOnce: try await Self.takeOver(h, .firstAnswer, owner: "u-first")
            case .afterGap: try await Self.takeOver(h, .afterGap, owner: "u-first")
            case .transferred:
                h.server.update { $0.memberships = [Self.membership(owner: "u-other")] }
                try await Self.settle(h)
            }
            try await hear(model, h)

            #expect(model.projectName == "reno")
            #expect(await model.save())
            #expect(try await h.task(try #require(model.lastSaved?.task.id))?.projectID == "reno")
        }
    }

    @Test(
        "Former member: another project and another account take their drafts as ever, also offline",
        arguments: StoreKind.allCases)
    func formerMemberUnaffected(_ kind: StoreKind) async throws {
        let h = try await makeMember(kind)
        let other = try await makeMember(kind)
        let offline = try await quickAdd(other)
        await fill(offline, .opened)
        let garden = try await quickAdd(h)
        garden.present(in: .project("garden"))
        garden.title = Self.title
        try await Self.takeOver(h, .firstAnswer)
        other.server.update { $0.network = .offline }
        await other.repository.refresh()

        #expect(await garden.save())
        #expect(await offline.save())

        #expect(try await h.task(try #require(garden.lastSaved?.task.id))?.projectID == "garden")
        #expect(try await other.task(try #require(offline.lastSaved?.task.id))?.projectID == "reno")
    }

    // MARK: An encrypted session

    #if canImport(CryptoKit)
    @Test(
        "Former member: an encrypted session shows nobody the draft, and an earlier answer is not for the next owner",
        arguments: [Course.firstAnswer, .afterGap], [false, true])
    func formerMemberEncryptedSession(_ course: Course, isAsking: Bool) async throws {
        let h = try await makeMember(.sqlite)
        try await h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountBoundDatabase.encryptionMarker) }
        let asked = Asked()
        let session = UUID()
        let repository = LiveRepository(
            store: h.store, transport: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never, userID: "u-me",
            disclosureGate: SharedDisclosureGate(
                accountID: "home", server: URL(string: "https://opentodo.example.com")!, user: "u-me",
                presenter: asked, sessionID: { session }))
        await repository.refresh()
        let model = try await quickAdd(h, repository: repository)
        await fill(model, .opened)
        let restore: @Sendable () async throws -> Void = {
            try await Self.takeOver(h, course, hearing: repository)
        }
        if isAsking { await asked.duringNext(restore) } else { try await restore() }

        #expect(await model.save() == false)

        expectKept(model)
        #expect(await asked.count == (isAsking ? 1 : 0))
        #expect(try await Written(h).tasks.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(h.server.taskIDs.isEmpty)

        try await hear(model, h)
        model.projectID = "reno"
        #expect(await model.save())
        #expect(await asked.count == (isAsking ? 2 : 1), "The next owner's project is asked about by itself")
    }
    #endif

    // MARK: - Ramble

    @Test(
        "Former member: an open Ramble writes nothing for the next owner's project until the user chooses again",
        arguments: StoreKind.allCases, Course.allCases)
    func formerMemberRamble(_ kind: StoreKind, _ course: Course) async throws {
        let h = try await makeMember(kind)
        let model = ramble(h, repository: kind == .sqlite ? Self.scoped(h.repository) : nil)
        let id = try await fill(model)
        try await Self.takeOver(h, course)
        let before = try await Written(h)

        #expect(await model.save() == false)

        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(!model.canSave)
        #expect(model.proposals.map(\.title) == [Self.title, "Buy milk"])
        #expect(model.proposals.first?.projectID == "reno")
        try await expectNothingSent(h, since: before)

        model.setProject("reno", of: id)
        #expect(model.issues.isEmpty)
        #expect(await model.save())
        #expect(try await h.task(id)?.projectID == "reno")
        #expect(try await Written(h).tasks.map(\.title) == ["Buy milk", Self.title])
    }

    @Test(
        "Former member: a restore right before the write keeps Ramble's task out of the next owner's project",
        arguments: StoreKind.allCases, Course.allCases)
    func formerMemberRambleBeforeWrite(_ kind: StoreKind, _ course: Course) async throws {
        let h = try await makeMember(kind)
        let held = HeldStore(h.store)
        let model = ramble(h, repository: h.repository(store: held))
        let id = try await fill(model)
        await held.hold.arm()
        let saving = Task { await model.save() }
        try await held.hold.reached()
        try await Self.takeOver(h, course)
        await held.hold.release()

        #expect(await saving.value == false)

        #expect(try await h.task(id) == nil)
        #expect(model.proposals.map(\.id) == [id], "The Inbox task was stored")
        #expect(model.problem == .notStored(saved: 1, failed: 1))
        #expect(await model.save() == false)
        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(try await h.task(id) == nil)
    }

    @Test("Member: under the same owner an open Ramble saves as ever", arguments: [Course.firstAnswer, .afterGap])
    func sameOwnerRamble(_ course: Course) async throws {
        let h = try await makeMember(.sqlite)
        let model = ramble(h)
        let id = try await fill(model)
        try await Self.takeOver(h, course, owner: "u-first")
        #expect(await model.save())
        #expect(try await h.task(id)?.projectID == "reno")
    }
}
