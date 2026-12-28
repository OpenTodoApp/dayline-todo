import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a line names two projects, and nobody has the first one, or not any more. The second one can be shared, so
/// the text goes there only if the user wants it to. With the app's models, store, outbox and sync against the
/// simulated server, which reads a line as a 1.25.1 server does. Synthetic data only.
@Suite("Two #words in Quick Add, and the first names no project", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveTwoNamesTests {
    nonisolated static let title = "Call the notary"

    // MARK: - The server's answer

    /// What a server that has the projects `named` says of `line`: it takes the first `#word` that it has a project
    /// for, and every other one is `unmatched` (docs/server-contract.md, "Quick-add parse").
    static func answer(to line: String, named: [String: ProjectID]) -> [String: Any] {
        func offset(_ index: String.Index) -> Int { line.utf16.distance(from: line.startIndex, to: index) }
        var fields: [String: Any] = [:]
        var (taken, others) = ([[String: Any]](), [[String: Any]]())
        var (unmatched, title) = ([String](), line)
        for match in line.matches(of: /#(\w+)/) {
            // A quoted word is text.
            if match.range.lowerBound > line.startIndex, line[line.index(before: match.range.lowerBound)] == "\"" {
                continue
            }
            let place: [String: Any] = [
                "start": offset(match.range.lowerBound), "end": offset(match.range.upperBound),
            ]
            let (words, name) = (String(match.output.0), String(match.output.1))
            if fields.isEmpty, let id = named[name] {
                fields["project_id"] = id.rawValue
                taken.append(place.merging(["kind": "project", "text": name]) { $1 })
                title = line.replacingCharacters(in: match.range, with: "").split(separator: " ").joined(separator: " ")
            } else {
                unmatched.append(words)
                let text = "No project named \(words)"
                others.append(place.merging(["kind": "unmatched", "text": text]) { $1 })
            }
        }
        return [
            "title": title, "fields": fields, "chips": taken + others, "unmatched": unmatched, "origin": NSNull(),
        ]
    }

    @Test(
        "The simulated server says the same as a recorded one",
        arguments: ["Geschenk #Haus #Work", "Geschenk #Work #Haus"],
        [["Work"], ["Haus"], ["Work", "Haus"]] as [Set<String>])
    func recorded(line: String, names: Set<String>) throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenTodoAPITests/Fixtures/quick-add-parse-v1.25.1.json")
        let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
        let found = try #require(
            all.first {
                $0["line"] as? String == line
                    && ($0["serverProjects"] as? [String: String]).map { Set($0.keys) } == names
            })
        let projects = try #require(found["serverProjects"] as? [String: String]).mapValues { ProjectID($0) }
        let recording = try #require(found["answer"] as? [String: Any])
        #expect(Self.answer(to: line, named: projects) as NSDictionary == recording as NSDictionary)
    }

    // MARK: - The device

    /// Where the text is, by project.
    struct Places: Equatable, CustomTestStringConvertible {
        /// The tasks on the device.
        var stored: [String] = []
        /// The changes that waited to be sent.
        var queued: [String] = []
        /// The changes that the server got.
        var sent: [String] = []

        static let nowhere = Places()
        static func once(_ project: ProjectID?) -> Places {
            let name = project?.rawValue ?? "Inbox"
            return Places(stored: [name], queued: [name], sent: [name])
        }
        var testDescription: String { "stored in \(stored), queued for \(queued), sent to \(sent)" }
    }

    /// Who reads the line: this device alone, as is the default, or the server as well.
    enum Reader: Sendable { case device, server }

    @MainActor
    final class Setting { var isOn = true }

    /// An account on one device, with an open Quick Add form whose draft is a file.
    @MainActor
    final class Device {
        let h: Harness
        /// The running app's repository. ``h`` has another one of the same account and store.
        private(set) var session: LiveRepository
        private(set) var lists: TaskLists
        private(set) var add: QuickAddModel
        /// Stops the server's answers on their way to the form.
        let answers = Hold()
        /// The app's setting to recognise words at all.
        let recognition = Setting()
        /// The projects that the server finds by name.
        var named: [String: ProjectID]
        private let reader: Reader
        let folder: URL
        private var run: Task<Void, Never>

        /// - Parameter shared: Those of the projects that belong to Alex, who sees everything in them.
        init(_ projects: [String: ProjectID], shared: Set<ProjectID>, readBy reader: Reader = .server) async throws {
            let h = try await Harness(.sqlite, userID: "u-me")
            h.server.update { $0.memberships = shared.sorted { $0.rawValue < $1.rawValue }.map(Self.membership) }
            for (index, project) in projects.sorted(by: { $0.key < $1.key }).enumerated() {
                h.server.write("project", project.value.rawValue, "name", .string(project.key), ts: 2)
                h.server.write("project", project.value.rawValue, "position", .number(Double(index + 1)), ts: 2)
            }
            await h.repository.refresh()
            try await h.store.write { try $0.setSyncMetadata(Data("u-me".utf8), for: AccountIdentity.key) }
            let session = LiveRestoreListMoveTests.session(h)
            let lists = Self.window(session)
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("two-names-\(UUID().uuidString)", isDirectory: true)
            (self.h, self.session, self.lists, self.reader, self.folder) = (h, session, lists, reader, folder)
            named = projects
            run = Task { await lists.run() }
            add = Self.open(h, lists, folder, reader, answers, recognition)
            add.present(in: .inbox)
            try await hears()
            try #require(Set(lists.projects.projects.map(\.id)) == Set(projects.values))
        }

        static func membership(_ project: ProjectID) -> JSONValue { membership(project, owner: "u-other") }
        static func membership(_ project: ProjectID, owner: String, role: String = "admin") -> JSONValue {
            .object([
                "projectId": .string(project.rawValue), "role": .string(role), "ownerId": .string(owner),
                "members": .array([
                    .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string(role)]),
                    .object(["userId": .string(owner), "name": .string("Alex"), "role": .string("owner")]),
                ]),
            ])
        }

        /// The window of a session.
        private static func window(_ session: LiveRepository) -> TaskLists {
            TaskLists(
                repository: WorkspaceScopedRepository(
                    base: session,
                    selection: WorkspaceSelection(account: "u-me", store: InMemoryWorkspaceChoiceStore())),
                toastDuration: .seconds(60), now: { Fixtures.referenceDate }, calendar: Fixtures.referenceCalendar)
        }

        private static func open(
            _ h: Harness, _ lists: TaskLists, _ folder: URL, _ reader: Reader, _ answers: Hold, _ recognition: Setting
        ) -> QuickAddModel {
            let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
            let add = QuickAddModel(
                repository: lists.repository, projects: lists.projects,
                store: FileQuickAddDraftStore(url: folder.appendingPathComponent("draft.json")),
                parsing: LiveRevokedOpenFormTests.HeldAnswers(
                    base: LocalFirstQuickAddParser(
                        local: LocalQuickAddParser(repository: lists.repository, calendar: calendar, now: { now }),
                        server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                        timeout: .seconds(60), mode: { reader == .server ? .automatic : .onDevice }),
                    hold: answers),
                recognitionEnabled: { recognition.isOn },
                // A line is read by `pause()` or a save. The server answers or fails at once, and a save waits for
                // that, not for three seconds of a busy Mac.
                parseDelay: .seconds(3_600), serverInterval: .zero,
                sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, calendar: calendar, now: { now })
            add.team = lists.team
            return add
        }

        func close() {
            run.cancel()
            add.invalidate()
            try? FileManager.default.removeItem(at: folder)
        }

        /// The window lists the projects that are stored.
        private func listed() async throws {
            let stored = Set(try await h.repository.currentProjects().map(\.id))
            let isListed = await LiveRestoreOpenDetailTests.eventually {
                self.lists.projects.hasLoaded && Set(self.lists.projects.projects.map(\.id)) == stored
            }
            try #require(isListed)
        }

        /// The window lists the projects that are stored, and the form has heard of every restore.
        func hears() async throws {
            let mark = try await h.repository.restoreMark()
            let stored = Set(try await h.repository.currentProjects().map(\.id))
            let isHeard = await LiveRestoreOpenDetailTests.eventually {
                self.lists.projects.hasLoaded && Set(self.lists.projects.projects.map(\.id)) == stored
                    && self.add.restoreMark == mark
            }
            try #require(isHeard)
        }

        // MARK: What the user does

        func type(_ text: String) { LiveRestoreTypedProjectTests.type(text, in: add) }

        /// Deletes `word` and types it again, without a pause.
        func retype(_ word: String) throws {
            let line = add.title
            add.title = line.replacingCharacters(in: try #require(line.range(of: word)), with: "")
            add.title = line
        }

        /// The server is ready for the line as it is.
        func expectQuestion() throws {
            let answer = LiveTwoNamesTests.answer(to: add.title, named: named)
            let text = String(decoding: try JSONSerialization.data(withJSONObject: answer), as: UTF8.self)
            h.server.update { $0.quickAddAnswer = text }
        }

        /// Typing pauses, and the line is read.
        func pause() async throws {
            try expectQuestion()
            await add.parseNow()
        }

        /// Add, or Return.
        func press() async throws -> Bool {
            try expectQuestion()
            return await add.save()
        }

        func choose(_ project: ProjectID?) throws {
            add.shownProject = try project.map { id in try #require(add.projectOptions.first { $0.id == id }).shown }
        }

        func set(offline: Bool) { h.server.update { $0.network = offline ? .offline : .up } }

        /// The app ends.
        func quit() { add.invalidate() }

        /// The stored draft has `value` in `field`, or nothing, as a version wrote it that didn't have it.
        func store(_ value: Any?, in field: String) throws {
            let url = folder.appendingPathComponent("draft.json")
            var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
            var draft = try #require(file["draft"] as? [String: Any])
            draft[field] = value
            file["draft"] = draft
            try JSONSerialization.data(withJSONObject: file).write(to: url)
        }

        /// What the stored draft has in `field`.
        func stored(_ field: String) throws -> Any? {
            let data = try Data(contentsOf: folder.appendingPathComponent("draft.json"))
            let file = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(file["draft"] as? [String: Any])[field]
        }

        /// The app is started again, and the form opens with the draft of the file. The new window lists the projects
        /// that are stored then.
        /// - Parameter isListed: Whether it does before the form opens.
        func relaunch(isListed: Bool = true) async throws {
            quit()
            run.cancel()
            await run.value
            session = LiveRestoreListMoveTests.session(h)
            let lists = Self.window(session)
            self.lists = lists
            if isListed {
                run = Task { await lists.run() }
                try await listed()
            }
            add = Self.open(h, lists, folder, reader, answers, recognition)
            try #require(add.presentRestoredDraft())
            if !isListed { run = Task { await lists.run() } }
            await add.waitUntilReady()
            try await hears()
        }

        // MARK: What happens to "Plans"

        /// - Parameter isListed: Whether the window has heard of it, too.
        func lose(_ loss: Loss, isListed: Bool = true) async throws {
            if !isListed {
                run.cancel()
                await run.value
            }
            named["Plans"] = nil
            switch loss {
            case .revoked, .purged:
                h.server.update {
                    $0.memberships?.removeAll { $0 == Self.membership("plans") }
                    $0.refuse = { $0.value == .string("plans") ? "forbidden" : nil }
                }
                if loss == .purged { h.server.purge("project", "plans") }
            case .deleted: h.server.write("project", "plans", "deleted_at", .number(1_773_223_100_000), ts: 3)
            }
            try await LiveRestoreOpenDetailTests.settle(h)
            try #require(try await !h.repository.currentProjects().map(\.id).contains("plans"))
            if isListed { try await hears() }
        }

        // MARK: Where the text is

        var draft: QuickAddDraft? { FileQuickAddDraftStore(url: folder.appendingPathComponent("draft.json")).load() }

        /// Where the text is now, and once everything that waited was sent.
        func places() async throws -> Places {
            func isText(_ value: JSONValue?) -> Bool {
                if case let .string(title)? = value { title.contains(LiveTwoNamesTests.title) } else { false }
            }
            func name(_ value: JSONValue?) -> String {
                if case let .string(id)? = value { id } else { "Inbox" }
            }
            // Wherever they are: the Inbox alone doesn't list a task with a date.
            let tasks = try await h.store.searchSnapshot(LiveTwoNamesTests.title)
            let outbox = try await h.outbox()
            let titles = outbox.filter { $0.entity.kind == .task && $0.field == "title" && isText(jsonValue($0.value)) }
            let queued = titles.map { title in
                name(
                    outbox.last { $0.entity == title.entity && $0.field == "project_id" }.flatMap {
                        jsonValue($0.value)
                    })
            }
            await h.repository.flush()
            let ops = h.server.sentOps
            let sent = ops.filter { $0.entity == "task" && $0.field == "title" && isText($0.value) }.map { title in
                name(ops.last { $0.entityId == title.entityId && $0.field == "project_id" }?.value)
            }
            return Places(
                stored: tasks.filter { $0.title.contains(LiveTwoNamesTests.title) }.map {
                    $0.projectID?.rawValue ?? "Inbox"
                },
                queued: queued, sent: sent)
        }
    }

    /// However often Add is pressed: the form and the file keep the text, and it is nowhere else.
    func expectWaiting(
        _ device: Device, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let line = device.add.title
        for _ in 1...2 {
            #expect(try await device.press() == false, note, sourceLocation: sourceLocation)
        }
        #expect(try await device.places() == .nowhere, note, sourceLocation: sourceLocation)
        let add = device.add
        #expect(add.failure == .projectUnavailable && add.isPresented, note, sourceLocation: sourceLocation)
        #expect(add.title == line && device.draft?.title == line, note, sourceLocation: sourceLocation)
        // A window that has not heard of it yet still lists Plans.
        #expect(add.projectName == nil || add.projectName == "Plans", note, sourceLocation: sourceLocation)
    }

    /// One press of Add makes one task of it there, and the server gets it.
    func expectSaved(
        _ device: Device, in project: ProjectID?, titled title: String, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(try await device.press(), note, sourceLocation: sourceLocation)
        #expect(device.add.lastSaved?.task.title == title, note, sourceLocation: sourceLocation)
        #expect(try await device.places() == .once(project), note, sourceLocation: sourceLocation)
        #expect(device.draft == nil, note, sourceLocation: sourceLocation)
    }

    // MARK: - "#Haus #Work": nobody has Haus, and Work is here

    /// When the app is started again.
    enum Relaunch: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case never
        case beforeAdd = "before Add was pressed offline"
        case afterAdd = "after Add was pressed offline"
        var testDescription: String { rawValue }
    }

    func unknownFirst() async throws -> Device {
        let device = try await Device(["Work": "work"], shared: ["work"])
        device.set(offline: true)
        device.type(Self.title + " #Haus #Work")
        return device
    }

    /// The word waits for the server's answer alone. The draft doesn't say so, so after a relaunch the user decides.
    @Test(
        "Refused offline, the text goes to Work with the next Add once the server names only Work, but not after a relaunch",
        arguments: Relaunch.allCases, [false, true])
    func unknown(_ relaunch: Relaunch, pauses: Bool) async throws {
        let device = try await unknownFirst()
        defer { device.close() }
        if pauses {
            try await device.pause()
            #expect(device.add.projectName == "Work", "What this device reads")
        }
        if relaunch == .beforeAdd { try await device.relaunch() }
        try await expectWaiting(device, "Offline")
        #expect(device.add.tokens.map(\.text) == ["#Haus"], "It waits for this word")
        if relaunch == .afterAdd { try await device.relaunch() }
        device.set(offline: false)
        if pauses {
            try await device.pause()
            #expect(try await device.places() == .nowhere, "An answer saves nothing")
            #expect(device.add.projectName == (relaunch == .afterAdd ? nil : "Work"))
        }
        guard relaunch == .afterAdd else {
            return try await expectSaved(device, in: "work", titled: Self.title + " #Haus")
        }
        try await expectWaiting(device, "Online")
        device.type(" today")
        try await expectWaiting(device, "Typed on")
        try await device.relaunch()
        try await expectWaiting(device, "Opened again")
    }

    /// What the user does with the text that waits.
    enum Decision: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case workChosen = "Work in the menu"
        case inboxChosen = "the Inbox in the menu"
        case cleared = "the × of the chip"
        case hausDeleted = "#Haus deleted"
        case hausQuoted = "#Haus in quotes"
        case workTyped = "#Work typed again"
        case hausTyped = "#Haus typed again"
        var testDescription: String { rawValue }

        /// Whether the server has to say that it has no Haus.
        var needsAnswer: Bool { self == .workTyped || self == .hausTyped }
        var project: ProjectID? { self == .inboxChosen || self == .cleared ? nil : "work" }
        var title: String {
            let words =
                switch self {
                case .workChosen, .inboxChosen, .cleared: " #Haus #Work"
                case .hausDeleted: ""
                case .hausQuoted: " \"#Haus\""
                case .workTyped, .hausTyped: " #Haus"
                }
            return LiveTwoNamesTests.title + words
        }

        @MainActor
        func perform(on device: Device) throws {
            switch self {
            case .workChosen: try device.choose("work")
            case .inboxChosen: try device.choose(nil)
            case .cleared: device.add.clear(.project)
            case .hausDeleted: device.add.title = LiveTwoNamesTests.title + " #Work"
            case .hausQuoted: device.add.title = LiveTwoNamesTests.title + " \"#Haus\" #Work"
            case .workTyped: try device.retype("#Work")
            case .hausTyped: try device.retype("#Haus")
            }
        }
    }

    @Test(
        "While the text waits, the user can decide, also after a relaunch", arguments: Decision.allCases, [false, true])
    func unknownDecided(_ decision: Decision, isRelaunched: Bool) async throws {
        for isOffline in [false, true] {
            let note: Comment = "offline: \(isOffline)"
            let device = try await unknownFirst()
            defer { device.close() }
            #expect(try await device.press() == false, note)
            if isRelaunched { try await device.relaunch() }
            device.set(offline: isOffline)
            try decision.perform(on: device)
            if isOffline, decision.needsAnswer {
                try await expectWaiting(device, "Still nobody says that there is no Haus")
                device.set(offline: false)
            }
            #expect(try await device.places() == .nowhere, "The decision alone saves nothing")
            #expect(try await device.press(), note)
            #expect(device.add.lastSaved?.task.title == decision.title, note)
            device.set(offline: false)
            #expect(try await device.places().sent == [decision.project?.rawValue ?? "Inbox"], note)
        }
    }

    // MARK: - "#Plans #Hobby": both are here, Plans counts, and then it goes

    /// How "Plans" leaves the account.
    enum Loss: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// It is Alex's, who takes the account out of it.
        case revoked = "the access to it ends"
        /// It is Alex's, who deletes it for good.
        case purged = "its owner deletes it"
        /// It is the account's own, deleted on another device.
        case deleted = "it is deleted on another device"
        var testDescription: String { rawValue }
    }

    func plansCounts(_ loss: Loss) async throws -> Device {
        let device = try await Device(
            ["Plans": "plans", "Hobby": "hobby"], shared: loss == .deleted ? ["hobby"] : ["plans", "hobby"])
        device.type(Self.title + " #Plans #Hobby")
        try await device.pause()
        try #require(device.add.projectID == "plans" && device.add.projectName == "Plans")
        return device
    }

    /// What comes after that, none of which says anything about "Hobby".
    enum Course: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case added = "Add at once"
        case readAgain = "read again"
        case typedOn = "typed on, Add at once"
        case typedOnAndRead = "typed on, read"
        case typedOnOffline = "typed on offline"
        case refusedAndTypedOn = "Add, then typed on"
        case typedOnUnheard = "typed on before the window lists it"
        case relaunched = "relaunched"
        case readAndRelaunched = "typed on, read, relaunched"
        case goneMeanwhile = "gone while the app was closed"
        var testDescription: String { rawValue }

        @MainActor
        func perform(on device: Device, _ loss: Loss) async throws {
            if self == .goneMeanwhile { device.quit() }
            try await device.lose(loss, isListed: self != .typedOnUnheard)
            switch self {
            case .added: break
            case .readAgain: try await device.pause()
            case .typedOn, .typedOnUnheard: device.type(" today")
            case .typedOnAndRead:
                device.type(" today")
                try await device.pause()
            case .typedOnOffline:
                device.set(offline: true)
                device.type(" today")
            case .refusedAndTypedOn:
                #expect(try await device.press() == false)
                device.type(" today")
            case .relaunched, .goneMeanwhile:
                try await device.relaunch()
                try await device.pause()
            case .readAndRelaunched:
                device.type(" today")
                try await device.pause()
                try await device.relaunch()
            }
        }
    }

    /// "The form says that the project is unavailable and keeps the text. [...] The user chooses again."
    /// (docs/shared-project-restore-warning.md, "Open Quick Add and Ramble forms")
    @Test(
        "When Plans goes, the shared project named behind it doesn't get the text", arguments: Loss.allCases,
        Course.allCases)
    func firstGoes(_ loss: Loss, _ course: Course) async throws {
        let device = try await plansCounts(loss)
        defer { device.close() }
        try await course.perform(on: device, loss)
        try await expectWaiting(device)
        device.set(offline: false)
        #expect(try await device.places() == .nowhere, "Nor later")
    }

    /// Of two names that it has, this device takes neither once typing pauses. Until then the first one counts.
    @Test("Nor when only this device reads the line", arguments: Loss.allCases)
    func firstGoesOnDevice(_ loss: Loss) async throws {
        let device = try await Device(
            ["Plans": "plans", "Hobby": "hobby"], shared: loss == .deleted ? ["hobby"] : ["plans", "hobby"],
            readBy: .device)
        defer { device.close() }
        device.type(Self.title + " #Plans")
        try await device.pause()
        device.type(" #Hobby")
        try #require(device.add.projectName == "Plans")
        try await device.lose(loss)
        try await expectWaiting(device)
    }

    /// How the user says where the text goes instead.
    enum Again: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case hobbyTyped = "#Hobby typed again"
        case hobbyChosen = "Hobby in the menu"
        case inboxChosen = "the Inbox in the menu"
        case cleared = "the × of the chip"
        case plansDeleted = "#Plans deleted"
        var testDescription: String { rawValue }

        var project: ProjectID? { self == .inboxChosen || self == .cleared ? nil : "hobby" }
        var title: String {
            let words =
                switch self {
                case .hobbyTyped: " #Plans"
                case .hobbyChosen, .inboxChosen, .cleared: " #Plans #Hobby"
                case .plansDeleted: ""
                }
            return LiveTwoNamesTests.title + words
        }

        @MainActor
        func perform(on device: Device) throws {
            switch self {
            case .hobbyTyped: try device.retype("#Hobby")
            case .hobbyChosen: try device.choose("hobby")
            case .inboxChosen: try device.choose(nil)
            case .cleared: device.add.clear(.project)
            case .plansDeleted: device.add.title = LiveTwoNamesTests.title + " #Hobby"
            }
        }
    }

    @Test("Once the user chooses again, the text goes there", arguments: Again.allCases, [false, true])
    func firstGoesAndChosenAgain(_ again: Again, isRelaunched: Bool) async throws {
        let device = try await plansCounts(.revoked)
        defer { device.close() }
        try await device.lose(.revoked)
        try await expectWaiting(device)
        if isRelaunched { try await device.relaunch() }
        try again.perform(on: device)
        if isRelaunched, again == .plansDeleted {
            // The stored line says that the projects changed since, not which. So "#Hobby" has to be typed again.
            try await expectWaiting(device)
            try device.retype("#Hobby")
        }
        // Typing pauses for a quarter of a second before the user reaches Add.
        try await device.pause()
        #expect(try await device.places() == .nowhere, "The choice alone saves nothing")
        try await expectSaved(device, in: again.project, titled: again.title)
    }
}
