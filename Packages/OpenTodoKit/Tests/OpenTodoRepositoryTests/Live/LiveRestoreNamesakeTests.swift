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
@Suite("A project typed by hand before a server restore that brings a namesake", .timeLimit(.minutes(5)))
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
        _ h: Harness, _ window: Window, _ words: String, _ project: ProjectID = "reno", answers: Hold = Hold()
    ) -> QuickAddModel {
        Self.answer(h, words, project)
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        return forms.quickAdd(
            window,
            parsing: LiveRevokedOpenFormTests.HeldAnswers(
                base: LocalFirstQuickAddParser(
                    local: LocalQuickAddParser(repository: window.lists.repository, calendar: calendar, now: { now }),
                    server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                    timeout: .seconds(60), mode: { .automatic }),
                hold: answers))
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

    /// The device has not heard of the restore, and the server already names the namesake.
    @Test(
        "A server restored a moment ago doesn't make the project its namesake", arguments: ["#Reno", "#flat"],
        [false, true])
    func aheadOfSync(_ words: String, _ isRead: Bool) async throws {
        guard isRead || words == "#Reno" else { return }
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

        #expect(add.projectID == "reno")
        // As far as this device knows, nothing happened. The sync then finds out.
        _ = await add.save()
        try await Account.settle(h)
        #expect(Lists.titlesOnServer(h, in: Self.namesake.rawValue).isEmpty)
        #expect(!h.server.sentOps.contains { $0.value == .string(Self.namesake.rawValue) })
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

    /// The draft with `#Reno` that a form of the window leaves in the store.
    /// - Parameter known: The account, when the form knows of its restores as the user types.
    private func stored(_ window: Window, isRead: Bool, known: Harness? = nil) async throws -> QuickAddDraft {
        let add = forms.quickAdd(window)
        if let known { try await forms.hears(add, known) }
        Keys.type(Self.title + " #Reno", in: add)
        if isRead { await add.parseNow() }
        defer { add.invalidate() }
        return try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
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

    @Test("A name that no project had before the restore names the one that has it now", arguments: [false, true])
    func unknownBefore(_ isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Keys.type(Self.title + " #Attic", in: add)
        if isRead { await add.parseNow() }
        try await Self.restore(h, .memberFirstAnswer, as: "Attic")
        try await hears(window, add, h)
        Keys.type(" today", in: add)
        try await expectSaved(h, add)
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

    /// Without a restore the line goes on to mean what its words name now.
    @Test("Without a restore a better name that comes with a sync still counts", arguments: [false, true])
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

    @Test("What the server reads otherwise than the device still counts without a restore")
    func serverReadsOtherwise() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        // The device has "Reno" for "#Re", and the server a project the device doesn't have yet.
        let answers = Hold()
        let add = asking(h, window, "#Re", "attic", answers: answers)
        Keys.type(Self.title + " #Re", in: add)
        await add.parseNow()
        #expect(add.projectID == "attic" && add.isRecognised(.project))
        await answers.arm()
        Keys.type(" today", in: add)
        let reading = Task { await add.parseNow() }
        try await answers.reached()
        #expect(add.projectID == "attic" && add.isRecognised(.project), "Before the server has answered again")
        await answers.release()
        await reading.value
        #expect(add.projectID == "attic" && add.isRecognised(.project))
        #expect(await add.save())
    }
}
