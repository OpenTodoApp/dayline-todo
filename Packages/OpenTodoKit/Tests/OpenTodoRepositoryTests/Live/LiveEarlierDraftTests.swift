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
        /// Takes `fields` out of the draft, as a version stored it that didn't have them.
        func drop(_ fields: [String]) throws {
            var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            var draft = try #require(file["draft"] as? [String: Any])
            for field in fields { draft[field] = nil }
            file["draft"] = draft
            try JSONSerialization.data(withJSONObject: file).write(to: url)
        }
        /// Whether the file has the project that this version took out of the draft.
        var keepsProject: Bool {
            get throws { String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("\"heldProject\"") }
        }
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
        Self.answer(h, words, words == "#Garden" ? "garden" : Self.new)
        let add = Self.open(h, window, disk.store, readBy: reader, knowsProjects: knowsProjects)
        await add.waitUntilReady()
        try await forms.hears(add, h)
        return add
    }

    /// The server takes `words`, which come `offset` characters after the title, for `project`; `nil` for none.
    private static func answer(
        _ h: Harness, _ words: String, _ project: ProjectID?, after offset: Int = 1, unmatched: [String] = []
    ) {
        let start = title.utf16.count + offset
        let left = unmatched.map { "\"\($0)\"" }.joined(separator: ",")
        let fields = project.map { "\"project_id\":\"\($0.rawValue)\"" } ?? ""
        let chip = "{\"kind\":\"project\",\"text\":\"Name\",\"start\":\(start),\"end\":\(start + words.utf16.count)}"
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(title)","fields":{\(fields)},"unmatched":[\(left)],"origin":null,
                 "chips":[\(project == nil ? "" : chip)]}
                """
        }
    }

    /// Quick Add with the draft of `store`, which may be stored as a task: the repository was not heard yet.
    /// - Parameter recognises: Whether recognition is on in Settings. The form says it to the model as it appears
    ///   (`recognitionPreferenceChanged()`), which is left to the test.
    private static func open(
        _ h: Harness, _ window: Window, _ store: any QuickAddDraftStore, readBy reader: Reader = .device,
        knowsProjects: Bool = true, recognises: Bool = true, now: Date = Fixtures.referenceDate
    ) -> QuickAddModel {
        let calendar = Fixtures.referenceCalendar
        let repository = window.lists.repository
        let projects =
            knowsProjects
            ? window.lists.projects : ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        let add = QuickAddModel(
            repository: repository, projects: projects, store: store,
            parsing: LocalFirstQuickAddParser(
                local: LocalQuickAddParser(repository: repository, calendar: calendar, now: { now }),
                server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                mode: { reader == .server ? .automatic : .onDevice }),
            recognitionEnabled: { recognises },
            // A line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: .zero, calendar: calendar, now: { now })
        add.team = window.lists.team
        #expect(add.presentRestoredDraft())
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
            if case let .string(title)? = $0["title"] { title.contains(Self.title) } else { false }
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

    /// The server doesn't have the project any more, so its answer names none.
    /// - Parameter new: Words that the user typed in front, which nothing but the answer holds back.
    @Test(
        "An answer that was missing at Add doesn't make text of an Inbox task of it", arguments: File.serverOnlyNames,
        ["", "#nowhere "])
    func answeredLate(_ file: File, inFront new: String) async throws {
        for isRead in [false, true] {
            let note: Comment = "read before Add: \(isRead)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let disk = try Disk(file.data)
            var add = try await quickAdd(h, window, disk, words: file.words, readBy: .server)
            Self.answer(h, file.words, nil, unmatched: [file.words])
            add.title = new + add.title
            let before = try await Written(h)
            h.server.update { $0.network = .offline }
            try await expectWaiting(h, since: before, add, disk, "Offline; \(note)")
            h.server.update { $0.network = .up }
            if isRead { await add.parseNow() }
            try await expectWaiting(h, since: before, add, disk, "Online; \(note)")
            add.invalidate()

            add = try await quickAdd(h, window, disk, words: file.words, readBy: .server)
            Self.answer(h, file.words, nil, unmatched: [file.words])
            if isRead { await add.parseNow() }
            try await expectWaiting(h, since: before, add, disk, "Opened again; \(note)")
            add.shownProject = nil
            try await expectSaved(h, add, disk, into: nil, titled: add.savedTitle, note)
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

    // MARK: - Ended before it is known that the task is stored

    /// With workspaces the draft is written without the user as soon as they are known: it gets the one it belongs to.
    private static func addWorkspace(to h: Harness) async throws {
        let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
        try await h.store.write { try $0.setSyncMetadata(JSONEncoder().encode([personal]), for: "workspaces") }
    }

    /// A session that ends while the repository is still asked whether the draft's task is stored. This version has
    /// written the draft by then, as one that waits.
    /// - Parameters:
    ///   - hasWorkspaces: Whether the draft is written before `work`, the first time (``addWorkspace(to:)``).
    ///   - work: What happens meanwhile.
    /// - Returns: The file as the end left it.
    private func endEarly(
        _ h: Harness, _ disk: Disk, hasWorkspaces: Bool = false, readBy reader: Reader = .device,
        recognises: Bool = true, now: Date = Fixtures.referenceDate,
        after work: @MainActor (QuickAddModel) async throws -> Void
    ) async throws -> Disk {
        if hasWorkspaces { try await Self.addWorkspace(to: h) }
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let isWritten = !hasWorkspaces || disk.draft?.workspace != nil
        let (writes, written) = AsyncStream.makeStream(of: Void.self)
        var files = QuickAddDraftFiles()
        files.write = {
            try $0.write(to: $1, options: .atomic)
            written.yield()
        }
        await held.reads.arm()
        let add = Self.open(
            h, window, FileQuickAddDraftStore(url: disk.url, files: files), readBy: reader, recognises: recognises,
            now: now)
        try await held.reads.reached()
        if !isWritten { for await _ in writes { break } }
        try await work(add)
        // Whatever the session would still do, the next one finds this.
        let left = try Disk(Data(contentsOf: disk.url))
        add.invalidate()
        await held.reads.release()
        return left
    }

    /// 1.0.0 stored the task of `disk`'s draft, and ended before it removed the draft.
    private static func store(_ disk: Disk, in h: Harness) async throws -> QuickAddDraft {
        let draft = try #require(disk.draft)
        try await h.repository.perform(.create(id: draft.commandID, task: draft.task(createdAt: h.clock.now)))
        return draft
    }

    /// What the session does that ends too early, without the user.
    enum Early: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The account has workspaces.
        case opens
        /// The line is read again, as at every opening.
        case reads
        /// The same with the server's answer.
        case asks
        var testDescription: String { rawValue }

        var reader: Reader { self == .asks ? .server : .device }
    }

    @Test(
        "A draft whose task is stored is dropped also when a session ended before that was known",
        arguments: Early.allCases, [false, true])
    func savedAndEndedEarly(_ early: Early, isAddedAtOnce: Bool) async throws {
        for (times, opensLate) in [(1, false), (1, true), (2, true)] {
            let note: Comment = "ended early \(times)x, opened after the sync: \(opensLate)"
            let h = try await Lists.makeAccount(.sqlite)
            var disk = try Disk(File.serverOnly.data)
            let draft = try await Self.store(disk, in: h)
            for _ in 1...times {
                disk = try await endEarly(h, disk, hasWorkspaces: early == .opens, readBy: early.reader) { add in
                    Self.answer(h, "#Attic", Self.new)
                    if early != .opens { await add.parseNow() }
                }
                let left = try #require(disk.draft, note)
                #expect(left.projectID == QuickAddModel.untoldProject && left.title == draft.title, note)
                #expect((left.taskID, left.commandID) == (draft.taskID, draft.commandID), note)
            }
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            if opensLate { try await Self.sync(.own, h, window) }

            let add = Self.open(h, window, disk.store, readBy: early.reader)
            if isAddedAtOnce { #expect(await add.save(), note) } else { await add.waitUntilReady() }
            #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil, note)
            if !opensLate { try await Self.sync(.own, h, window) }
            await h.repository.flush()
            #expect(Self.sent(h) == [.string("new")], note)
            #expect(try await h.store.projectSnapshot(Self.new).map(\.id) == [draft.taskID], note)
        }
    }

    /// The window that had opened the draft is closed, or built anew. The next one takes the draft from the store.
    @Test("A draft whose task is stored is dropped also by the next window")
    func savedAndWindowClosed() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        try await Self.addWorkspace(to: h)
        let disk = try Disk(File.serverOnly.data)
        let draft = try await Self.store(disk, in: h)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let (writes, written) = AsyncStream.makeStream(of: Void.self)
        var files = QuickAddDraftFiles()
        files.write = {
            try $0.write(to: $1, options: .atomic)
            written.yield()
        }
        let store = FileQuickAddDraftStore(url: disk.url, files: files)
        await held.reads.arm()
        var first: QuickAddModel? = Self.open(h, window, store)
        weak let closed = first
        try await held.reads.reached()
        for await _ in writes { break }
        first = nil
        try #require(await Account.eventually { closed == nil })
        await held.reads.release()

        let add = Self.open(h, window, store)
        await add.waitUntilReady()
        #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil)
        try await Self.sync(.own, h, window)
        #expect(try await h.store.projectSnapshot(Self.new).map(\.id) == [draft.taskID])
        #expect(Self.sent(h) == [.string("new")])
    }

    /// "Not stored" can be too early: a write can still end, and a sync can bring the task.
    @Test("A draft whose task turns up only in a later session is dropped as well", arguments: [false, true])
    func savedLater(isRead: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.serverOnly.data)
        let draft = try #require(disk.draft)
        var add = try await quickAdd(h, window, disk)
        if isRead { await add.parseNow() }
        #expect(add.draft.taskID == draft.taskID && add.projectID == QuickAddModel.untoldProject)
        add.invalidate()
        try await h.repository.perform(.create(id: draft.commandID, task: draft.task(createdAt: h.clock.now)))
        try await Self.sync(.own, h, window)

        add = try await quickAdd(h, window, disk)
        #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil)
        #expect(Self.sent(h) == [.string("new")])
    }

    /// What the user changes in the session that ends too early.
    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case typedOn
        /// `#Shed` instead, which only the server has. Nothing but the word tells it from the stored task.
        case otherName
        /// `#Attica`, typed on from `#Attic`. This device has both by then, and the words go on to wait.
        case longerName
        case priority, otherProject, inbox, cleared
        var testDescription: String { rawValue }

        /// The title without the words that name a project.
        @MainActor var title: String {
            switch self {
            case .typedOn: LiveEarlierDraftTests.title + " and the bank"
            case .otherName, .longerName, .priority: LiveEarlierDraftTests.title
            case .otherProject, .inbox, .cleared: LiveEarlierDraftTests.title + " #Attic"
            }
        }
        /// Whether the user has said by then where the text goes.
        var isSettled: Bool { self == .otherProject || self == .inbox || self == .cleared }

        @MainActor
        func perform(in add: QuickAddModel, _ h: Harness) async throws {
            switch self {
            case .typedOn: Keys.type(" and the bank", in: add)
            case .otherName:
                h.server.write("project", "shed", "name", .string("Shed"), ts: 3)
                LiveEarlierDraftTests.answer(h, "#Shed", "shed")
                Keys.delete("#Attic".count, in: add)
                Keys.type("#Shed", in: add)
                await add.parseNow()
            case .longerName:
                Keys.type("a", in: add)
                await add.parseNow()
            case .priority: add.priority = 1
            case .otherProject: add.shownProject = try #require(add.projectOptions.first { $0.id == "garden" }).shown
            case .inbox: add.shownProject = nil
            case .cleared: add.clear(.project)
            }
        }
    }

    /// The other side of ``savedAndEndedEarly(_:isAddedAtOnce:)``: only the same text in the same place is the task.
    @Test("What the user changed before the end stays, as a task of its own", arguments: Change.allCases)
    func changedAndEndedEarly(_ change: Change) async throws {
        for isKnown in [false, true] {
            let note: Comment = "opened after the sync: \(isKnown)"
            let h = try await Lists.makeAccount(.sqlite)
            let first = try Disk(File.serverOnly.data)
            let draft = try await Self.store(first, in: h)
            if change == .longerName {
                h.server.write("project", "attica", "name", .string("Attica"), ts: 3)
                let window = try await Window(Lists.session(h))
                defer { window.close() }
                try await Self.sync(.own, h, window)
            }
            let disk = try await endEarly(h, first, readBy: change == .otherName ? .server : .device) { add in
                try await change.perform(in: add, h)
            }
            let left = try #require(disk.draft, note)
            #expect(left.taskID == draft.taskID && left.savedTitle == change.title, note)
            // Only the same line, still without a project, is compared with the one it had.
            if change != .priority { #expect(try !disk.keepsProject, note) }
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            if isKnown { try await Self.sync(.own, h, window) }

            let add = try await quickAdd(h, window, disk)
            #expect(add.isPresented && add.title == left.title && add.savedTitle == change.title, note)
            #expect(add.projectID == left.projectID && add.priority == left.priority, note)
            #expect(add.draft.taskID != draft.taskID, note)
            #expect(await add.save() == change.isSettled, note)
            if !isKnown { try await Self.sync(.own, h, window) }
            await h.repository.flush()
            let stored = try #require(try await h.task(draft.taskID), note)
            #expect(stored.title == Self.title && stored.projectID == Self.new && stored.priority == 4, note)
            #expect(Self.sent(h).filter { $0 == .string("new") }.count == 1, note)
            #expect(Self.sent(h).count == (change.isSettled ? 2 : 1), note)
            if change.isSettled {
                #expect(add.lastSaved?.task.projectID == (change == .otherProject ? "garden" : nil), note)
            } else {
                #expect(add.failure == .projectUnavailable && disk.draft?.savedTitle == change.title, note)
            }
        }
    }

    /// Nothing was stored: the text waits on under its IDs, and nobody gets it before the user names the project.
    @Test("A draft that was not saved waits on when sessions end early", arguments: Early.allCases, Since.allCases)
    func waitsAndEndedEarly(_ early: Early, _ since: Since) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        var disk = try Disk(File.serverOnly.data)
        let draft = try #require(disk.draft)
        for _ in 1...2 {
            disk = try await endEarly(h, disk, hasWorkspaces: early == .opens, readBy: early.reader) { add in
                Self.answer(h, "#Attic", Self.new)
                if early != .opens { await add.parseNow() }
            }
        }
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try await Self.sync(since, h, window)
        var add = try await quickAdd(h, window, disk)
        try await expectWaiting(h, since: try await Written(h), add, disk)
        #expect((add.draft.taskID, add.draft.commandID) == (draft.taskID, draft.commandID))
        add.invalidate()
        add = try await quickAdd(h, window, disk)
        try Self.retype("#Attic", in: add)
        try await expectSaved(h, add, disk, into: Self.new)
        #expect(add.lastSaved?.task.id == draft.taskID)
    }

    // MARK: - Read otherwise without the user

    /// Recognition was switched off since 1.0.0 stored the task. That leaves the draft as it is while no form shows it,
    /// like the one of the Mac's panel. The form makes the words text as it appears, and the user did nothing to them.
    @Test(
        "A draft whose task is stored is dropped also after a session without recognition", arguments: [false, true],
        [false, true])
    func savedAndRecognitionOff(isOnAgain: Bool, isAddedAtOnce: Bool) async throws {
        for (times, opensLate) in [(0, false), (1, false), (1, true), (2, true)] {
            let note: Comment = "ended early \(times)x, opened after the sync: \(opensLate)"
            let h = try await Lists.makeAccount(.sqlite)
            var disk = try Disk(File.serverOnly.data)
            let draft = try await Self.store(disk, in: h)
            for _ in 0..<times {
                disk = try await endEarly(h, disk, recognises: false) { $0.recognitionPreferenceChanged() }
                let left = try #require(disk.draft, note)
                #expect(left.projectID == nil && left.savedTitle == Self.title + " #Attic", note)
                #expect((left.taskID, left.commandID) == (draft.taskID, draft.commandID), note)
            }
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            if opensLate { try await Self.sync(.own, h, window) }

            let add = Self.open(h, window, disk.store, recognises: isOnAgain)
            add.recognitionPreferenceChanged()
            if isAddedAtOnce { #expect(await add.save(), note) } else { await add.waitUntilReady() }
            #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil, note)
            if !opensLate { try await Self.sync(.own, h, window) }
            await h.repository.flush()
            #expect(Self.sent(h) == [.string("new")], note)
            #expect(try await h.store.projectSnapshot(Self.new).map(\.id) == [draft.taskID], note)
        }
    }

    /// The other side of ``savedAndRecognitionOff(isOnAgain:isAddedAtOnce:)``: whatever the user does to the words that
    /// are text now makes them a task of its own, also the same text typed again (`nil`) and the target it had anyway.
    @Test(
        "What the user changed without recognition stays, as a task of its own",
        arguments: [nil] + Change.allCases.map(Optional.some))
    func changedWithoutRecognition(_ change: Change?) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let first = try Disk(File.serverOnly.data)
        let draft = try await Self.store(first, in: h)
        let disk = try await endEarly(h, first, recognises: false) { add in
            add.recognitionPreferenceChanged()
            if let change { try await change.perform(in: add, h) } else { try Self.retype("#Attic", in: add) }
        }
        let left = try #require(disk.draft)
        #expect(left.taskID == draft.taskID && left.savedTitle == left.title)
        let window = try await Window(Lists.session(h))
        defer { window.close() }

        let add = Self.open(h, window, disk.store, recognises: false)
        add.recognitionPreferenceChanged()
        await add.waitUntilReady()
        #expect(add.isPresented && add.title == left.title && add.priority == left.priority)
        #expect(add.draft.taskID != draft.taskID)
        #expect(await add.save())
        let added = try #require(add.lastSaved?.task)
        #expect(added.title == left.title && added.priority == (change == .priority ? 1 : 4))
        #expect(added.projectID == (change == .otherProject ? "garden" : nil) && disk.draft == nil)
        try await Self.sync(.own, h, window)
        await h.repository.flush()
        let stored = try #require(try await h.task(draft.taskID))
        #expect(stored.title == Self.title && stored.projectID == Self.new && stored.priority == 4)
        #expect(Self.sent(h).count == 2 && Self.sent(h).filter { $0 == .string("new") }.count == 1)
    }

    /// Nothing was stored: what the draft was before says nothing about where the text goes.
    @Test("A draft that was not saved is text without recognition, and waits with it", arguments: [false, true])
    func notSavedAndRecognitionOff(isOnAgain: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let disk = try await endEarly(h, try Disk(File.serverOnly.data), recognises: false) {
            $0.recognitionPreferenceChanged()
        }
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try await Self.sync(.own, h, window)
        let add = Self.open(h, window, disk.store, recognises: isOnAgain)
        add.recognitionPreferenceChanged()
        await add.waitUntilReady()
        try await forms.hears(add, h)
        #expect(add.isPresented && add.title == Self.title + " #Attic")
        guard isOnAgain else {
            try await expectSaved(h, add, disk, into: nil, titled: Self.title + " #Attic")
            return
        }
        try await expectWaiting(h, since: try await Written(h), add, disk)
        try Self.retype("#Attic", in: add)
        try await expectSaved(h, add, disk, into: Self.new)
    }

    /// The same without a setting: "tomorrow" is another day when the line is read again a day later.
    /// - Parameter wasSent: Whether this version saved the draft, and noted what it sent.
    @Test(
        "A draft whose task is stored is dropped also when its words mean another date by now",
        arguments: [false, true], [false, true])
    func savedAndReadNextDay(wasSent: Bool, isAddedAtOnce: Bool) async throws {
        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        let nextDay = Fixtures.referenceDate.addingTimeInterval(24 * 60 * 60)
        let due = Due.allDay(today.adding(days: 1))
        var stored = QuickAddDraft(
            context: .inbox, title: Self.title + " tomorrow", due: due,
            tokens: [QuickAddToken(value: .due(due), range: 16..<24, text: "tomorrow")], optionsFromWords: [.due])
        if wasSent { stored.sent = stored }
        let h = try await Lists.makeAccount(.sqlite)
        let first = try Disk(try Self.stored(stored))
        let draft = try await Self.store(first, in: h)
        let disk = try await endEarly(h, first, now: nextDay) { await $0.parseNow() }
        let left = try #require(disk.draft)
        #expect(left.due == .allDay(today.adding(days: 2)) && left.savedTitle == Self.title)
        #expect((left.taskID, left.commandID) == (draft.taskID, draft.commandID))
        let window = try await Window(Lists.session(h))
        defer { window.close() }

        let add = Self.open(h, window, disk.store, now: nextDay)
        if isAddedAtOnce { #expect(await add.save()) } else { await add.waitUntilReady() }
        #expect(add.title.isEmpty && !add.isPresented && disk.draft == nil)
        await h.repository.flush()
        #expect(Self.sent(h) == [.null])
        #expect(try await h.task(draft.taskID)?.due == due)
    }

    // MARK: - Several names, and marks in a name

    /// 1.0.0 took what the server named, as 1.1 did: the first word, and all of it (``LiveServerAnswerProjectTests``).
    /// Garden is on this device. The words that wait don't give way to it, and not to what the server says later.
    @Test(
        "It doesn't go to a project of this device that is named beside it or inside it",
        arguments: ["#Attic #Garden", "#Garden&Attic"], Reader.allCases)
    func severalNames(_ words: String, _ reader: Reader) async throws {
        let name = words.hasPrefix("#Attic") ? "#Attic" : words
        let token = QuickAddToken(value: .project(Self.new), range: 16..<(16 + name.count), text: name)
        let stored = QuickAddDraft(
            context: .inbox, title: Self.title + " " + words, projectID: Self.new, tokens: [token],
            optionsFromWords: [.project])
        /// What a 1.25.1 server says: with the project, or when it is gone there.
        func answer(_ h: Harness, isThere: Bool) {
            if isThere {
                Self.answer(h, name, Self.new, unmatched: words == name ? [] : ["#Garden"])
            } else if words == name {
                Self.answer(h, name, nil, unmatched: [name])
            } else {
                Self.answer(h, "#Garden", "garden", after: 1 + "#Attic ".count, unmatched: [name])
            }
        }
        for isThere in [true, false] {
            let note: Comment = "The server has the project: \(isThere)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let disk = try Disk(try Self.stored(stored))
            var add = try await quickAdd(h, window, disk, readBy: reader)
            answer(h, isThere: isThere)
            h.server.update { $0.network = .offline }
            try await expectWaiting(h, since: try await Written(h), add, disk, "Offline; \(note)")
            await add.parseNow()
            try await expectWaiting(h, since: try await Written(h), add, disk, "Offline, read; \(note)")
            h.server.update { $0.network = .up }
            try await expectWaiting(h, since: try await Written(h), add, disk, "Online; \(note)")
            await add.parseNow()
            try await expectWaiting(h, since: try await Written(h), add, disk, "Online, read; \(note)")
            add.invalidate()

            if isThere { try await Self.sync(.shared, h, window) }
            add = try await quickAdd(h, window, disk, readBy: reader)
            answer(h, isThere: isThere)
            try await expectWaiting(h, since: try await Written(h), add, disk, "Opened again; \(note)")
            await add.parseNow()
            try await expectWaiting(h, since: try await Written(h), add, disk, "Opened again, read; \(note)")
        }
    }

    /// "Reno" is somebody else's. The server takes it while it stands beside "#Attic", which it doesn't have any more.
    /// The others in Reno see what the user added there, and nothing that waits.
    /// - Parameter context: Where the form was opened. Without a project of its own, the task goes there.
    @Test(
        "A shared project named beside it takes the text, but not once it is deleted again",
        arguments: ["#Attic #Reno", "#Reno #Attic"], [nil, "reno"] as [ProjectID?])
    func besideShared(_ words: String, openedIn context: ProjectID?) async throws {
        let line = Self.title + " #Attic"
        let token = QuickAddToken(value: .project(Self.new), range: 16..<22, text: "#Attic")
        let stored = QuickAddDraft(
            context: context.map(QuickAddContext.project) ?? .inbox, title: line, projectID: Self.new,
            initialProjectID: context, tokens: [token], optionsFromWords: [.project])
        for (isKept, isRead, isOffline, isReopened) in [
            (true, false, false, false), (false, false, false, false), (false, true, false, false),
            (false, false, true, false), (false, true, true, false), (false, false, false, true),
            (false, true, false, true),
        ] {
            let note: Comment = "read: \(isRead), offline: \(isOffline), opened again: \(isReopened)"
            let h = try await Lists.makeAccount(.sqlite, owner: "u-first")
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let disk = try Disk(try Self.stored(stored))
            var add = try await quickAdd(h, window, disk, readBy: .server)
            Self.answer(h, "#Attic", nil, unmatched: ["#Attic"])
            let before = try await Written(h)
            try await expectWaiting(h, since: before, add, disk, note)

            Self.answer(
                h, "#Reno", "reno", after: words.hasPrefix("#Reno") ? 1 : 1 + "#Attic ".count, unmatched: ["#Attic"])
            add.title = Self.title + " " + words
            await add.parseNow()
            #expect(add.projectID == "reno" && add.projectName == "Reno", note)
            if isKept {
                try await expectSaved(h, add, disk, into: "reno", titled: line, note)
                continue
            }
            if isReopened {
                add.invalidate()
                add = Self.open(h, window, disk.store, readBy: .server)
                await add.waitUntilReady()
                try await forms.hears(add, h)
                #expect(add.projectID == "reno", note)
            }
            Self.answer(h, "#Attic", nil, unmatched: ["#Attic"])
            h.server.update { $0.network = isOffline ? .offline : .up }
            add.title = line
            if isRead { await add.parseNow() }
            try await expectWaiting(h, since: before, add, disk, note)
            h.server.update { $0.network = .up }
            await add.parseNow()
            try await expectWaiting(h, since: before, add, disk, "Read once more; \(note)")

            add.shownProject = nil
            try await expectSaved(h, add, disk, into: nil, titled: line, note)
            #expect(!Lists.titlesOnServer(h).contains(line), note)
        }
    }

    /// The same for a draft of this version, or in the same session: "#Reno" was there when the text began to wait. The
    /// server loses the project of "#Attic", and takes the shared one behind it.
    @Test("A shared project that stood behind it all the time doesn't take the text", arguments: [false, true])
    func besideBefore(isReopened: Bool) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-first")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.plain.data)
        var add = try await quickAdd(h, window, disk, readBy: .server)
        Self.answer(h, "#Attic", Self.new, unmatched: ["#Reno"])
        Keys.type(" #Attic #Reno", in: add)
        await add.parseNow()
        let before = try await Written(h)
        try await expectWaiting(h, since: before, add, disk)

        Self.answer(h, "#Reno", "reno", after: 1 + "#Attic ".count, unmatched: ["#Attic"])
        if isReopened {
            add.invalidate()
            add = Self.open(h, window, disk.store, readBy: .server)
            await add.waitUntilReady()
            try await forms.hears(add, h)
        }
        try await expectWaiting(h, since: before, add, disk, "Add at once")
        await add.parseNow()
        try await expectWaiting(h, since: before, add, disk, "Read again")

        Self.answer(h, "#Reno", "reno")
        add.title = Self.title + " #Reno"
        try await expectSaved(h, add, disk, into: "reno")
    }

    /// What becomes of "#Garden", or comes before its deletion.
    enum Between: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case kept = "it stays"
        case atOnce = "deleted, Add at once"
        case read = "deleted, typing pauses"
        case offline = "deleted offline, Add at once"
        case picked = "picked from the suggestions, deleted before the line is read"
        case reopened = "deleted after a relaunch"
        case reopenedOffline = "deleted after a relaunch, offline"
        case unnoted = "deleted after a relaunch, and the draft doesn't say what was there before"
        case earlierVersion = "deleted after the update from 1.0"
        var testDescription: String { rawValue }

        /// The fields that the stored draft doesn't have; `nil` without a relaunch.
        var missing: [String]? {
            switch self {
            case .reopened, .reopenedOffline: []
            case .unnoted: ["typedBeforeWait"]
            case .earlierVersion: LiveEarlierDraftTests.laterFields
            default: nil
            }
        }
        var isOffline: Bool { self == .offline || self == .reopenedOffline }
    }

    /// The same with "#Garden" typed beside "#Attic" and deleted again. It has the text while it stands there. Then the
    /// line is the one from before, and nobody typed or chose the shared "#Reno" since.
    @Test(
        "A shared project that stood behind it doesn't take the text once another one beside it is deleted",
        arguments: ["#Attic #Garden #Reno", "#Garden #Attic #Reno"], Between.allCases)
    func besideBetween(_ words: String, _ between: Between) async throws {
        let line = Self.title + " #Attic #Reno"
        let h = try await Lists.makeAccount(.sqlite, owner: "u-first")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let disk = try Disk(File.plain.data)
        var add = try await quickAdd(h, window, disk, readBy: .server)
        Self.answer(h, "#Attic", Self.new, unmatched: ["#Reno"])
        Keys.type(" #Attic #Reno", in: add)
        await add.parseNow()
        let before = try await Written(h)
        try await expectWaiting(h, since: before, add, disk)

        for time in 1...2 {
            let note: Comment = "time \(time)"
            Self.answer(
                h, "#Garden", "garden", after: words.hasPrefix("#Garden") ? 1 : 1 + "#Attic ".count,
                unmatched: ["#Attic", "#Reno"])
            if between == .picked {
                add.title = Self.title + " " + words.replacingOccurrences(of: "#Garden", with: "#Gar")
                let caret = Self.title.count + (words.hasPrefix("#Garden") ? " #Gar" : " #Attic #Gar").count
                let suggestions = try #require(add.completion(caret: caret))
                _ = add.accept(try #require(suggestions.items.first { $0.name == "Garden" }), of: suggestions)
                #expect(add.title == Self.title + " " + words, note)
            } else {
                add.title = Self.title + " " + words
                await add.parseNow()
                #expect(add.projectID == "garden" && add.savedTitle == line, note)
            }
            if between == .kept { return try await expectSaved(h, add, disk, into: "garden", titled: line, note) }
            if let missing = between.missing {
                add.invalidate()
                try disk.drop(missing)
                add = Self.open(h, window, disk.store, readBy: .server)
                await add.waitUntilReady()
                try await forms.hears(add, h)
                #expect(add.projectID == (between == .earlierVersion ? QuickAddModel.untoldProject : "garden"), note)
            }
            // The server lost the project of "#Attic" meanwhile.
            Self.answer(h, "#Reno", "reno", after: 1 + "#Attic ".count, unmatched: ["#Attic"])
            h.server.update { $0.network = between.isOffline ? .offline : .up }
            add.title = line
            if between == .read { await add.parseNow() }
            try await expectWaiting(h, since: before, add, disk, note)
            h.server.update { $0.network = .up }
            await add.parseNow()
            try await expectWaiting(h, since: before, add, disk, "Read once more, \(note)")
        }

        add.title = Self.title + " #Attic"
        add.title = line
        await add.parseNow()
        try await expectSaved(h, add, disk, into: "reno", titled: Self.title + " #Attic")
    }

    /// What the draft of 1.0.0 doesn't have.
    private nonisolated static let laterFields = [
        "isProjectProven", "typedAmong", "typedMark", "projectMark", "initialProjectMark", "waitingBeside",
        "typedBeforeWait", "typedNames",
    ]

    /// The file of `draft` as 1.0.0 would have it: without what came later.
    private static func stored(_ draft: QuickAddDraft) throws -> Data {
        var fields = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        for key in laterFields { fields[key] = nil }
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
