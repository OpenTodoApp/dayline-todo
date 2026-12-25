import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81, without a restore: the user types a `#project` that only the server has, made on another device a
/// moment ago. The text stays in the form until the project came with a sync and the user named it after that:
/// typed the name again, or chose the project. ``LiveRestoreNamesakeTests`` has the names that a server restore
/// gives to another project. Synthetic data only.
@Suite("A project typed by hand that only the server knows", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveServerOnlyProjectTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Forms = LiveRestoreShownQuickAddTests
    typealias Keys = LiveRestoreTypedProjectTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let forms = Forms()
    private static let title = Forms.title
    private static let new: ProjectID = "new"

    // MARK: - The new project

    /// Its name, and what the user types for it.
    struct Name: Sendable, CustomTestStringConvertible {
        var name: String
        var words: String
        var testDescription: String { "\(words) for \(name)" }

        static let attic = Name(name: "Attic", words: "#Attic")
        /// The start of one name only.
        static let begun = Name(name: "Attic", words: "#Att")
        static let severalWords = Name(name: "Attic Room", words: "#Attic Room")
        /// On this device it is short for "Reno".
        static let shortForAnother = Name(name: "Re", words: "#Re")
        static let all = [attic, begun, severalWords, shortForAnother]
    }

    /// Who reads the line: this device alone, as is the default, or the server as well.
    enum Reader: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case device, server
        var testDescription: String { rawValue }
    }

    /// The server has the project. This device gets it with the next sync.
    /// - Parameter owner: Another account that shares it; `nil` for the user's own.
    private static func add(_ name: String, sharedBy owner: String? = nil, to h: Harness) {
        if let owner {
            let entry = JSONValue.object([
                "projectId": .string(new.rawValue), "role": .string("admin"), "ownerId": .string(owner),
                "members": .array([
                    .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                    .object(["userId": .string(owner), "name": .string("Alex"), "role": .string("owner")]),
                ]),
            ])
            h.server.update { $0.memberships = ($0.memberships ?? []) + [entry] }
        }
        h.server.write("project", new.rawValue, "name", .string(name), ts: 3)
        h.server.write("project", new.rawValue, "position", .number(9), ts: 3)
    }

    /// The project comes to this device, and the window lists it.
    private static func sync(_ h: Harness, _ window: Window, _ repository: LiveRepository? = nil) async throws {
        try await Account.settle(h, repository)
        try await window.showsStored()
        try #require(window.lists.projects.project(new) != nil)
    }

    /// The server takes `words`, right after the title, for the project.
    private static func answer(_ words: String, as project: ProjectID = new, _ h: Harness) {
        let start = title.utf16.count + 1
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(title)","fields":{"project_id":"\(project.rawValue)"},"unmatched":[],"origin":null,
                 "chips":[{"kind":"project","text":"New","start":\(start),"end":\(start + words.utf16.count)}]}
                """
        }
    }

    private static func questions(_ h: Harness) -> Int { h.server.state.withLock { $0.quickAddParses.count } }

    /// Stands for the time that a save waits for the server: it ends when the test says so.
    private struct Limit: Sendable {
        private let ends = AsyncStream<Void>.makeStream()
        /// The time of one save is over, or will be as soon as it waits.
        func end() { ends.continuation.yield() }
        func sleep() async throws {
            for await _ in ends.stream { return }
            throw CancellationError()
        }
    }

    /// Quick Add of `window`. A line is read by `parseNow()` or a save.
    private func quickAdd(
        _ reader: Reader, _ h: Harness, _ window: Window, draft: QuickAddDraft? = nil, answers: Hold = Hold(),
        limit: Limit? = nil
    ) async throws -> QuickAddModel {
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let asking = LiveRevokedOpenFormTests.HeldAnswers(
            base: LocalFirstQuickAddParser(
                local: LocalQuickAddParser(repository: window.lists.repository, calendar: calendar, now: { now }),
                server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                mode: { .automatic }),
            hold: answers)
        let add = forms.quickAdd(
            window, draft: draft, parsing: reader == .server ? asking : nil,
            sleep: { duration in
                if let limit { try await limit.sleep() } else { try await Task.sleep(for: duration) }
            })
        // As when a user begins to type, it knows of the restores until then.
        try await forms.hears(add, h)
        return add
    }

    /// Deletes the line back to `words` and types it again, without a pause.
    private static func retype(_ words: String, in add: QuickAddModel) throws {
        let name = try #require(add.title.range(of: words))
        let rest = String(add.title[name.lowerBound...])
        Keys.delete(rest.count, in: add)
        Keys.type(rest, in: add)
    }

    /// The draft as the store gives it back after a relaunch.
    private static func relaunched(_ add: QuickAddModel) throws -> QuickAddDraft {
        try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
    }

    // MARK: - Where the text goes

    /// However often Add is pressed: nothing is written, nothing waits to be sent, the server gets nothing, and
    /// the form keeps the text and says that the project is unavailable. Not the Inbox, nor another project.
    private func expectWaiting(
        _ h: Harness, since before: Written, _ add: QuickAddModel, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let line = add.title
        for _ in 1...2 {
            #expect(await add.save() == false, note, sourceLocation: sourceLocation)
            #expect(add.failure == .projectUnavailable, note, sourceLocation: sourceLocation)
            #expect(add.title == line && add.savedTitle == title, note, sourceLocation: sourceLocation)
            #expect(add.isPresented && add.lastSaved == nil, note, sourceLocation: sourceLocation)
            #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
            #expect(add.projectName == nil && !add.isRecognised(.project), note, sourceLocation: sourceLocation)
        }
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        #expect(try await h.store.projectSnapshot(Self.new).isEmpty, note, sourceLocation: sourceLocation)
        #expect(try await h.outbox() == before.outbox, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
        let titles = h.server.taskIDs.compactMap { h.server.entity("task", $0)?["title"] }
        #expect(
            !titles.contains(.string(title)) && !titles.contains(.string(line)), note, sourceLocation: sourceLocation)
        // The user can type on.
        add.title += "x"
        #expect(add.title == line + "x", note, sourceLocation: sourceLocation)
        add.title.removeLast()
    }

    private func expectSaved(
        _ h: Harness, _ add: QuickAddModel, into project: ProjectID? = Self.new, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await forms.expectSaved(h, add, into: project, titled: title, note, sourceLocation: sourceLocation)
        #expect(await add.save() == false, note, sourceLocation: sourceLocation)
        try await Account.settle(h)
        let there = h.server.taskIDs.filter { h.server.entity("task", $0)?["title"] == .string(title) }
        #expect(there.count == 1, "Once", sourceLocation: sourceLocation)
    }

    // MARK: - Before the sync

    @Test("Before the sync the text stays in the form, also offline", arguments: Name.all, [false, true])
    func beforeSync(_ name: Name, isOffline: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add(name.name, to: h)
        Self.answer(name.words, h)
        let add = try await quickAdd(.server, h, window)
        Keys.type(Self.title + " " + name.words, in: add)
        #expect(Self.questions(h) == 0, "No key asks the server")
        await add.parseNow()
        #expect(Self.questions(h) == 1)
        if isOffline { h.server.update { $0.network = .offline } }
        let before = try await Written(h)

        try await expectWaiting(h, since: before, add)
        Keys.type(" today", in: add)
        try await expectWaiting(h, since: before, add, "Typed on, and saved at once")
        #expect(Self.questions(h) == 1, "A save asks nobody")
        await add.parseNow()
        try await expectWaiting(h, since: before, add, "Typed on, and read again")
    }

    @Test(
        "The name typed again before the sync still waits, also when it is saved before the server reads it",
        arguments: Name.all, [false, true])
    func typedAgainBeforeSync(_ name: Name, pauses: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add(name.name, to: h)
        Self.answer(name.words, h)
        let add = try await quickAdd(.server, h, window)
        Keys.type(Self.title + " " + name.words, in: add)
        await add.parseNow()
        let before = try await Written(h)
        #expect(await add.save() == false)

        try Self.retype(name.words, in: add)
        if pauses { await add.parseNow() }

        try await expectWaiting(h, since: before, add)
        try await Self.sync(h, window)
        try await expectWaiting(h, since: try await Written(h), add, "Typed before the sync")
        try Self.retype(name.words, in: add)
        try await expectSaved(h, add)
    }

    @Test(
        "Before the sync the user can choose the Inbox or another project", arguments: Name.all,
        [ProjectID?.none, "garden"])
    func chosenElsewhere(_ name: Name, _ project: ProjectID?) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add(name.name, to: h)
        Self.answer(name.words, h)
        let add = try await quickAdd(.server, h, window)
        Keys.type(Self.title + " " + name.words, in: add)
        await add.parseNow()
        #expect(await add.save() == false)

        add.shownProject = try project.map { id in try #require(add.projectOptions.first { $0.id == id }).shown }

        #expect(add.failure == nil)
        try await expectSaved(h, add, into: project, titled: Self.title + " " + name.words)
    }

    // MARK: - Add before the server answered

    /// When Add is pressed.
    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case beforeThePause = "before typing paused"
        case whileAsked = "while the server is asked"
        var testDescription: String { rawValue }
    }

    @Test(
        "Add waits for the answer, and doesn't put the text into the Inbox or the form's shared project",
        arguments: Name.all, Moment.allCases)
    func pressedBeforeTheAnswer(_ name: Name, _ moment: Moment) async throws {
        for project in [ProjectID?.none, "garden"] {
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add(name.name, to: h)
            Self.answer(name.words, h)
            let answers = Hold()
            let add = try await quickAdd(.server, h, window, answers: answers, limit: Limit())
            if let project { add.present(in: .project(project)) }
            Keys.type(Self.title + " " + name.words, in: add)
            let before = try await Written(h)
            await answers.arm()
            let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
            if reading != nil { try await answers.reached() }
            let saving = Task { await add.save() }
            // Add asks when nobody has.
            try #require(await Account.eventually { Self.questions(h) == 1 })
            try await answers.reached()
            #expect(await Account.eventually { add.isSaving })
            #expect(try await Written(h) == before)
            await answers.release()

            #expect(await saving.value == false)
            await reading?.value
            try await expectWaiting(h, since: before, add, "opened in \(project?.rawValue ?? "Inbox")")
            #expect(Self.questions(h) == 1)
            try await Self.sync(h, window)
            try await expectWaiting(h, since: try await Written(h), add, "The sync sends nothing by itself")
            try Self.retype(name.words, in: add)
            try await expectSaved(h, add)
        }
    }

    /// Not "#Re": the device takes it for "Reno" if nobody says otherwise.
    @Test(
        "Without an answer in time the text stays too, also when the project came in between",
        arguments: [Name.attic, .begun, .severalWords], Moment.allCases)
    func answeredTooLate(_ name: Name, _ moment: Moment) async throws {
        for isOffline in [false, true] {
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add(name.name, to: h)
            Self.answer(name.words, h)
            let (answers, limit) = (Hold(), Limit())
            let add = try await quickAdd(.server, h, window, answers: answers, limit: limit)
            Keys.type(Self.title + " " + name.words, in: add)
            if isOffline { h.server.update { $0.network = .offline } } else { await answers.arm() }
            let before = try await Written(h)
            let reading = moment == .whileAsked ? Task { await add.parseNow() } : nil
            if isOffline { await reading?.value } else if reading != nil { try await answers.reached() }

            let saving = Task { await add.save() }
            // The answer is on its way back when the time is over. A request that is given up before that never gets
            // to the hold, which would then keep the next one for ever.
            if !isOffline {
                try await answers.reached()
                limit.end()
            }
            #expect(await saving.value == false)
            #expect(add.failure == .projectUnavailable && add.title == Self.title + " " + name.words)
            #expect(add.projectID == QuickAddModel.untoldProject)
            #expect(try await Written(h) == before)
            await answers.release()
            await reading?.value
            h.server.update { $0.network = .up }
            try await Self.sync(h, window)
            let synced = try await Written(h)
            #expect(add.isPresented && add.lastSaved == nil)
            for _ in 1...2 { #expect(await add.save() == false) }
            #expect(try await Written(h) == synced)
            #expect(try await h.store.projectSnapshot(Self.new).isEmpty)

            try Self.retype(name.words, in: add)
            try await expectSaved(h, add)
        }
    }

    // MARK: - After the sync

    @Test(
        "The sync, a new reading, typing on, a corrected letter and Add don't name the project, typing it again does",
        arguments: Name.all, Reader.allCases)
    func afterSync(_ name: Name, _ reader: Reader) async throws {
        // With and without a pause before the sync.
        for isRead in [false, true] {
            let note: Comment = "read before the sync: \(isRead)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add(name.name, to: h)
            Self.answer(name.words, h)
            let add = try await quickAdd(reader, h, window)
            Keys.type(Self.title + " " + name.words, in: add)
            if isRead { await add.parseNow() }
            try await Self.sync(h, window)
            let before = try await Written(h)

            // What the device alone had read shows no project, and is saved like that.
            if reader == .server || !isRead { try await expectWaiting(h, since: before, add, note) }
            await add.parseNow()
            try await expectWaiting(h, since: before, add, note)
            Keys.delete(1, in: add)
            Keys.type(String(name.words.suffix(1)), in: add)
            try await expectWaiting(h, since: before, add, note)
            for key in [" to", "day"] {
                Keys.type(key, in: add)
                await add.parseNow()
                try await expectWaiting(h, since: before, add, titled: Self.title + (key == " to" ? " to" : ""), note)
            }

            try Self.retype(name.words, in: add)
            #expect(add.failure == nil || add.failure == .projectUnavailable)
            try await expectSaved(h, add, note)
        }
    }

    @Test("A name that is finished after the sync was begun before it", arguments: Reader.allCases, [false, true])
    func finished(_ reader: Reader, isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add("Attic", to: h)
        Self.answer("#At", h)
        let add = try await quickAdd(reader, h, window)
        Keys.type(Self.title + " #At", in: add)
        if isRead { await add.parseNow() }
        try await Self.sync(h, window)
        let before = try await Written(h)
        Self.answer("#Attic", h)

        Keys.type("tic", in: add)

        try await expectWaiting(h, since: before, add)
        await add.parseNow()
        try await expectWaiting(h, since: before, add)
        try Self.retype("#Attic", in: add)
        try await expectSaved(h, add)
    }

    @Test(
        "An answer that comes after the sync is about words from before it", arguments: Name.all, [false, true])
    func lateAnswer(_ name: Name, typesOn: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add(name.name, to: h)
        Self.answer(name.words, h)
        let answers = Hold()
        let add = try await quickAdd(.server, h, window, answers: answers)
        Keys.type(Self.title + " " + name.words, in: add)
        await answers.arm()
        let reading = Task { await add.parseNow() }
        try await answers.reached()
        // Before the answer the form has what this device reads.
        #expect(add.projectID == (name.words == "#Re" ? "reno" : nil))
        try await Self.sync(h, window)
        let before = try await Written(h)

        if typesOn { Keys.type(" today", in: add) }
        await answers.release()
        await reading.value
        if typesOn { await add.parseNow() }

        try await expectWaiting(h, since: before, add)
        #expect(Self.questions(h) == (typesOn ? 2 : 1), "One question for each pause, and none for Add")
        try Self.retype(name.words, in: add)
        try await expectSaved(h, add)
    }

    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case menu
        /// The names below the line, with the insertion point back at the name.
        case suggestion
        var testDescription: String { rawValue }
    }

    @Test("Once it is here, the user can choose the project", arguments: Choice.allCases, Reader.allCases)
    func chosen(_ choice: Choice, _ reader: Reader) async throws {
        for (pauses, isRefusedFirst) in [(false, false), (true, false), (true, true)] {
            let note: Comment = "read after the choice: \(pauses), Add was pressed before: \(isRefusedFirst)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add("Attic", to: h)
            Self.answer("#Att", h)
            let add = try await quickAdd(reader, h, window)
            Keys.type(Self.title + " #Att", in: add)
            if reader == .server { await add.parseNow() }
            #expect(!add.projectOptions.contains { $0.id == Self.new }, "The menu can't offer it yet")
            try await Self.sync(h, window)
            Keys.type(" today", in: add)
            await add.parseNow()
            if isRefusedFirst { #expect(await add.save() == false, note) }

            switch choice {
            case .menu: add.shownProject = try #require(add.projectOptions.first { $0.id == Self.new }).shown
            case .suggestion:
                let suggestions = try #require(add.completion(caret: add.title.count - " today".count))
                _ = add.accept(try #require(suggestions.items.first { $0.name == "Attic" }), of: suggestions)
                Self.answer("#Attic", h)
            }

            #expect(add.failure == nil && add.projectID == Self.new && add.projectName == "Attic", note)
            if pauses { await add.parseNow() }
            // A choice in the menu leaves the words in the title.
            try await expectSaved(h, add, titled: Self.title + (choice == .menu ? " #Att" : ""), note)
        }
    }

    @Test("Add pressed twice after the name was typed again makes one task", arguments: Reader.allCases)
    func pressedTwice(_ reader: Reader) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add("Attic", to: h)
        Self.answer("#Attic", h)
        let add = try await quickAdd(reader, h, window)
        Keys.type(Self.title + " #Attic", in: add)
        if reader == .server { await add.parseNow() }
        try await Self.sync(h, window)
        #expect(await add.save() == false)
        try Self.retype("#Attic", in: add)

        let presses = [Task { await add.save() }, Task { await add.save() }]
        var saved = 0
        for press in presses {
            if await press.value { saved += 1 }
        }

        #expect(saved == 1)
        try await Account.settle(h)
        #expect(Lists.titlesOnServer(h, in: Self.new.rawValue) == [Self.title])
        #expect(try await h.store.projectSnapshot(Self.new).map(\.title) == [Self.title])
    }

    // MARK: - Closed and opened again

    /// The app ends before or after the line was read, and is opened before or after the sync.
    @Test("Opening the draft again doesn't name the project either", arguments: Name.all, Reader.allCases)
    func relaunched(_ name: Name, _ reader: Reader) async throws {
        for (isRead, opensLate) in [(false, false), (false, true), (true, false), (true, true)] {
            let note: Comment = "read before the app ended: \(isRead), opened after the sync: \(opensLate)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add(name.name, to: h)
            Self.answer(name.words, h)
            var add = try await quickAdd(reader, h, window)
            Keys.type(Self.title + " " + name.words, in: add)
            if isRead { await add.parseNow() }
            if opensLate { try await Self.sync(h, window) }
            add.invalidate()
            add = try await quickAdd(reader, h, window, draft: try Self.relaunched(add))
            if !opensLate { try await Self.sync(h, window) }
            let before = try await Written(h)

            if reader == .server { await add.parseNow() }
            try await expectWaiting(h, since: before, add, note)
            // Once more, now that both know the project.
            for _ in 1...2 {
                add.invalidate()
                add = try await quickAdd(reader, h, window, draft: try Self.relaunched(add))
                Keys.type(" today", in: add)
                await add.parseNow()
                try await expectWaiting(h, since: before, add, note)
                Keys.delete(" today".count, in: add)
            }

            try Self.retype(name.words, in: add)
            add.invalidate()
            add = try await quickAdd(reader, h, window, draft: try Self.relaunched(add))
            try await expectSaved(h, add, "Typed again, and only then closed once more; \(note)")
        }
    }

    @Test("A draft from before the window had its projects goes on to wait", arguments: [false, true])
    func relaunchedWithoutList(isLoadedLater: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.add("Attic", to: h)
        Self.answer("#Attic", h)
        let earlier = try await quickAdd(.server, h, window)
        Keys.type(Self.title + " #Attic", in: earlier)
        await earlier.parseNow()
        let draft = try Self.relaunched(earlier)
        earlier.invalidate()
        try await Self.sync(h, window)
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let projects = ProjectsModel(repository: h.repository, status: StatusModel(repository: h.repository))
        let add = QuickAddModel(
            repository: h.repository, projects: projects, store: InMemoryQuickAddDraftStore(draft: draft),
            parsing: LocalQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
            parseDelay: .seconds(3_600), calendar: calendar, now: { now })
        add.present(in: .inbox)
        if isLoadedLater { projects.apply(try await h.repository.currentProjects()) }

        try await expectWaiting(h, since: try await Written(h), add)
    }

    // MARK: - A server restored a moment ago

    /// The device can't know of the restore yet. The server's answer looks as for any new project.
    @Test("Nor does a server that was restored a moment ago name another owner's project", arguments: Name.all)
    func restoredServer(_ name: Name) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = try await quickAdd(.server, h, window)
        Keys.type(Self.title + " " + name.words, in: add)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.add(name.name, sharedBy: "u-other", to: h)
        Self.answer(name.words, h)
        await add.parseNow()

        try await expectWaiting(h, since: try await Written(h), add)
        try await Self.sync(h, window)
        try await forms.hears(add, h)
        let before = try await Written(h)
        #expect(await add.save() == false)
        Keys.type(" today", in: add)
        await add.parseNow()
        #expect(await add.save() == false)
        #expect(add.failure == .projectUnavailable && add.savedTitle == Self.title)
        #expect(try await Written(h) == before)
        try Self.retype(name.words, in: add)
        try await expectSaved(h, add)
    }

    // MARK: - An encrypted account

    #if canImport(CryptoKit)
    @Test("An encrypted account isn't asked before the project was named again", arguments: [false, true])
    func encrypted(isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Attic", in: add)
        if isRead { await add.parseNow() }
        Self.add("Attic", sharedBy: "u-other", to: h)
        try await Self.sync(h, window, repository)
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectWaiting(h, since: before, add)
        #expect(await asked.count == 0)
        try Self.retype("#Attic", in: add)
        #expect(await add.save())
        #expect(await asked.count == 1)
        #expect(try await h.store.projectSnapshot(Self.new).map(\.title) == [Self.title])
    }
    #endif

    // MARK: - What still works

    /// How the user names a project that this device has.
    struct Known: Sendable, CustomTestStringConvertible {
        var words: String
        var project: ProjectID = "garden"
        var testDescription: String { words }
        static let all = [
            Known(words: "#Garden"), Known(words: "#Gar"), Known(words: "#Reno", project: "reno"),
            Known(words: "#Re", project: "reno"),
        ]
    }

    @Test(
        "A project this device had takes the text, whatever else comes with a sync", arguments: Known.all,
        Reader.allCases)
    func known(_ known: Known, _ reader: Reader) async throws {
        for (isRead, isOffline) in [(false, false), (true, false), (false, true), (true, true)] {
            let note: Comment = "read before the sync: \(isRead), offline: \(isOffline)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.answer(known.words, as: known.project, h)
            let add = try await quickAdd(reader, h, window)
            Keys.type(Self.title + " " + known.words, in: add)
            if isRead { await add.parseNow() }
            if isOffline {
                h.server.update { $0.network = .offline }
            } else {
                Self.add("Attic", to: h)
                try await Self.sync(h, window)
            }
            Keys.type(" today", in: add)
            if isRead { await add.parseNow() }

            #expect(await add.save(), note)
            #expect(try await h.task(try #require(add.lastSaved?.task.id))?.projectID == known.project, note)
            h.server.update { $0.network = .up }
            try await Account.settle(h)
            #expect(Lists.titlesOnServer(h, in: known.project.rawValue).contains(Self.title), note)
        }
    }

    /// The list was not there yet, as at launch or in a panel that was just opened.
    /// Stored before that, the line doesn't say what there was, and waits for the name to be typed again.
    @Test("A name typed before the window had its projects means one of the first list", arguments: [false, true])
    func typedBeforeTheList(isStored: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let projects = ProjectsModel(repository: h.repository, status: StatusModel(repository: h.repository))
        func quickAdd(_ draft: QuickAddDraft? = nil) -> QuickAddModel {
            let add = QuickAddModel(
                repository: h.repository, projects: projects, store: InMemoryQuickAddDraftStore(draft: draft),
                parsing: LocalQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                parseDelay: .seconds(3_600), calendar: calendar, now: { now })
            add.present(in: .inbox)
            return add
        }
        var add = quickAdd()
        Keys.type(Self.title + " #Garden", in: add)
        if isStored {
            add.invalidate()
            add = quickAdd(try Self.relaunched(add))
        }
        #expect(!projects.hasLoaded)
        projects.apply(try await h.repository.currentProjects())
        Self.add("Attic", to: h)
        try await Account.settle(h)
        projects.apply(try await h.repository.currentProjects())
        Keys.type(" today", in: add)

        if isStored {
            try await expectWaiting(h, since: try await Written(h), add)
            try Self.retype("#Garden", in: add)
        }
        try await expectSaved(h, add, into: "garden")
    }

    @Test("A stored draft whose words were read goes where they said, also when other projects came since")
    func storedAndRead() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let earlier = forms.quickAdd(window)
        Keys.type(Self.title + " #Garden", in: earlier)
        await earlier.parseNow()
        let draft = try Self.relaunched(earlier)
        earlier.invalidate()
        Self.add("Attic", to: h)
        try await Self.sync(h, window)

        let add = forms.quickAdd(window, draft: draft)
        #expect(add.projectID == "garden" && add.projectName == "Garden")
        Keys.type(" today", in: add)
        try await expectSaved(h, add, into: "garden")
    }

    /// Only whether there are other projects by now is stored, not which. A window that was open all the time knows.
    @Test(
        "A stored line that was not read asks again only if projects came or went before its window opened",
        arguments: [false, true], [false, true])
    func storedUnread(othersCame: Bool, isRelaunched: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        var window = try await Window(Lists.session(h))
        defer { window.close() }
        let earlier = forms.quickAdd(window)
        Keys.type(Self.title + " #Garden", in: earlier)
        let draft = try Self.relaunched(earlier)
        earlier.invalidate()
        if othersCame {
            Self.add("Attic", to: h)
            try await Self.sync(h, window)
        }
        if isRelaunched {
            window.close()
            window = try await Window(Lists.session(h))
        }

        let add = forms.quickAdd(window, draft: draft)
        if othersCame, isRelaunched {
            try await expectWaiting(h, since: try await Written(h), add)
            try Self.retype("#Garden", in: add)
        }
        try await expectSaved(h, add, into: "garden")
    }

    @Test("A name that nobody knows is still text of an Inbox task", arguments: Reader.allCases, [false, true])
    func unknown(_ reader: Reader, isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        h.server.update {
            $0.quickAddAnswer =
                #"{"title":"Call the notary #Attic","fields":{},"unmatched":["Attic"],"origin":null,"chips":[]}"#
        }
        let add = try await quickAdd(reader, h, window)
        Keys.type(Self.title + " #Attic", in: add)
        if isRead {
            await add.parseNow()
            #expect(add.projectHint?.reason == .noProject)
        }
        try await expectSaved(h, add, into: nil, titled: Self.title + " #Attic")
    }

    @Test("A project that got the typed name with the sync was here before", arguments: Reader.allCases, [false, true])
    func renamed(_ reader: Reader, isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        Self.answer("#Attic", as: "garden", h)
        let add = try await quickAdd(reader, h, window)
        Keys.type(Self.title + " #Attic", in: add)
        if isRead { await add.parseNow() }
        #expect(add.projectID == (isRead && reader == .server ? "garden" : nil))
        try await Keys.name(["garden": "Attic"], in: h)
        try await window.showsStored()
        #expect(await Account.eventually { window.lists.projects.name(for: "garden") == "Attic" })
        Keys.type(" today", in: add)

        try await expectSaved(h, add, into: "garden")
    }

    @Test("A project typed after it came takes the text at once", arguments: Name.all, Reader.allCases)
    func typedAfterSync(_ name: Name, _ reader: Reader) async throws {
        for isRead in [false, true] {
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            Self.add(name.name, to: h)
            Self.answer(name.words, h)
            let add = try await quickAdd(reader, h, window)
            Keys.type(Self.title, in: add)
            try await Self.sync(h, window)
            Keys.type(" " + name.words, in: add)
            if isRead {
                await add.parseNow()
                #expect(add.projectID == Self.new && add.isRecognised(.project))
            }
            try await expectSaved(h, add, "read before Add: \(isRead)")
        }
    }

    @Test("Another account that has the project isn't affected")
    func otherAccount() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let other = try await Lists.makeAccount(.sqlite)
        Self.add("Attic", to: h)
        Self.add("Attic", to: other)
        let window = try await Window(Lists.session(other))
        defer { window.close() }
        try await Self.sync(other, window)
        let add = try await quickAdd(.device, other, window)
        Keys.type(Self.title + " #Attic", in: add)
        try await expectSaved(other, add)
        #expect(Lists.titlesOnServer(h, in: Self.new.rawValue).isEmpty)
    }
}
