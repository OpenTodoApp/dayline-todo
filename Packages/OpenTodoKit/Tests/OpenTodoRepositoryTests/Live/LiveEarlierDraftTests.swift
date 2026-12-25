import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: Dayline 1.0 asked the server about every line, and stored a `#project` that only the server knew in
/// the draft at once. After the update such a draft waits for the project to sync and for the user to name it
/// again, like a line typed now (``LiveServerOnlyProjectTests``). The files are what the Quick Add of 1.0.0 wrote,
/// byte for byte, with its own parser, sync and store against the simulated server. Synthetic data only.
@Suite("A draft that an earlier version stored", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveEarlierDraftTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Forms = LiveRestoreShownQuickAddTests
    typealias Keys = LiveRestoreTypedProjectTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let forms = Forms()
    private static let title = Forms.title
    private static let new: ProjectID = "new"

    // MARK: - The files

    /// What the user did in 1.0.0 before the app ended. The device had "Garden", and only the server "Attic".
    enum File: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// `#Attic` was read with the server's answer.
        case serverOnly
        /// The same for `#Att`.
        case serverOnlyShort
        /// Typed on after that, and not read again.
        case serverOnlyTypedOn
        /// `#Garden` was read. Nothing but the project tells the draft from ``serverOnly``.
        case known
        /// "Garden" was picked from the suggestions of `#Gar`.
        case suggested
        /// `#Attic` was read, then "Garden" chosen in the menu.
        case thenMenu
        /// `#Attic` was read, then the Inbox chosen in the menu.
        case thenInbox
        /// `#Attic` was read, then taken back with the × of its chip.
        case thenCleared
        /// "Garden" was chosen in the menu, without a `#`.
        case menu
        /// `#Garden` was read in a form that was opened in "Garden".
        case context
        /// Nothing but the title.
        case plain
        var testDescription: String { rawValue }

        /// Those that name a project only the server had.
        static let serverOnlyNames: [File] = [.serverOnly, .serverOnlyShort, .serverOnlyTypedOn]

        /// The `#word` in it.
        var words: String {
            switch self {
            case .serverOnlyShort: "#Att"
            case .known, .suggested, .context: "#Garden"
            default: "#Attic"
            }
        }

        var data: Data { Data(LiveEarlierDraftTests.files[self, default: ""].utf8) }
    }

    /// The store of Quick Add, on a file as the app has it.
    private final class Disk {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("earlier-draft-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("draft.json")

        init(_ data: Data) throws {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }

        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        /// As after the app was started again.
        @MainActor var store: FileQuickAddDraftStore { FileQuickAddDraftStore(url: url) }
        @MainActor var draft: QuickAddDraft? { store.load() }
    }

    // MARK: - The account

    /// Who reads the line: this device alone, as is the default since 1.1, or the server as well.
    typealias Reader = LiveServerOnlyProjectTests.Reader

    /// Whose "Attic" is, and what happened on the server since the draft was stored.
    enum Since: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The user made it on another device.
        case own
        /// Somebody else shares it.
        case shared
        /// The server was restored, and somebody else's project has the ID and the name.
        case restored
        var testDescription: String { rawValue }
    }

    /// "Attic" comes to this device, and the window lists it.
    private static func sync(_ since: Since, _ h: Harness, _ window: Window) async throws {
        if since == .restored { try await Account.restoreServer(h, .nothing) }
        if since != .own {
            let entry = JSONValue.object([
                "projectId": .string(new.rawValue), "role": .string("admin"), "ownerId": .string("u-other"),
                "members": .array([
                    .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("admin")]),
                    .object(["userId": .string("u-other"), "name": .string("Alex"), "role": .string("owner")]),
                ]),
            ])
            h.server.update { $0.memberships = ($0.memberships ?? []) + [entry] }
        }
        h.server.write("project", new.rawValue, "name", .string("Attic"), ts: 3)
        h.server.write("project", new.rawValue, "position", .number(9), ts: 3)
        try await Account.settle(h)
        try await window.showsStored()
        try #require(window.lists.projects.name(for: new) == "Attic")
    }

    /// Quick Add of `window`, opened after the update. The server takes `words` after the title for the project they
    /// name.
    /// - Parameter knowsProjects: Whether the window has its projects already.
    private func quickAdd(
        _ h: Harness, _ window: Window, _ disk: Disk, words: String = "#Attic", readBy reader: Reader = .device,
        knowsProjects: Bool = true
    ) async throws -> QuickAddModel {
        let start = Self.title.utf16.count + 1
        let project = words == "#Garden" ? "garden" : Self.new.rawValue
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(Self.title)","fields":{"project_id":"\(project)"},"unmatched":[],"origin":null,
                 "chips":[{"kind":"project","text":"Name","start":\(start),"end":\(start + words.utf16.count)}]}
                """
        }
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let repository = window.lists.repository
        let projects =
            knowsProjects
            ? window.lists.projects : ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        let add = QuickAddModel(
            repository: repository, projects: projects, store: disk.store,
            parsing: LocalFirstQuickAddParser(
                local: LocalQuickAddParser(repository: repository, calendar: calendar, now: { now }),
                server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                mode: { reader == .server ? .automatic : .onDevice }),
            // A line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: .zero, calendar: calendar, now: { now })
        add.team = window.lists.team
        #expect(add.presentRestoredDraft())
        await add.waitUntilReady()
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

    // MARK: - Where the text goes

    /// However often Add is pressed: nothing is written or sent, the form keeps the text and says that the project
    /// is unavailable. The file keeps it as well.
    private func expectWaiting(
        _ h: Harness, since before: Written, _ add: QuickAddModel, _ disk: Disk, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let line = add.title
        for _ in 1...2 {
            #expect(await add.save() == false, note, sourceLocation: sourceLocation)
            #expect(add.failure == .projectUnavailable, note, sourceLocation: sourceLocation)
            #expect(add.title == line && add.isPresented, note, sourceLocation: sourceLocation)
            #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
            #expect(add.projectName == nil && !add.isRecognised(.project), note, sourceLocation: sourceLocation)
        }
        #expect(disk.draft?.title == line, note, sourceLocation: sourceLocation)
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        #expect(try await h.store.projectSnapshot(Self.new).isEmpty, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
        #expect(Self.sent(h).isEmpty, note, sourceLocation: sourceLocation)
    }

    /// The projects of the server's tasks with the text; `.null` for the Inbox.
    private static func sent(_ h: Harness) -> [JSONValue] {
        h.server.taskIDs.compactMap { h.server.entity("task", $0) }.filter {
            if case let .string(title)? = $0["title"] { title.hasPrefix(Self.title) } else { false }
        }.map { $0["project_id"] ?? .null }
    }

    /// The text is one task in `project`, here and on the server, and no draft any more.
    private func expectSaved(
        _ h: Harness, _ add: QuickAddModel, _ disk: Disk, into project: ProjectID?, titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await forms.expectSaved(h, add, into: project, titled: title, note, sourceLocation: sourceLocation)
        #expect(Self.sent(h).count == 1, note, sourceLocation: sourceLocation)
        #expect(disk.draft == nil, note, sourceLocation: sourceLocation)
    }

    // MARK: - A project that only the server knew

    @Test(
        "Its #project waits until the user types it again after the sync", arguments: File.serverOnlyNames,
        Since.allCases)
    func waits(_ file: File, _ since: Since) async throws {
        for (reader, opensLate) in [(Reader.device, false), (.device, true), (.server, false), (.server, true)] {
            let note: Comment = "read by the \(reader), opened after the sync: \(opensLate)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let disk = try Disk(file.data)
            #expect(disk.draft?.projectID == Self.new, "What 1.0.0 stored")
            if opensLate { try await Self.sync(since, h, window) }
            var add = try await quickAdd(h, window, disk, words: file.words, readBy: reader)
            let line = add.title
            if !opensLate {
                try await expectWaiting(h, since: try await Written(h), add, disk, "before the sync; \(note)")
                try await Self.sync(since, h, window)
                try await forms.hears(add, h)
            }
            let before = try await Written(h)
            try await expectWaiting(h, since: before, add, disk, note)

            // Read, typed on, and opened again: nothing of that names the project.
            await add.parseNow()
            try await expectWaiting(h, since: before, add, disk, note)
            for _ in 1...2 {
                Keys.type("x", in: add)
                Keys.delete(1, in: add)
                Keys.type(" today", in: add)
                try await expectWaiting(h, since: before, add, disk, note)
                add.invalidate()
                add = try await quickAdd(h, window, disk, words: file.words, readBy: reader)
                #expect(add.title == line + " today")
                await add.parseNow()
                try await expectWaiting(h, since: before, add, disk, note)
                Keys.delete(" today".count, in: add)
            }

            // Typed again, it names the project, also when the app ends before Add.
            try Self.retype(file.words, in: add)
            add.invalidate()
            add = try await quickAdd(h, window, disk, words: file.words, readBy: reader)
            try await expectSaved(h, add, disk, into: Self.new, note)
        }
    }

    /// What the user can choose for the text that waits.
    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case project, suggestion, otherProject, inbox, cleared
        var testDescription: String { rawValue }
    }

    @Test("The user can choose where its text goes instead", arguments: Choice.allCases, Since.allCases)
    func chosen(_ choice: Choice, _ since: Since) async throws {
        for (isRefusedFirst, isReopened) in [(false, false), (true, false), (false, true), (true, true)] {
            let note: Comment = "Add was pressed before: \(isRefusedFirst), opened again after: \(isReopened)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let disk = try Disk(File.serverOnly.data)
            try await Self.sync(since, h, window)
            var add = try await quickAdd(h, window, disk)
            if isRefusedFirst { try await expectWaiting(h, since: try await Written(h), add, disk, note) }

            switch choice {
            case .project: add.shownProject = try #require(add.projectOptions.first { $0.id == Self.new }).shown
            case .suggestion:
                Keys.delete("tic".count, in: add)
                let suggestions = try #require(add.completion(caret: add.title.count))
                _ = add.accept(try #require(suggestions.items.first { $0.name == "Attic" }), of: suggestions)
            case .otherProject: add.shownProject = try #require(add.projectOptions.first { $0.id == "garden" }).shown
            case .inbox: add.shownProject = nil
            case .cleared: add.clear(.project)
            }
            #expect(add.failure == nil, note)
            if isReopened {
                add.invalidate()
                // The list of projects can come later, as at launch.
                add = try await quickAdd(h, window, disk, knowsProjects: false)
            }

            let project: ProjectID? =
                switch choice {
                case .project, .suggestion: Self.new
                case .otherProject: "garden"
                case .inbox, .cleared: nil
                }
            #expect(add.projectID == project, note)
            // A choice in the menu leaves the words in the title.
            let title = Self.title + (choice == .suggestion ? "" : " #Attic")
            try await expectSaved(h, add, disk, into: project, titled: title, note)
        }
    }

    @Test("Without recognition its words are text again, and go to no project", arguments: Since.allCases)
    func recognitionOff(_ since: Since) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.serverOnly.data)
        try await Self.sync(since, h, window)
        let projects = window.lists.projects
        let add = QuickAddModel(
            repository: window.lists.repository, projects: projects, store: disk.store,
            parsing: LocalQuickAddParser(repository: window.lists.repository), recognitionEnabled: { false })
        #expect(add.presentRestoredDraft())
        try await expectSaved(h, add, disk, into: nil, titled: Self.title + " #Attic")
    }

    // MARK: - What is known to be safe

    @Test(
        "What the user chose by hand goes there without another question",
        arguments: [
            (File.thenMenu, "garden" as ProjectID?, " #Attic"), (.thenInbox, nil, " #Attic"),
            (.thenCleared, nil, " #Attic"), (.menu, "garden", ""), (.context, "garden", ""), (.plain, nil, ""),
        ], Since.allCases)
    func byHand(_ stored: (file: File, project: ProjectID?, words: String), _ since: Since) async throws {
        for reader in Reader.allCases {
            for isReopened in [false, true] {
                let note: Comment = "read by the \(reader), opened again: \(isReopened)"
                let h = try await Lists.makeAccount(.sqlite)
                let window = try await Window(Lists.session(h))
                defer { window.close() }
                let disk = try Disk(stored.file.data)
                try await Self.sync(since, h, window)
                var add = try await quickAdd(h, window, disk, words: stored.file.words, readBy: reader)
                #expect(add.projectID == stored.project, note)
                if isReopened {
                    Keys.type("x", in: add)
                    Keys.delete(1, in: add)
                    add.invalidate()
                    add = try await quickAdd(h, window, disk, words: stored.file.words, readBy: reader)
                    #expect(add.projectID == stored.project, note)
                }
                try await expectSaved(
                    h, add, disk, into: stored.project, titled: Self.title + stored.words, note)
            }
        }
    }

    /// The price of the rule: 1.0.0 stored the same for a project that this device had. So the user names it once more.
    @Test(
        "A project this device had waits too, because its draft says nothing else", arguments: [File.known, .suggested])
    func known(_ file: File) async throws {
        func fields(_ file: File) throws -> [String: Any] {
            let stored = try #require(try JSONSerialization.jsonObject(with: file.data) as? [String: Any])
            return try #require(stored["draft"] as? [String: Any])
        }
        #expect(Set(try fields(file).keys) == Set(try fields(.serverOnly).keys))
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(file.data)
        var add = try await quickAdd(h, window, disk, words: file.words)
        try await expectWaiting(h, since: try await Written(h), add, disk)
        try Self.retype("#Garden", in: add)
        // Asked once only.
        add.invalidate()
        add = try await quickAdd(h, window, disk, words: file.words)
        try await expectSaved(h, add, disk, into: "garden")
    }

    /// As at launch, or in a panel that was just opened: the draft can't tell which projects there were.
    @Test("A project that this version read is not asked about again", arguments: [false, true])
    func readByThisVersion(knowsProjects: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.plain.data)
        var add = try await quickAdd(h, window, disk, knowsProjects: knowsProjects)
        Keys.type(" #Garden", in: add)
        await add.parseNow()
        let draft = try #require(disk.draft)
        #expect(draft.projectID == "garden" && (draft.typedAmong != nil) == knowsProjects)
        add.invalidate()
        try await Self.sync(.shared, h, window)

        add = try await quickAdd(h, window, disk)
        Keys.type(" today", in: add)
        try await expectSaved(h, add, disk, into: "garden")
    }

    // MARK: - Saved already

    /// The app ended after 1.0.0 had stored the task, and before it removed the draft.
    @Test("A draft whose task is stored is dropped, not asked about", arguments: [false, true], [false, true])
    func savedAlready(opensLate: Bool, isAddedAtOnce: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.serverOnly.data)
        let draft = try #require(disk.draft)
        try await h.repository.perform(.create(id: draft.commandID, task: draft.task(createdAt: h.clock.now)))
        if opensLate { try await Self.sync(.own, h, window) }

        let add = QuickAddModel(
            repository: window.lists.repository, projects: window.lists.projects, store: disk.store,
            parsing: LocalQuickAddParser(repository: window.lists.repository), parseDelay: .seconds(3_600))
        #expect(add.presentRestoredDraft())
        if isAddedAtOnce { #expect(await add.save()) } else { await add.waitUntilReady() }

        #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil)
        if !opensLate { try await Self.sync(.own, h, window) }
        #expect(Self.sent(h) == [.string("new")], "Once")
    }

    /// Text added since is a task of its own, and still doesn't say where it goes.
    @Test("What was added to a draft whose task is stored waits as well")
    func savedAndTypedOn() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.serverOnly.data)
        var draft = try #require(disk.draft)
        try await h.repository.perform(.create(id: draft.commandID, task: draft.task(createdAt: h.clock.now)))
        try await Self.sync(.own, h, window)
        let saved = draft.taskID
        draft.title += " and the bank"
        let typedOn = try Disk(try Self.stored(draft))

        let add = try await quickAdd(h, window, typedOn)
        #expect(await add.save() == false)
        #expect(add.failure == .projectUnavailable && add.savedTitle == Self.title + " and the bank")
        #expect(add.draft.taskID != saved)
        #expect(Self.sent(h).count == 1)
        try Self.retype("#Attic", in: add)
        #expect(await add.save())
        #expect(try await h.store.projectSnapshot(Self.new).count == 2)
    }

    /// The file of `draft` as 1.0.0 would have it: without what came later.
    private static func stored(_ draft: QuickAddDraft) throws -> Data {
        var fields = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        for key in ["isProjectProven", "typedAmong", "typedMark", "projectMark", "initialProjectMark"] {
            fields[key] = nil
        }
        return try JSONSerialization.data(withJSONObject: ["version": 1, "draft": fields])
    }

    // MARK: - What 1.0.0 wrote

    private nonisolated static let files: [File: String] = [
        .serverOnly: """
        {"draft":{"priority":4,"keptAsText":[],"optionsFromWords":["project"],"title":"Call the notary #Attic",\
        "projectID":"new","commandID":"f5a8302f-6b68-4355-bcf2-7c00ff07f438",\
        "taskID":"bf86fb97-4935-4800-ab8d-f1a84c34a9aa","labelIDs":[],"evening":false,\
        "tokens":[{"value":{"project":{"_0":"new"}},"range":[16,22],"text":"#Attic"}],"context":{"inbox":{}}},\
        "version":1}
        """,
        .serverOnlyShort: """
        {"version":1,"draft":{"priority":4,"keptAsText":[],"optionsFromWords":["project"],\
        "title":"Call the notary #Att","projectID":"new","commandID":"ea900362-7082-4abe-98e8-ff391a2e34ab",\
        "taskID":"cbe609b9-160b-4cd1-8b6f-5ed13dfbb370","labelIDs":[],"evening":false,\
        "tokens":[{"value":{"project":{"_0":"new"}},"text":"#Att","range":[16,20]}],"context":{"inbox":{}}}}
        """,
        .serverOnlyTypedOn: """
        {"version":1,"draft":{"priority":4,"keptAsText":[],"optionsFromWords":["project"],\
        "title":"Call the notary #Attic today","projectID":"new",\
        "commandID":"d1b2ab0a-4ccd-468d-b8ab-e378654b93d5","taskID":"eb5a1df2-e305-49b6-a069-6f00c12481e3",\
        "labelIDs":[],"evening":false,"tokens":[{"value":{"project":{"_0":"new"}},"text":"#Attic","range":[16,\
        22]}],"context":{"inbox":{}}}}
        """,
        .known: """
        {"version":1,"draft":{"priority":4,"keptAsText":[],"optionsFromWords":["project"],\
        "title":"Call the notary #Garden","projectID":"garden",\
        "commandID":"07a9eb7f-73d7-471f-b56d-1c8b77b03145","taskID":"522a1cc2-6a49-493f-9fd8-09c1a8f5e870",\
        "labelIDs":[],"evening":false,"tokens":[{"text":"#Garden","value":{"project":{"_0":"garden"}},\
        "range":[16,23]}],"context":{"inbox":{}}}}
        """,
        .suggested: """
        {"version":1,"draft":{"context":{"inbox":{}},"labelIDs":[],"projectID":"garden",\
        "optionsFromWords":["project"],"tokens":[{"value":{"project":{"_0":"garden"}},"text":"#Garden",\
        "range":[16,23]}],"priority":4,"title":"Call the notary #Garden ",\
        "taskID":"8eadf37b-534b-4a82-94bb-c2892d4076da","commandID":"13f777fd-da1c-48c6-826c-3d0fa9806eb8",\
        "keptAsText":[],"evening":false}}
        """,
        .thenMenu: """
        {"version":1,"draft":{"context":{"inbox":{}},"projectID":"garden","labelIDs":[],"optionsFromWords":[],\
        "tokens":[],"priority":4,"title":"Call the notary #Attic",\
        "taskID":"e1b87f67-ff78-4827-b515-a3163ec3eb14","commandID":"98c4e73c-8d0e-4044-bce2-80578d63f9a6",\
        "keptAsText":[{"text":"#Attic","range":[16,22],"value":{"project":{"_0":"new"}}}],"evening":false}}
        """,
        .thenInbox: """
        {"version":1,"draft":{"context":{"inbox":{}},"labelIDs":[],"optionsFromWords":[],"tokens":[],\
        "priority":4,"title":"Call the notary #Attic","taskID":"1f97843c-a913-4b85-8d6c-651176b011b9",\
        "commandID":"26c58686-4e6d-4c5d-9ca1-fea0874186cc","keptAsText":[{"value":{"project":{"_0":"new"}},\
        "range":[16,22],"text":"#Attic"}],"evening":false}}
        """,
        .thenCleared: """
        {"version":1,"draft":{"context":{"inbox":{}},"labelIDs":[],"optionsFromWords":[],"tokens":[],\
        "priority":4,"title":"Call the notary #Attic","taskID":"1a45b108-7298-472a-a3cf-e471dc651320",\
        "commandID":"068d768d-8444-4e99-834f-6b4f86755db0","keptAsText":[{"text":"#Attic","range":[16,22],\
        "value":{"project":{"_0":"new"}}}],"evening":false}}
        """,
        .menu: """
        {"version":1,"draft":{"context":{"inbox":{}},"labelIDs":[],"projectID":"garden","optionsFromWords":[],\
        "tokens":[],"priority":4,"title":"Call the notary","taskID":"4ee0f9f0-1d30-44b6-9de8-a9b149947b58",\
        "commandID":"dbd2de52-ff66-4663-aecb-5421df200ed0","keptAsText":[],"evening":false}}
        """,
        .context: """
        {"version":1,"draft":{"context":{"project":{"_0":"garden"}},"projectID":"garden","labelIDs":[],\
        "optionsFromWords":["project"],"initialProjectID":"garden","tokens":[{"text":"#Garden",\
        "value":{"project":{"_0":"garden"}},"range":[16,23]}],"priority":4,"title":"Call the notary #Garden",\
        "taskID":"72bcc0ee-a1f1-4aec-b2af-94c12de28786","commandID":"b84fb007-d8c9-4450-8605-a03e2e19b8a1",\
        "keptAsText":[],"evening":false}}
        """,
        .plain: """
        {"version":1,"draft":{"context":{"inbox":{}},"labelIDs":[],"optionsFromWords":[],"tokens":[],\
        "priority":4,"title":"Call the notary","taskID":"2067170a-51d6-4354-8792-c3bdd52e3665",\
        "commandID":"1f22b66d-60a5-458d-b5f9-8ee6c6c03338","keptAsText":[],"evening":false}}
        """,
    ]
}
