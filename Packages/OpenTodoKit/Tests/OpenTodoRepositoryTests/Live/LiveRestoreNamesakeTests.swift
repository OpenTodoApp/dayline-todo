import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a `#project` is typed by hand, and a server restore takes that project away and brings another
/// owner's with the same name under an ID of its own. Typing on in the title doesn't make it the other one.
/// Typing the name again, or choosing the project, does. ``LiveRestoreTypedProjectTests`` has the same with one
/// ID for both. Synthetic data only.
@Suite("A project typed by hand before a server restore that brings a namesake", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreNamesakeTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Forms = LiveRestoreShownQuickAddTests
    typealias Keys = LiveRestoreTypedProjectTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written
    typealias Start = LiveRestoreShownTargetTests.Start

    private let forms = Forms()
    private static let title = Forms.title
    /// The other owner's project, named as `reno` was.
    private static let namesake: ProjectID = "reno-2"

    // MARK: - The restore

    /// The server lists the namesake as another owner's project `name`, from the next sync on.
    private static func list(_ h: Harness, as name: String = "Reno") {
        let id = namesake.rawValue
        let entry = JSONValue.object([
            "projectId": .string(id), "role": .string("admin"), "ownerId": .string("u-other"),
            "members": .array([
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                .object(["userId": .string("u-other"), "name": .string("Alex"), "role": .string("owner")]),
            ]),
        ])
        h.server.update { $0.memberships = ($0.memberships ?? []) + [entry] }
        h.server.write("project", id, "name", .string(name), ts: 3)
        h.server.write("project", id, "position", .number(1), ts: 3)
    }

    /// The server comes back without `reno` and with its namesake, and the device has synced.
    private static func restore(_ h: Harness, _ start: Start, as name: String = "Reno") async throws {
        if start == .memberAfterGap || start == .ownAfterGap {
            try await Account.restoreServer(h, .nothing)
        } else {
            h.server.restoreEmptyBackup(generation: "generation-2")
            h.server.update { $0.memberships = [] }
        }
        list(h, as: name)
        try await Account.settle(h)
        let stored = try await h.repository.currentProjects()
        try #require(stored.first { $0.id == namesake }?.name == name)
        try #require(!stored.contains { $0.id == "reno" })
    }

    /// The window and the form have heard of the restore.
    private func hears(_ window: Window, _ add: QuickAddModel, _ h: Harness) async throws {
        try await window.showsStored()
        try await forms.hears(add, h)
    }

    // MARK: - Where the text goes

    /// As for one ID, and the namesake has nothing of the text either.
    private func expectKept(
        _ h: Harness, since before: Written, _ add: QuickAddModel, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await forms.expectKept(h, since: before, add, titled: title, note, sourceLocation: sourceLocation)
        #expect(add.projectName == nil, "The namesake is not named as the target", sourceLocation: sourceLocation)
        #expect(!add.isRecognised(.project), note, sourceLocation: sourceLocation)
        #expect(try await h.store.projectSnapshot(Self.namesake).isEmpty, note, sourceLocation: sourceLocation)
        #expect(
            !h.server.taskIDs.contains { h.server.entity("task", $0)?["title"] == .string(title) }, note,
            sourceLocation: sourceLocation)
    }

    /// As ``expectKept``, for words of which nothing tells any more what they meant.
    private func expectUntold(
        _ h: Harness, since before: Written, _ add: QuickAddModel, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 1...2 {
            #expect(await add.save() == false, note, sourceLocation: sourceLocation)
            #expect(add.failure == .projectUnavailable, note, sourceLocation: sourceLocation)
            #expect(add.savedTitle == title && add.isPresented, note, sourceLocation: sourceLocation)
            #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
            #expect(add.projectName == nil && !add.isRecognised(.project), note, sourceLocation: sourceLocation)
        }
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        #expect(try await h.store.projectSnapshot(Self.namesake).isEmpty, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
        #expect(
            !h.server.taskIDs.contains { h.server.entity("task", $0)?["title"] == .string(title) }, note,
            sourceLocation: sourceLocation)
    }

    private func expectSaved(
        _ h: Harness, _ add: QuickAddModel, into project: ProjectID? = Self.namesake, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await forms.expectSaved(h, add, into: project, titled: title, note, sourceLocation: sourceLocation)
    }

    // MARK: - Typed next to the name

    @Test(
        "Typing next to the name doesn't make the project its namesake, typing the name again does",
        arguments: Keys.Edit.allCases, Start.allCases)
    func typedOn(_ edit: Keys.Edit, _ start: Start) async throws {
        // With and without a pause before the restore.
        for isRead in [false, true] {
            let note: Comment = "read before the restore: \(isRead)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Keys.type(Self.title + " #Reno", in: add)
            if isRead { await add.parseNow() }
            #expect(add.projectID == (isRead ? "reno" : nil))
            try await Self.restore(h, start)
            try await hears(window, add, h)
            let before = try await Written(h)

            edit.perform(in: add)

            try await expectKept(h, since: before, add, titled: edit.title, note)
            try Keys.retype(in: add)
            try await expectSaved(h, add, titled: edit.title, note)
        }
    }

    @Test(
        "Saved or read before the window has heard of the restore, the text stays in the form too",
        arguments: [false, true], Start.allCases)
    func notHeard(_ isRead: Bool, _ start: Start) async throws {
        for pauses in [false, true] {
            let note: Comment = "typed on after a pause: \(pauses)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Keys.type(Self.title + " #Reno", in: add)
            if isRead { await add.parseNow() }
            await window.cover()
            try await Self.restore(h, start)
            let before = try await Written(h)

            Keys.type(" today", in: add)
            if pauses { await add.parseNow() }
            #expect(await add.save() == false, note)

            #expect(add.projectID == "reno", note)
            try await window.uncover()
            try await forms.hears(add, h)
            try await expectKept(h, since: before, add, note)
        }
    }

    /// The line is read in the gap, too, when no project has the name.
    @Test("The text of a user who types through the restore stays in the form", arguments: Start.allCases)
    func throughTheRestore(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window, parseDelay: .milliseconds(250))
        Keys.type(Self.title + " #Reno", in: add)
        let typing = Task {
            for key in String(repeating: " or her office", count: 200) {
                Keys.type(String(key), in: add)
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
        try await Self.restore(h, start)
        try await hears(window, add, h)
        typing.cancel()
        await typing.value
        let before = try await Written(h)
        Keys.type(add.title.hasSuffix(" ") ? "too" : " too", in: add)

        let title = add.title.replacingOccurrences(of: " #Reno", with: "")
        try await expectKept(h, since: before, add, titled: title)
    }

    @Test("A name read as nothing while no project had it isn't the namesake's either", arguments: [false, true])
    func readInTheGap(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        try await Account.restoreServer(h, .nothing)
        try await hears(window, add, h)
        Keys.type(" to", in: add)
        await add.parseNow()
        #expect(add.projectID == (isRead ? "reno" : nil))
        Self.list(h)
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type("day", in: add)
        await add.parseNow()

        try await expectKept(h, since: before, add)
    }

    /// Another project of the owner can also come without a restore.
    @Test("A namesake that comes as the access to the project ends doesn't take the text", arguments: [false, true])
    func endedAccess(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        h.server.update { $0.memberships = [] }
        Self.list(h)
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectKept(h, since: before, add)
        try Keys.retype(in: add)
        try await expectSaved(h, add)
    }

    /// What a stored line says of the projects there were when it was typed.
    enum Remembered: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case read, unread
        /// Not read, and stored without the hash of the list: by an earlier version, or before the window had one.
        case unreadWithoutList
        var testDescription: String { rawValue }
    }

    /// No server was restored, so only the hash of the list (``QuickAddDraft/typedAmong``) tells that the project
    /// with the name can be another one.
    @Test(
        "A stored line isn't the namesake's either if the access ended and the app was started again since",
        arguments: Remembered.allCases, [false, true])
    func endedAccessThenRelaunched(_ line: Remembered, _ asksServer: Bool) async throws {
        // The window of the form can also have been open all the time.
        for isNewWindow in [true, false] {
            let note: Comment = "the window is a new one: \(isNewWindow)"
            let h = try await Lists.makeAccount(.sqlite)
            var window = try await Window(Lists.session(h))
            defer { window.close() }
            var draft = try await stored(window, isRead: line == .read)
            #expect(draft.typedAmong != nil && draft.projectID == (line == .read ? "reno" : nil))
            if line == .unreadWithoutList { draft.typedAmong = nil }
            h.server.update { $0.memberships = [] }
            Self.list(h)
            try await Account.settle(h)
            if isNewWindow {
                window.close()
                window = try await Window(Lists.session(h))
            } else {
                try await window.showsStored()
            }
            func opened(_ draft: QuickAddDraft) async throws -> QuickAddModel {
                let add =
                    asksServer
                    ? asking(h, window, "#Reno", Self.namesake, draft: draft) : forms.quickAdd(window, draft: draft)
                try await hears(window, add, h)
                return add
            }
            var add = try await opened(draft)
            #expect(!add.restoreMark.isAfterRestore(since: draft.typedMark), "No server was restored")
            #expect(window.lists.projects.name(for: Self.namesake) == "Reno")
            let before = try await Written(h)

            func expectStays(_ note: Comment) async throws {
                if line == .read {
                    try await expectKept(h, since: before, add, note)
                } else {
                    try await expectUntold(h, since: before, add, note)
                }
            }
            try await expectStays(note)
            Keys.type(" today", in: add)
            await add.parseNow()
            try await expectStays(note)
            // And when the app is started once more.
            draft = try Self.relaunched(add)
            #expect(draft.projectID != Self.namesake)
            add.invalidate()
            add = try await opened(draft)
            try await expectStays(note)

            try Keys.retype(in: add)
            try await expectSaved(h, add, note)
        }
    }

    /// The window lists only the projects of the workspace it shows.
    @Test(
        "Nor if another workspace was shown when the line was typed or opened again", arguments: [false, true],
        [false, true])
    func endedAccessElsewhere(_ isTypedElsewhere: Bool, _ endsAccess: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let spaces = [Workspace(id: "ws-own", name: "Own", isDefault: true), Workspace(id: "ws-other", name: "Other")]
        let directory = try JSONEncoder().encode(spaces)
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        func show(_ workspace: WorkspaceID, in window: Window) async throws {
            try #require(window.lists.repository as? WorkspaceScopedRepository).selection.choose(workspace)
            let isEmpty = workspace == "ws-other"
            try #require(await Account.eventually { window.lists.projects.projects.isEmpty == isEmpty })
        }
        var window = try await Window(Lists.session(h))
        defer { window.close() }
        let earlier = forms.quickAdd(window)
        Keys.type(Self.title, in: earlier)
        try #require(await Account.eventually { earlier.draft.workspace?.id == "ws-own" })
        if isTypedElsewhere { try await show("ws-other", in: window) }
        Keys.type(" #Reno", in: earlier)
        let draft = try Self.relaunched(earlier)
        #expect(draft.typedAmong != nil && draft.projectID == nil)
        earlier.invalidate()
        if endsAccess {
            h.server.update { $0.memberships = [] }
            Self.list(h)
        }
        try await Account.settle(h)
        window.close()
        window = try await Window(Lists.session(h))
        try await show("ws-other", in: window)

        let add = forms.quickAdd(window, draft: draft)
        #expect(await add.save() == false)
        #expect(await Account.eventually { add.workspaceFailure == .otherWorkspace })
        try await show("ws-own", in: window)
        try await hears(window, add, h)
        try #require(await Account.eventually { add.workspaceFailure == nil && add.failure == nil })

        if endsAccess {
            let before = try await Written(h)
            try await expectUntold(h, since: before, add)
            Keys.type(" today", in: add)
            await add.parseNow()
            try await expectUntold(h, since: before, add, "Typed on")
            try Keys.retype(in: add)
            try await expectSaved(h, add)
        } else {
            // Nothing came or went: it is the project it was.
            try await expectSaved(h, add, into: "reno")
        }
    }

    // MARK: - Names that no project had

    /// An account in which `#Reno` names nothing until the restore brings the namesake.
    private func accountWithoutReno(_ start: Start = .memberFirstAnswer) async throws -> Harness {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        try await Keys.name(["reno": "Flat"], in: h)
        return h
    }

    /// The project that has the name now can be the user's own or, as here, another owner's from the backup. The
    /// device can't tell which one was meant, and the user had seen neither when typing.
    @Test(
        "A name that no project had before the restore isn't the namesake's until it is typed again",
        arguments: Keys.Edit.allCases, [Start.memberFirstAnswer, .ownAfterGap])
    func unknownBefore(_ edit: Keys.Edit, _ start: Start) async throws {
        for isRead in [false, true] {
            let note: Comment = "read before the restore: \(isRead)"
            let h = try await accountWithoutReno(start)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Keys.type(Self.title + " #Reno", in: add)
            if isRead { await add.parseNow() }
            #expect(add.projectID == nil)
            try await Self.restore(h, start)
            try await hears(window, add, h)
            let before = try await Written(h)

            edit.perform(in: add)

            try await expectUntold(h, since: before, add, titled: edit.title, note)
            try Keys.retype(in: add)
            try await expectSaved(h, add, titled: edit.title, note)
        }
    }

    @Test("Added at once after the restore, an unknown name waits, or stays text if it was read as text before")
    func unknownAddedAtOnce() async throws {
        for isRead in [false, true] {
            let note: Comment = "read before the restore: \(isRead)"
            let h = try await accountWithoutReno()
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Keys.type(Self.title + " #Reno", in: add)
            if isRead { await add.parseNow() }
            try await Self.restore(h, .memberFirstAnswer)
            try await hears(window, add, h)
            if isRead {
                // As the form showed it: a task of the Inbox.
                try await expectSaved(h, add, into: nil, titled: Self.title + " #Reno", note)
            } else {
                try await expectUntold(h, since: try await Written(h), add, note)
                add.shownProject = try #require(add.projectOptions.first { $0.id == Self.namesake }).shown
                try await expectSaved(h, add, titled: Self.title + " #Reno", note)
            }
        }
    }

    /// The default of an ordinary account, with the parser it has.
    @Test("An unknown name isn't the namesake's when lines are read on this device only", arguments: [false, true])
    func unknownOnDeviceOnly(_ isRead: Bool) async throws {
        let h = try await accountWithoutReno()
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#Reno", Self.namesake, mode: .defaultValue)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .memberFirstAnswer)
        try await hears(window, add, h)
        let before = try await Written(h)

        for key in [" to", "day"] {
            Keys.type(key, in: add)
            await add.parseNow()
        }

        try await expectUntold(h, since: before, add)
        try Keys.retype(in: add)
        try await expectSaved(h, add)
        #expect(h.server.state.withLock { $0.quickAddParses.isEmpty })
    }

    /// How `#Reno` came into a draft whose workspace isn't shown while the restore is synced.
    enum Elsewhere: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case typedBefore, typedMeanwhile
        /// Typed before, and named by the server before the sync.
        case answeredBefore
        var testDescription: String { rawValue }
    }

    /// The window lists only the projects of the workspace it shows.
    @Test(
        "An unknown name isn't the namesake's either when another workspace was shown during the restore",
        arguments: Elsewhere.allCases)
    func unknownElsewhere(_ line: Elsewhere) async throws {
        let h = try await accountWithoutReno()
        let spaces = [Workspace(id: "ws-own", name: "Own", isDefault: true), Workspace(id: "ws-other", name: "Other")]
        let directory = try JSONEncoder().encode(spaces)
        try await h.store.write { try $0.setSyncMetadata(directory, for: "workspaces") }
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let selection = try #require(window.lists.repository as? WorkspaceScopedRepository).selection
        let isAnswered = line == .answeredBefore
        let add = isAnswered ? asking(h, window, "#Reno", Self.namesake) : forms.quickAdd(window)
        Keys.type(Self.title, in: add)
        try #require(await Account.eventually { add.draft.workspace?.id == "ws-own" })
        if line != .typedMeanwhile { Keys.type(" #Reno", in: add) }
        if isAnswered {
            h.server.restoreEmptyBackup(generation: "generation-2")
            h.server.update { $0.memberships = [] }
            Self.list(h)
            await add.parseNow()
            #expect(add.projectID == QuickAddModel.untoldProject)
        }
        selection.choose("ws-other")
        try #require(await Account.eventually { window.lists.projects.projects.isEmpty })
        if line == .typedMeanwhile { Keys.type(" #Reno", in: add) }
        if isAnswered { try await Account.settle(h) } else { try await Self.restore(h, .memberFirstAnswer) }
        #expect(await add.save() == false && add.failure == .otherWorkspace)
        selection.choose("ws-own")
        try await hears(window, add, h)
        try #require(await Account.eventually { add.workspaceFailure == nil && add.failure == nil })
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectUntold(h, since: before, add)
        try Keys.retype(in: add)
        try await expectSaved(h, add)
    }

    // MARK: - Longer, shorter and unfinished names

    /// The name of `reno`, what was typed of it, the namesake's name and what was typed on.
    struct Naming: Sendable, CustomTestStringConvertible {
        var name: String
        var typed: String
        var namesake: String
        var then: String
        /// What is saved of the last two.
        var rest: String
        var testDescription: String { "\(typed) for \(name), then \(then) with \(namesake)" }

        static let all = [
            Naming(name: "Paper Work", typed: "#Paper Work", namesake: "Paper Work", then: " today", rest: ""),
            Naming(name: "Paper Work", typed: "#Paper", namesake: "Paper Work", then: " work out", rest: " out"),
            Naming(name: "Paper Work", typed: "#Paper Work", namesake: "Paper", then: " out", rest: " out"),
            Naming(name: "Paper", typed: "#Paper", namesake: "Paper Work", then: " work out", rest: " work out"),
            // Begun, and short for both.
            Naming(name: "Reno", typed: "#Re", namesake: "Reno", then: "no", rest: ""),
            Naming(name: "Reno", typed: "#Re", namesake: "Reno", then: " today", rest: ""),
            Naming(name: "Reno", typed: "#Reno", namesake: "Renovation", then: " today", rest: ""),
        ]
    }

    @Test(
        "Another project that the words fit isn't the one they named, whatever its whole name is",
        arguments: Naming.all, [false, true])
    func names(_ naming: Naming, _ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Keys.name(["reno": naming.name], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " " + naming.typed, in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .memberFirstAnswer, as: naming.namesake)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type(naming.then, in: add)

        try await expectKept(h, since: before, add, titled: Self.title + naming.rest)
    }

    @Test(
        "A namesake named only after the restore takes the text, also when the line had another name before",
        arguments: Keys.Naming.all, [false, true])
    func namedAfterwards(_ naming: Keys.Naming, _ pauses: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Keys.name(["garden": "Rent"], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + naming.end, in: add)
        if naming.isRead { await add.parseNow() }
        #expect(add.projectID != "reno")
        try await Self.restore(h, .memberFirstAnswer)
        try await Keys.name(["garden": "Rent"], in: h)
        try await hears(window, add, h)

        Keys.delete(naming.deleted, in: add)
        Keys.type(naming.typed, in: add)
        if pauses {
            await add.parseNow()
            Keys.type(" today", in: add)
        }

        try await expectSaved(h, add)
    }

    // MARK: - The server's reading

    /// Quick Add with the server's reading: it takes `words`, right after the title, for `project`.
    private func asking(
        _ h: Harness, _ window: Window, _ words: String, _ project: ProjectID = "reno", draft: QuickAddDraft? = nil,
        answers: Hold = Hold(), mode: QuickAddRecognitionMode = .automatic
    ) -> QuickAddModel {
        Self.answer(h, words, project)
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        return forms.quickAdd(
            window, draft: draft,
            parsing: LiveRevokedOpenFormTests.HeldAnswers(
                base: LocalFirstQuickAddParser(
                    local: LocalQuickAddParser(repository: window.lists.repository, calendar: calendar, now: { now }),
                    server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                    timeout: .seconds(60), mode: { mode }),
                hold: answers),
            // A save waits as long as the test holds the answer.
            sleep: { _ in try await Task.sleep(for: .seconds(60)) })
    }

    private static func answer(_ h: Harness, _ words: String, _ project: ProjectID) {
        let start = title.utf16.count + 1
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(title)","fields":{"project_id":"\(project.rawValue)"},"unmatched":[],"origin":null,
                 "chips":[{"kind":"project","text":"Reno","start":\(start),"end":\(start + words.utf16.count)}]}
                """
        }
    }

    /// `#flat` is a name only the server reads.
    @Test(
        "The server's answer after the restore doesn't make the project its namesake",
        arguments: ["#Reno", "#flat"], [false, true])
    func serverReading(_ words: String, _ isLate: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let answers = Hold()
        let add = asking(h, window, words, answers: answers)
        Keys.type(Self.title + " " + words, in: add)
        await add.parseNow()
        #expect(add.projectID == "reno")
        if isLate {
            // Asked about the line before the device heard of the restore, answered after that.
            Self.answer(h, words, Self.namesake)
            await answers.arm()
            Keys.type(" today", in: add)
            let reading = Task { await add.parseNow() }
            try await answers.reached()
            try await Self.restore(h, .memberFirstAnswer)
            try await hears(window, add, h)
            await answers.release()
            await reading.value
        } else {
            try await Self.restore(h, .memberFirstAnswer)
            try await hears(window, add, h)
            Self.answer(h, words, Self.namesake)
            Keys.type(" to", in: add)
            await add.parseNow()
            Keys.type("day", in: add)
            await add.parseNow()
        }
        let before = try await Written(h)

        try await expectKept(h, since: before, add)
        // Typed again, without a pause.
        try #require(add.title.hasPrefix(Self.title))
        Keys.delete(add.title.count - Self.title.count, in: add)
        Keys.type(" " + words, in: add)
        await add.parseNow()
        try await expectSaved(h, add)
    }

    /// The server could take "#flat", or all of "#Reno&Co", for another project. So the text waited for its answer and
    /// had no project of this device meanwhile. The other owner's project has an ID of its own, or the earlier one's.
    @Test(
        "A line that waited for an answer through the restore isn't the next owner's once it comes",
        arguments: Start.allCases, ["#flat #Reno", "#Reno&Co"])
    func unansweredBefore(_ start: Start, _ words: String) async throws {
        for project in [Self.namesake, "reno"] {
            let note: Comment = "\(project)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let line = Self.title + " " + words
            let add = asking(h, window, "")
            h.server.update { $0.network = .offline }
            Keys.type(line, in: add)
            await add.parseNow()
            #expect(add.projectID == "reno", "What the device reads")
            #expect(await add.save() == false, note)
            #expect(add.projectID == QuickAddModel.untoldProject, note)

            h.server.update { $0.network = .up }
            if project == Self.namesake { try await Self.restore(h, start) } else { try await start.takeOver(h) }
            try await hears(window, add, h)
            let start = Self.title.utf16.count + " #flat ".utf16.count
            let isTaken = words == "#flat #Reno"
            let chip = #"{"kind":"project","text":"Reno","start":\#(start),"end":\#(start + "#Reno".utf16.count)}"#
            h.server.update {
                $0.quickAddAnswer = """
                    {"title":"","fields":{\(isTaken ? #""project_id":"\#(project.rawValue)""# : "")},
                     "unmatched":[],"origin":null,"chips":[\(isTaken ? chip : "")]}
                    """
            }
            let (before, tasks) = (try await Written(h), try await h.store.projectSnapshot(project))

            for pauses in [false, true] {
                if pauses { await add.parseNow() }
                #expect(await add.save() == false, note)
                #expect(add.failure == .projectUnavailable && add.title == line && add.isPresented, note)
                #expect(add.projectName == nil && !add.isRecognised(.project), note)
            }
            #expect(try await Written(h) == before, note)
            #expect(try await h.store.projectSnapshot(project) == tasks, note)
            await h.repository.flush()
            #expect(h.server.sentOps.count == before.sent, note)

            try Keys.retype(in: add)
            try await expectSaved(h, add, into: project, titled: Self.title + (isTaken ? " #flat" : " &Co"), note)
        }
    }

    /// The device never knew what `#flat` means, and nobody had asked the server. If the namesake has that name,
    /// the device reads it as well after the restore.
    @Test(
        "A name that only the server knows and had not read before the restore isn't the namesake's",
        arguments: Start.allCases, ["Reno", "flat"])
    func serverReadsFirst(_ start: Start, _ name: String) async throws {
        // Asked after the restore, or before the device heard of it and answered after that.
        for isLate in [false, true] {
            let note: Comment = "asked before the device heard of the restore: \(isLate)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let answers = Hold()
            let add = asking(h, window, "#flat", Self.namesake, answers: answers)
            Keys.type(Self.title + " #flat", in: add)
            if isLate {
                await answers.arm()
                let reading = Task { await add.parseNow() }
                try await answers.reached()
                try await Self.restore(h, start, as: name)
                try await hears(window, add, h)
                await answers.release()
                await reading.value
            } else {
                try await Self.restore(h, start, as: name)
                try await hears(window, add, h)
            }
            let before = try await Written(h)

            for key in [" to", "day"] {
                Keys.type(key, in: add)
                await add.parseNow()
            }

            try await expectUntold(h, since: before, add, note)
            let asked = h.server.state.withLock { $0.quickAddParses.count }
            #expect(asked == (isLate ? 3 : 2), "One question for each pause")
            // Typed again, without a pause.
            Keys.delete(" #flat today".count, in: add)
            Keys.type(" #flat", in: add)
            await add.parseNow()
            try await expectSaved(h, add, note)
        }
    }

    /// The device has not heard of the restore, and the server already names the namesake.
    @Test(
        "A server restored a moment ago doesn't make the project its namesake",
        arguments: ["#Reno", "#Re", "#flat"], [false, true])
    func aheadOfSync(_ words: String, _ isRead: Bool) async throws {
        // Without a reading, `#flat` looks like the name of a new project: `newOnTheServer`.
        guard isRead || words != "#flat" else { return }
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, words)
        Keys.type(Self.title + " " + words, in: add)
        if isRead { await add.parseNow() }
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h)
        Self.answer(h, words, Self.namesake)

        for key in [" to", "day"] {
            Keys.type(key, in: add)
            await add.parseNow()
        }

        if words == "#Re" {
            // It can also be a new project, "Re". The text waits in the form.
            try await expectUntold(h, since: try await Written(h), add)
        } else {
            #expect(add.projectID == "reno")
            // As far as this device knows, nothing happened. The sync then finds out.
            _ = await add.save()
        }
        try await Account.settle(h)
        #expect(Lists.titlesOnServer(h, in: Self.namesake.rawValue).isEmpty)
        #expect(!h.server.sentOps.contains { $0.value == .string(Self.namesake.rawValue) })
    }

    @Test(
        "A project named by a server that was restored a moment ago stays out after the sync too",
        arguments: ["#Reno", "#Re", "#flat"], [false, true])
    func syncedLater(_ words: String, _ isRead: Bool) async throws {
        guard isRead || words != "#flat" else { return }
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, words)
        Keys.type(Self.title + " " + words, in: add)
        if isRead { await add.parseNow() }
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h)
        Self.answer(h, words, Self.namesake)
        Keys.type(" to", in: add)
        await add.parseNow()
        #expect(add.projectID == (words == "#Re" ? QuickAddModel.untoldProject : "reno"))
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type("day", in: add)
        await add.parseNow()

        try await expectKept(h, since: before, add)
        Keys.delete((" " + words + " today").count, in: add)
        Keys.type(" " + words, in: add)
        await add.parseNow()
        try await expectSaved(h, add)
    }

    /// What the user does once the device has synced the restore.
    enum AfterSync: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case adds, typesOn, pauses, retypesLastLetter
        var testDescription: String { rawValue }

        @MainActor
        func perform(in add: QuickAddModel) async {
            switch self {
            case .adds: break
            case .typesOn, .pauses: Keys.type(" today", in: add)
            case .retypesLastLetter:
                Keys.delete(1, in: add)
                Keys.type("t", in: add)
            }
            if self == .pauses || self == .retypesLastLetter { await add.parseNow() }
        }
    }

    /// The restored server names the namesake for `#flat`, which nobody had read before. The device has not synced.
    private func answerBeforeSync(_ h: Harness, _ add: QuickAddModel, as name: String) async throws {
        Keys.type(Self.title + " #flat", in: add)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h, as: name)
        await add.parseNow()
        // Until the owner decided otherwise in December 2026, the draft had the namesake now.
        #expect(add.projectID == QuickAddModel.untoldProject && add.projectName == nil)
    }

    /// Until the sync the answer looks like one about a new project. The sync tells that the server was restored.
    @Test(
        "An answer from before the restore was synced doesn't give the namesake the text after it",
        arguments: AfterSync.allCases, ["Reno", "flat"])
    func answeredBefore(_ then: AfterSync, _ name: String) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#flat", Self.namesake)
        try await answerBeforeSync(h, add, as: name)
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        await then.perform(in: add)

        try await expectUntold(h, since: before, add)
        // Also when the line is read once more, by the server too.
        Keys.type(" p1", in: add)
        await add.parseNow()
        try await expectUntold(h, since: before, add)
        // Typed again, without a pause.
        try #require(add.title.hasPrefix(Self.title))
        Keys.delete(add.title.count - Self.title.count, in: add)
        Keys.type(" #flat", in: add)
        await add.parseNow()
        try await expectSaved(h, add)
    }

    @Test("The namesake that an earlier answer named takes the text once the user picks it in the menu")
    func answeredBeforeThenChosen() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#flat", Self.namesake)
        try await answerBeforeSync(h, add, as: "Reno")
        try await Account.settle(h)
        try await hears(window, add, h)

        add.shownProject = try #require(add.projectOptions.first { $0.id == Self.namesake }).shown

        try await expectSaved(h, add, titled: Self.title + " #flat")
    }

    /// The draft goes on to wait when the next answer names no project.
    @Test(
        "An answer that the server took back before the sync doesn't give the namesake the text either",
        arguments: [false, true], ["Reno", "flat"])
    func answerTakenBack(_ typesOn: Bool, _ name: String) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#flat", Self.namesake)
        try await answerBeforeSync(h, add, as: name)
        h.server.update {
            $0.quickAddAnswer = #"{"title":"","fields":{},"unmatched":[],"origin":null,"chips":[]}"#
        }
        Keys.type(" about", in: add)
        await add.parseNow()
        #expect(add.projectID == QuickAddModel.untoldProject && !add.isRecognised(.project))
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        if typesOn { Keys.type(" it", in: add) }

        try await expectUntold(h, since: before, add, titled: Self.title + " about" + (typesOn ? " it" : ""))
    }

    /// Until December 2026 the draft kept the namesake that the answer had named, and the text went there.
    @Test(
        "A draft with an answer from before the sync doesn't give the namesake the text when the app is started again",
        arguments: ["Reno", "flat"], [false, true])
    func answeredBeforeThenRelaunched(_ name: String, _ opensLate: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        var window = try await Window(Lists.session(h))
        defer { window.close() }
        var add = asking(h, window, "#flat", Self.namesake)
        try await answerBeforeSync(h, add, as: name)
        let draft = try Self.relaunched(add)
        #expect(draft.projectID == QuickAddModel.untoldProject && draft.title == Self.title + " #flat")
        let file = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
        #expect(!file.contains(Self.namesake.rawValue), "What is stored doesn't name it")
        add.invalidate()
        if opensLate {
            try await Account.settle(h)
            window.close()
            window = try await Window(Lists.session(h))
        }
        add = asking(h, window, "#flat", Self.namesake, draft: draft)
        if !opensLate { try await Account.settle(h) }
        try await hears(window, add, h)
        let before = try await Written(h)

        try await expectUntold(h, since: before, add, "Added at once")
        await add.parseNow()
        try await expectUntold(h, since: before, add, "Read by the server too")
        Keys.type(" today", in: add)
        await add.parseNow()
        try await expectUntold(h, since: before, add, "Typed on")
        Keys.delete(" #flat today".count, in: add)
        Keys.type(" #flat", in: add)
        await add.parseNow()
        try await expectSaved(h, add)
    }

    /// When the restore is synced while Add works. Until December 2026 the text went to the namesake if that was
    /// between the form's check and the write. Now Add doesn't get to the write.
    enum DuringSave: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The server had named the namesake before.
        case answered
        /// Add waits for the server's answer.
        case waiting
        var testDescription: String { rawValue }
    }

    @Test(
        "A restore that is synced while Add works doesn't give the namesake the text",
        arguments: DuringSave.allCases, ["Reno", "flat"])
    func syncedDuringSave(_ moment: DuringSave, _ name: String) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let answers = Hold()
        let add = asking(h, window, "#flat", Self.namesake, answers: answers)
        if moment == .answered {
            try await answerBeforeSync(h, add, as: name)
        } else {
            Keys.type(Self.title + " #flat", in: add)
            h.server.restoreEmptyBackup(generation: "generation-2")
            h.server.update { $0.memberships = [] }
            Self.list(h, as: name)
            await answers.arm()
        }
        // The write would wait here.
        await held.hold.arm()
        let saving = Task { await add.save() }
        if moment == .waiting {
            try await answers.reached()
            #expect(add.isSaving)
        } else {
            #expect(await Account.eventually { add.failure != nil }, "It ends without a write")
        }
        try await Account.settle(h)
        try await window.showsStored()
        let before = try await Written(h)
        await answers.release()
        #expect(await Account.eventually { add.failure != nil }, "It ends without a write")
        // If it did get there, it goes on now instead of waiting for ever. Later writes pass.
        await held.hold.release()
        await held.hold.arm(skipping: .max)

        #expect(await saving.value == false && add.lastSaved == nil)
        try await forms.hears(add, h)
        try await expectUntold(h, since: before, add)
        Keys.delete(" #flat".count, in: add)
        Keys.type(" #flat", in: add)
        await add.parseNow()
        try await expectSaved(h, add)
    }

    /// `#Re` is a project that only the server has, and short for "Reno". The window still lists the projects from
    /// before the restore, which left "Reno" alone.
    @Test("A name that waits for its sync doesn't fall back to the project it is short for after a restore")
    func waitsThroughRestore() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#Re", Self.namesake)
        Self.list(h, as: "Re")
        Keys.type(Self.title + " #Re", in: add)
        await add.parseNow()
        #expect(add.projectID == QuickAddModel.untoldProject)
        await window.cover()
        try await Account.takeOver(h, .firstAnswer, owner: "u-first")
        try await forms.hears(add, h)
        #expect(window.lists.projects.mark != add.restoreMark)
        let stored = try await h.repository.currentProjects().map(\.id)
        try #require(stored.contains("reno") && !stored.contains(Self.namesake))
        let before = try await Written(h)

        // Typed again and saved at once: only the server's earlier answer says what it names.
        Keys.delete(" #Re".count, in: add)
        Keys.type(" #Re", in: add)

        try await expectUntold(h, since: before, add)
        #expect(!Lists.titlesOnServer(h).contains(Self.title))
    }

    // MARK: - Picked, stored and encrypted

    @Test(
        "A suggestion taken before the restore isn't the namesake's when the user types on", arguments: Start.allCases)
    func suggested(_ start: Start) async throws {
        // Taken before the restore, and shown before it but taken after it.
        for isTakenLate in [false, true] {
            let note: Comment = "taken after the restore: \(isTakenLate)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            add.title = Self.title + " #"
            let suggestions = try #require(add.completion(caret: add.title.count))
            let item = try #require(suggestions.items.first { $0.name == "Reno" })
            if !isTakenLate { _ = add.accept(item, of: suggestions) }
            try await Self.restore(h, start)
            try await hears(window, add, h)
            let before = try await Written(h)
            if isTakenLate { _ = add.accept(item, of: suggestions) }

            Keys.type("today", in: add)

            try await expectKept(h, since: before, add, note)
        }
    }

    @Test("A project picked by its path isn't the namesake with the same path", arguments: [false, true])
    func suggestedPath(_ pauses: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Keys.name(["garden": "Reno"], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        h.server.write("project", "garden", "parent_id", .string("reno"), ts: 5)
        try await Account.settle(h)
        try await window.showsStored()
        let add = forms.quickAdd(window)
        add.title = Self.title + " #"
        let suggestions = try #require(add.completion(caret: add.title.count))
        let item = try #require(suggestions.items.first { $0.project?.id == "reno" })
        #expect(item.text == "/Reno")
        _ = add.accept(item, of: suggestions)
        if pauses { await add.parseNow() }
        #expect(add.projectID == "reno")
        try await Self.restore(h, .memberFirstAnswer)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type("today", in: add)

        try await expectKept(h, since: before, add)
    }

    @Test("The namesake takes the text once the user picks it in the menu", arguments: [false, true])
    func chosenInMenu(_ isRefusedFirst: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        await add.parseNow()
        try await Self.restore(h, .memberFirstAnswer)
        try await hears(window, add, h)
        Keys.type(" today", in: add)
        if isRefusedFirst { #expect(await add.save() == false) }

        add.shownProject = try #require(add.projectOptions.first { $0.id == Self.namesake }).shown

        #expect(add.failure == nil)
        // A choice by hand leaves the words in the title.
        try await expectSaved(h, add, titled: Self.title + " #Reno")
    }

    @Test(
        "The namesake takes the text once the user picks it below the line, also when the server read the words",
        arguments: [false, true])
    func chosenSuggestion(_ isReadByServer: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Keys.name(["garden": "Renovation"], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = isReadByServer ? asking(h, window, "#Reno") : forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        await add.parseNow()
        #expect(add.projectID == "reno")
        try await Self.restore(h, .memberFirstAnswer)
        try await Keys.name(["garden": "Renovation"], in: h)
        try await hears(window, add, h)
        Self.answer(h, "#Reno", Self.namesake)
        Keys.type(" ", in: add)
        await add.parseNow()
        #expect(add.projectID == "reno")

        // With the insertion point back at the name, which is not typed again.
        let suggestions = try #require(add.completion(caret: add.title.count - 1))
        _ = add.accept(try #require(suggestions.items.first { $0.name == "Reno" }), of: suggestions)
        #expect(add.projectID == Self.namesake)
        Keys.type("today", in: add)
        await add.parseNow()

        try await expectSaved(h, add)
    }

    @Test("A stored line isn't the namesake's after a relaunch", arguments: [false, true], Start.allCases)
    func relaunched(_ isRead: Bool, _ start: Start) async throws {
        // Opened before the restore, and a line that was read also after it.
        for opensLate in isRead ? [false, true] : [false] {
            let note: Comment = "opened after the restore: \(opensLate)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let draft = try await stored(window, isRead: isRead)
            if opensLate {
                try await Self.restore(h, start)
                try await window.showsStored()
            }
            let add = forms.quickAdd(window, draft: draft)
            if !opensLate { try await Self.restore(h, start) }
            try await hears(window, add, h)
            let before = try await Written(h)

            Keys.type(" today", in: add)

            try await expectKept(h, since: before, add, note)
        }
    }

    /// What the line meant was not known when the app ended, and the window never listed the earlier projects.
    @Test("A line stored before it was read isn't the namesake's either after the restore", arguments: Start.allCases)
    func storedUnread(_ start: Start) async throws {
        for pauses in [false, true] {
            let note: Comment = "read before Add: \(pauses)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let draft = try await stored(window, isRead: false)
            #expect(draft.projectID == nil && draft.typedMark == window.lists.projects.mark)
            try await Self.restore(h, start)
            try await window.showsStored()
            var add = forms.quickAdd(window, draft: draft)
            try await hears(window, add, h)
            let before = try await Written(h)

            Keys.type(" today", in: add)
            if pauses { await add.parseNow() }

            // Also when the app ends again: before it was read once more, and after that.
            for _ in 1...2 {
                add.invalidate()
                add = forms.quickAdd(window, draft: try Self.relaunched(add))
                try await hears(window, add, h)
                try await expectUntold(h, since: before, add, note)
            }
            try Keys.retype(in: add)
            try await expectSaved(h, add, note)
        }
    }

    /// As at launch, or in a panel that was just opened.
    @Test("Neither when the window has no projects yet, or the draft doesn't say when it was typed")
    func storedUnreadElsewhere() async throws {
        for (hasList, saysWhen) in [(false, true), (false, false), (true, false)] {
            let note: Comment = "the window has its projects: \(hasList), the draft says when: \(saysWhen)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            var draft = try await stored(window, isRead: false)
            if !saysWhen { draft = try Self.fromEarlierVersion(draft) }
            try await Self.restore(h, .memberFirstAnswer)
            let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
            let projects = ProjectsModel(repository: h.repository, status: StatusModel(repository: h.repository))
            if hasList {
                projects.apply(try await h.repository.currentProjects(), at: try await h.repository.restoreMark())
            }
            let add = QuickAddModel(
                repository: h.repository, projects: projects, store: InMemoryQuickAddDraftStore(draft: draft),
                parsing: LocalQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                parseDelay: .seconds(3_600), calendar: calendar, now: { now })
            add.present(in: .inbox)
            #expect(projects.hasLoaded == hasList && add.title == Self.title + " #Reno")

            try await expectUntold(h, since: try await Written(h), add, note)
        }
    }

    @Test("A stored line that was not read means what it says when no server was restored", arguments: [true, false])
    func storedUnreadWithoutRestore(_ saysWhen: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        var draft = try await stored(window, isRead: false)
        if !saysWhen { draft = try Self.fromEarlierVersion(draft) }
        // Something else came with a sync.
        try await Keys.name(["garden": "Flat"], in: h)
        try await window.showsStored()
        let add = forms.quickAdd(window, draft: draft)
        try await expectSaved(h, add, into: "reno")
    }

    @Test("A stored line that names no project is an Inbox task, also after a restore")
    func storedUnknown() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        var draft = try await stored(window, isRead: false)
        draft.title = Self.title + " #Attic"
        try await Self.restore(h, .memberFirstAnswer)
        try await window.showsStored()
        let add = forms.quickAdd(window, draft: draft)
        try await expectSaved(h, add, into: nil, titled: Self.title + " #Attic")
    }

    /// The rest of the line can be older.
    @Test("A name typed again after the restore is the namesake's, also when it is stored before it was read")
    func storedAfterwards() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        var add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        try await Self.restore(h, .memberFirstAnswer)
        try await hears(window, add, h)
        try Keys.retype(in: add)
        add.invalidate()
        add = forms.quickAdd(window, draft: try Self.relaunched(add))
        try await expectSaved(h, add)
    }

    /// The draft as the store gives it back.
    private static func relaunched(_ add: QuickAddModel) throws -> QuickAddDraft {
        try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
    }

    /// `draft` as a version stored it that didn't note when a line was typed.
    private static func fromEarlierVersion(_ draft: QuickAddDraft) throws -> QuickAddDraft {
        var fields = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        #expect(fields.removeValue(forKey: "typedMark") != nil)
        return try JSONDecoder().decode(QuickAddDraft.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// The draft with `#Reno` that a form of the window leaves in the store.
    /// - Parameter known: The account, when the form knows of its restores as the user types.
    private func stored(_ window: Window, isRead: Bool, known: Harness? = nil) async throws -> QuickAddDraft {
        let add = forms.quickAdd(window)
        if let known { try await forms.hears(add, known) }
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        defer { add.invalidate() }
        return try Self.relaunched(add)
    }

    /// As at launch, or in a panel that was just opened.
    @Test("A line from before the window had its projects isn't the namesake's either", arguments: [false, true])
    func beforeTheList(_ isStored: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let projects = ProjectsModel(repository: h.repository, status: StatusModel(repository: h.repository))
        let line = Self.title + " #Reno"
        let draft = QuickAddDraft(context: .inbox, title: line)
        let add = QuickAddModel(
            repository: h.repository, projects: projects,
            store: InMemoryQuickAddDraftStore(draft: isStored ? draft : nil),
            parsing: LocalQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
            parseDelay: .seconds(3_600), calendar: calendar, now: { now })
        add.present(in: .inbox)
        if !isStored { Keys.type(line, in: add) }
        #expect(add.title == line && !projects.hasLoaded)
        projects.apply(try await h.repository.currentProjects(), at: try await h.repository.restoreMark())
        try await Self.restore(h, .memberFirstAnswer)
        projects.apply(try await h.repository.currentProjects(), at: try await h.repository.restoreMark())
        try await forms.hears(add, h)
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectKept(h, since: before, add)
    }

    #if canImport(CryptoKit)
    @Test("An encrypted account isn't asked about the namesake", arguments: [false, true], Start.allCases)
    func encrypted(_ isRead: Bool, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h)
        try await Account.settle(h, repository)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectKept(h, since: before, add)
        #expect(await asked.count == 0)
        try Keys.retype(in: add)
        #expect(await add.save())
        #expect(await asked.count == 1)
    }

    @Test(
        "An encrypted account isn't asked about the namesake either when no project had the name before",
        arguments: [false, true])
    func encryptedUnknown(_ isRead: Bool) async throws {
        let h = try await accountWithoutReno()
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        #expect(add.projectID == nil)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h)
        try await Account.settle(h, repository)
        try await hears(window, add, h)
        let before = try await Written(h)

        Keys.type(" today", in: add)

        try await expectUntold(h, since: before, add)
        #expect(await asked.count == 0)
        try Keys.retype(in: add)
        #expect(await add.save())
        #expect(await asked.count == 1)
    }

    @Test("An encrypted account isn't asked about the namesake for a stored line either")
    func encryptedStoredUnread() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let draft = try await stored(window, isRead: false)
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update { $0.memberships = [] }
        Self.list(h)
        try await Account.settle(h, repository)
        try await window.showsStored()
        let add = forms.quickAdd(window, draft: draft)
        try await hears(window, add, h)

        try await expectUntold(h, since: try await Written(h), add)

        #expect(await asked.count == 0)
        try Keys.retype(in: add)
        #expect(await add.save())
        #expect(await asked.count == 1)
    }
    #endif

    // MARK: - What still works

    enum Line: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case typed, read, stored
        /// Stored without what was known of a restore, as by an earlier version.
        case storedLongAgo
        var testDescription: String { rawValue }
        var isStored: Bool { self == .stored || self == .storedLongAgo }
    }

    /// The backup had another name for it, and the namesake.
    @Test("The project itself takes the text when the restore only gave it another name", arguments: Line.allCases)
    func renamed(_ line: Line) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let draft = line.isStored ? try await stored(window, isRead: true, known: line == .stored ? h : nil) : nil
        var add = forms.quickAdd(window)
        if !line.isStored { Keys.type(Self.title + " #Reno", in: add) }
        if line == .read { await add.parseNow() }
        try await Account.takeOver(h, .firstAnswer, owner: "u-first")
        Self.list(h)
        try await Keys.name(["reno": "Flat"], in: h)
        try await window.showsStored()
        if let draft {
            // The app was started again since.
            add.invalidate()
            add = forms.quickAdd(window, draft: draft)
        }
        try await hears(window, add, h)

        Keys.type(" today", in: add)
        await add.parseNow()

        #expect(add.projectName == "Flat")
        try await expectSaved(h, add, into: "reno")
    }

    @Test("The project takes the text when it is back and the namesake is gone", arguments: [false, true])
    func isBack(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .ownAfterGap)
        try await hears(window, add, h)
        Keys.type(" to", in: add)
        await add.parseNow()
        #expect(add.projectID == "reno" && add.projectName == nil)
        try await Account.bringBack(h)
        try await hears(window, add, h)
        Keys.type("day", in: add)
        try await expectSaved(h, add, into: "reno")
    }

    @Test("The project doesn't take the text when it is back as another owner's", arguments: [false, true])
    func isBackAsTheirs(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .ownAfterGap)
        try await hears(window, add, h)
        Keys.type(" today", in: add)
        await add.parseNow()
        // The namesake's access ends, so the name has one meaning again.
        h.server.update { $0.memberships = [Account.membership(owner: "u-other")] }
        Account.writeReno(h, title: "Their paint", notes: "Their notes")
        try await Account.settle(h)
        try await hears(window, add, h)
        let before = try await Written(h)

        // Nothing is typed, so the line isn't read again.
        try await expectKept(h, since: before, add)
        try Keys.retype(in: add)
        try await expectSaved(h, add, into: "reno")
    }

    @Test("Another project takes the text of a line typed on after the restore", arguments: [false, true])
    func otherProject(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Garden", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .memberFirstAnswer)
        try await hears(window, add, h)
        Keys.type(" today", in: add)
        try await expectSaved(h, add, into: "garden")
    }

    @Test("The line of another account that was not restored is read as ever", arguments: [false, true])
    func otherAccount(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let other = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(other))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .memberFirstAnswer)
        Keys.type(" today", in: add)
        try await expectSaved(other, add, into: "reno")
        #expect(Lists.titlesOnServer(h, in: Self.namesake.rawValue).isEmpty)
    }

    /// The owner decided in December 2026 that a project which wasn't here when it was typed has to be named again,
    /// also without a restore (``LiveServerOnlyProjectTests``). Until then the better name took the text.
    @Test(
        "A better name that comes with a sync has to be typed again, also without a restore", arguments: [false, true])
    func betterName(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Re", in: add)
        if isRead { await add.parseNow() }
        Self.list(h, as: "Re")
        try await Account.settle(h)
        try await hears(window, add, h)
        Keys.type(" today", in: add)
        try await expectUntold(h, since: try await Written(h), add)
        Keys.delete(" #Re today".count, in: add)
        Keys.type(" #Re", in: add)
        try await expectSaved(h, add)
    }

    @Test("A longer name typed on after a pause is the longer one's, also after a restore", arguments: [false, true])
    func longerName(_ isRestored: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Keys.name(["reno": "Paper", "garden": "Paper Work"], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Paper", in: add)
        await add.parseNow()
        #expect(add.projectID == "reno")
        if isRestored {
            try await Account.takeOver(h, .firstAnswer, owner: "u-first")
            try await Keys.name(["reno": "Paper", "garden": "Paper Work"], in: h)
            try await hears(window, add, h)
        }
        Keys.type(" work", in: add)
        try await expectSaved(h, add, into: "garden")
    }

    @Test(
        "What the server reads otherwise than the device still counts if the device has the project",
        arguments: [false, true])
    func serverReadsOtherwise(_ isRestoredBefore: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        if isRestoredBefore { try await Self.restore(h, .memberFirstAnswer) }
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        // The device has a "Reno" for "#Re", and the server "Garden", which has another name there by now.
        let answers = Hold()
        let add = asking(h, window, "#Re", "garden", answers: answers)
        Keys.type(Self.title + " #Re", in: add)
        await add.parseNow()
        #expect(add.projectID == "garden" && add.isRecognised(.project))
        await answers.arm()
        Keys.type(" today", in: add)
        let reading = Task { await add.parseNow() }
        try await answers.reached()
        #expect(add.projectID == "garden" && add.isRecognised(.project), "Before the server has answered again")
        await answers.release()
        await reading.value
        #expect(add.projectID == "garden" && add.isRecognised(.project))
        try await expectSaved(h, add, into: "garden")
    }

    /// Until the sync this looks the same as a server that was restored: the server names a project that the
    /// device doesn't have. The owner decided in December 2026 that the text waits for the sync, and for the name
    /// to be typed again after it. Until then "#Attic" took the text at once, and "#Re" after the sync.
    @Test("A new project that only the server has takes the text once it is here and the name was typed again")
    func newOnTheServer() async throws {
        for words in ["#Attic", "#Re"] {
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = asking(h, window, words, Self.namesake)
            Self.list(h, as: String(words.dropFirst()))
            Keys.type(Self.title + " " + words, in: add)
            await add.parseNow()
            try await expectUntold(h, since: try await Written(h), add)
            try await Account.settle(h)
            try await hears(window, add, h)
            Keys.type(" today", in: add)
            await add.parseNow()
            try await expectUntold(h, since: try await Written(h), add, "The sync alone")
            Keys.delete((" " + words + " today").count, in: add)
            Keys.type(" " + words, in: add)
            await add.parseNow()
            #expect(add.projectID == Self.namesake && add.isRecognised(.project))
            try await expectSaved(h, add)
        }
    }

    @Test("Before the sync the user can still choose the project that the short name has on this device")
    func chosenBeforeSync() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = asking(h, window, "#Re", Self.namesake)
        Self.list(h, as: "Re")
        Keys.type(Self.title + " #Re", in: add)
        await add.parseNow()
        #expect(await add.save() == false)
        add.shownProject = try #require(add.projectOptions.first { $0.id == "reno" }).shown
        #expect(add.failure == nil && add.projectName == "Reno")
        try await expectSaved(h, add, into: "reno", titled: Self.title + " #Re")
    }
}
