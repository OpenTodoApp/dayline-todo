import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Issue #81: what a 1.25.1 server says of a line with several `#words`, or a name with a mark in it, and where the
/// task goes. The server takes the first `#word` it has a project for. Every other one is `unmatched`, also if it has
/// a project for that one, too, so the word can still be one that this device doesn't have yet. A name ends at the
/// next space, but not at a mark: "#Garden&Shed" is one word.
///
/// The server here gives only recorded answers (Fixtures/quick-add-parse-v1.25.1.json). A line without one fails the
/// test. ``QuickAddUnansweredProjectTests`` has the wait for an answer. Invented data only.
@Suite("Quick Add: which project a 1.25.1 server takes from a line", .timeLimit(.minutes(5)))
@MainActor
struct QuickAddRecordedAnswerTests {
    // MARK: - The recorded answers

    private struct Recording: Decodable, Sendable {
        var serverProjects: [String: ProjectID]
        var line: String
        var today: String
        var now: String
        var answer: QuickAddParseAnswer
    }

    private nonisolated static let recordings: [Recording] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("OpenTodoAPITests/Fixtures/quick-add-parse-v1.25.1.json")
        return (try? JSONDecoder().decode([Recording].self, from: Data(contentsOf: url))) ?? []
    }()

    private nonisolated static let ids = recordings.reduce(into: [String: ProjectID]()) {
        $0.merge($1.serverProjects) { first, _ in first }
    }

    /// 23 December 2026, 09:30, as sent with every recorded line.
    private nonisolated static let now = Date(timeIntervalSince1970: 1_798_014_600)

    /// The parse route of a server that has these projects.
    private final class Server: Sendable {
        private let state: Mutex<(has: Set<String>, isOffline: Bool, asked: [String])>

        init(_ projects: Set<String>) { state = Mutex((projects, false, [])) }

        var asked: [String] { state.withLock { $0.asked } }
        func set(offline: Bool) { state.withLock { $0.isOffline = offline } }

        func answer(_ line: String, _ today: CalendarDay, _ now: WallTime) throws -> QuickAddParseAnswer? {
            let (projects, isOffline) = state.withLock { state in
                state.asked.append(line)
                return (state.has, state.isOffline)
            }
            if isOffline { throw AppError.offline }
            guard
                let recording = recordings.first(where: { $0.line == line && Set($0.serverProjects.keys) == projects }),
                recording.today == today.description, recording.now == now.description
            else {
                Issue.record("There is no answer for \(line) of a server with \(projects.sorted()), at this time")
                throw AppError.contract()
            }
            return recording.answer
        }
    }

    // MARK: - One device

    private let repository = FixtureRepository(
        projects: [], calendar: Fixtures.referenceCalendar, now: { Self.now })
    private let projects: ProjectsModel

    init() {
        projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
    }

    /// The device gets the projects, and the window lists them.
    private func sync(_ names: String...) async throws {
        for name in names {
            let id = try #require(Self.ids[name])
            _ = try await repository.perform(
                StructureCommand(.createProject(id, name: name, color: "#22c55e", parentID: nil, workspaceID: nil)))
        }
        projects.apply(try await repository.currentProjects())
    }

    /// - Parameter server: `nil` for an encrypted account, which has no route to ask.
    private func quickAdd(
        _ server: Server?, relaunching draft: QuickAddDraft? = nil, mode: QuickAddRecognitionMode = .automatic
    ) throws -> QuickAddModel {
        let (calendar, now) = (Fixtures.referenceCalendar, { @Sendable in Self.now })
        let device = LocalQuickAddParser(repository: repository, calendar: calendar, now: now)
        let store = InMemoryQuickAddDraftStore(
            draft: try draft.map { try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode($0)) })
        let add = QuickAddModel(
            repository: repository, projects: projects, store: store,
            parsing: server.map { server in
                LocalFirstQuickAddParser(
                    local: device,
                    server: ServerQuickAddParser(calendar: calendar, now: now) { try server.answer($0, $1, $2) },
                    mode: { mode })
            } ?? device,
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), serverInterval: .zero,
            // The server answers or fails at once. A save waits for that, not for three seconds of a busy Mac.
            sleep: { _ in try await Task.sleep(for: .seconds(3_600)) }, calendar: calendar, now: now)
        add.present(in: .inbox)
        return add
    }

    /// Add keeps the text, says that the project is unavailable, and nothing says that a task was added.
    private func expectKept(
        _ add: QuickAddModel, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let line = add.title
        #expect(await add.save() == false, note, sourceLocation: sourceLocation)
        #expect(add.failure == .projectUnavailable && add.title == line, note, sourceLocation: sourceLocation)
        #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
        #expect(add.isPresented && add.lastSaved == nil, note, sourceLocation: sourceLocation)
        #expect(await repository.allTasks().isEmpty, note, sourceLocation: sourceLocation)
    }

    /// Add makes one task in the project of that name; `nil` for the Inbox.
    private func expectSaved(
        _ add: QuickAddModel, _ title: String, in project: String?, due: CalendarDay? = nil, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(await add.save(), note, sourceLocation: sourceLocation)
        let tasks = await repository.allTasks()
        #expect(tasks.map(\.title) == [title], note, sourceLocation: sourceLocation)
        #expect(tasks.map(\.projectID) == [project.flatMap { Self.ids[$0] }], note, sourceLocation: sourceLocation)
        #expect(tasks.map(\.due?.date) == [due], note, sourceLocation: sourceLocation)
    }

    /// Deletes `word` and types it again, without a pause.
    private func retype(_ word: String, in add: QuickAddModel) throws {
        let line = add.title
        add.title = line.replacingCharacters(in: try #require(line.range(of: word)), with: "")
        add.title = line
    }

    /// When Add is pressed.
    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case atOnce = "before typing paused"
        case answered = "after the answer"
        var testDescription: String { rawValue }
    }

    @Test("The recordings are there")
    func recorded() {
        #expect(Self.recordings.count == 38)
        #expect(Self.ids.count == 7)
    }

    /// The app goes by the words that the answer names, so they have to be the server's.
    @Test(
        "A project's words are the ones the server took",
        arguments: [
            ("Geschenk #Haus #Work", "#Haus", 9..<14), ("Geschenk #Haus, bitte", "#Haus,", 9..<15),
            ("Tools #Garden&Shed", "#Garden&Shed", 6..<18), ("Tools #Garden Shed Roof", "#Garden", 6..<13),
            ("Tools #Garden Friday", "#Garden", 6..<13), ("Geschenk #Haus.", nil, nil),
        ] as [(String, String?, Range<Int>?)])
    func words(_ line: String, _ words: String?, _ range: Range<Int>?) throws {
        let recording = try #require(Self.recordings.first { $0.line == line })
        let result = QuickAddParseMapping.result(for: recording.answer, line: line)
        let project = result.tokens.filter { $0.option == .project }
        #expect(project.map(\.text) == [words].compactMap(\.self))
        #expect(project.map(\.range) == [range].compactMap(\.self))
    }

    // MARK: - Two #words

    /// A line of two names, and what becomes of it on a device that has only "Work".
    struct Pair: Sendable, CustomTestStringConvertible {
        var words: String
        var server: Set<String>
        /// The title of the task in Work; `nil` when the text has to stay.
        var title: String?
        var testDescription: String { "\(words), the server has \(server.sorted().joined(separator: " and "))" }

        static let all = [
            Pair(words: "#Haus #Work", server: ["Work", "Haus"], title: nil),
            Pair(words: "#Work #Haus", server: ["Work", "Haus"], title: "Geschenk #Haus"),
            // Not sent yet, or gone with a restore: Work is only on the device.
            Pair(words: "#Haus #Work", server: ["Haus"], title: nil),
            Pair(words: "#Work #Haus", server: ["Haus"], title: nil),
            // Nobody has Haus.
            Pair(words: "#Haus #Work", server: ["Work"], title: "Geschenk #Haus"),
            Pair(words: "#Work #Haus", server: ["Work"], title: "Geschenk #Haus"),
        ]
        static let kept = all.filter { $0.title == nil }
        static let saved = all.filter { $0.title != nil }
    }

    @Test("The first #word that the server has a project for counts", arguments: Pair.all, Moment.allCases)
    func pair(_ pair: Pair, _ moment: Moment) async throws {
        try await sync("Work")
        let server = Server(pair.server)
        let add = try quickAdd(server)
        add.title = "Geschenk " + pair.words
        if moment == .answered { await add.parseNow() }
        if let title = pair.title { await expectSaved(add, title, in: "Work") } else { await expectKept(add) }
        #expect(server.asked.count == 1, "Add asks only what nobody has said")
    }

    /// Until December 2026 only the word that the device reads was compared with the ones that wait: it went to Work.
    @Test(
        "Another title typed after the answer changes nothing, also when Add is pressed at once or offline",
        arguments: Pair.all, [false, true])
    func anotherTitle(_ pair: Pair, isOffline: Bool) async throws {
        try await sync("Work")
        for pauses in [false, true] where !pauses || isOffline {
            let server = Server(pair.server)
            let add = try quickAdd(server)
            add.title = "Geschenk " + pair.words
            await add.parseNow()
            server.set(offline: isOffline)
            add.title = "Geschenke " + pair.words
            if pauses { await add.parseNow() }
            let asked = server.asked.count
            if pair.title == nil {
                await expectKept(add, "paused: \(pauses)")
            } else {
                #expect(await add.save(), "paused: \(pauses)")
                #expect(add.lastSaved?.task.title == "Geschenke #Haus", "paused: \(pauses)")
                #expect(add.lastSaved?.task.projectID == Self.ids["Work"], "paused: \(pauses)")
            }
            #expect(server.asked.count == asked, "The server has said it")
            add.title = ""
            add.invalidate()
        }
    }

    @Test("Opened again, the text still waits, whoever reads it", arguments: Pair.kept)
    func openedAgain(_ pair: Pair) async throws {
        try await sync("Work")
        let server = Server(pair.server)
        let first = try quickAdd(server)
        first.title = "Geschenk " + pair.words
        await first.parseNow()
        let draft = first.draft
        first.invalidate()
        for (reader, mode, isOffline) in [
            (server, QuickAddRecognitionMode.automatic, false), (server, .automatic, true), (server, .onDevice, false),
            (nil, .onDevice, false),
        ] {
            for (typesOn, pauses) in [(false, false), (true, false), (true, true)] {
                let note: Comment =
                    "\(reader == nil ? "encrypted" : "\(mode)"), offline: \(isOffline), \(typesOn), \(pauses)"
                server.set(offline: isOffline)
                let asked = server.asked.count
                let add = try quickAdd(reader, relaunching: draft, mode: mode)
                if typesOn { add.title = "Geschenke " + pair.words }
                if pauses { await add.parseNow() }
                await expectKept(add, note)
                #expect(mode == .automatic || server.asked.count == asked, note)
                add.invalidate()
            }
        }
    }

    @Test("A word that only the device has can still be typed or left alone, and takes the text", arguments: Pair.kept)
    func onlyTheOther(_ pair: Pair) async throws {
        try await sync("Work")
        let server = Server(pair.server)
        for isOpenedAgain in [false, true] {
            server.set(offline: false)
            var add = try quickAdd(server)
            add.title = "Geschenk " + pair.words
            await add.parseNow()
            #expect(await add.save() == false)
            if isOpenedAgain {
                let draft = add.draft
                add.invalidate()
                add = try quickAdd(server, relaunching: draft)
            }
            server.set(offline: true)
            // Deleted, "#Haus" says nothing any more.
            add.title = "Geschenk #Work"
            #expect(await add.save(), "opened again: \(isOpenedAgain)")
            #expect(add.lastSaved?.task.title == "Geschenk", "opened again: \(isOpenedAgain)")
            #expect(add.lastSaved?.task.projectID == Self.ids["Work"], "opened again: \(isOpenedAgain)")
        }
    }

    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case inbox = "the Inbox"
        case project = "Work"
        var testDescription: String { rawValue }
    }

    @Test("The Inbox and a project can be chosen while the text waits", arguments: Pair.kept, Choice.allCases)
    func chosen(_ pair: Pair, _ choice: Choice) async throws {
        try await sync("Work")
        for typesOn in [false, true] {
            let server = Server(pair.server)
            let add = try quickAdd(server)
            add.title = "Geschenk " + pair.words
            await add.parseNow()
            #expect(await add.save() == false)
            add.shownProject = choice == .inbox ? nil : try #require(add.projectOptions.first).shown
            server.set(offline: true)
            if typesOn { add.title = "Geschenke " + pair.words }
            #expect(await add.save(), "typed on: \(typesOn)")
            #expect(add.lastSaved?.task.title == (typesOn ? "Geschenke " : "Geschenk ") + pair.words)
            #expect(add.lastSaved?.task.projectID == (choice == .inbox ? nil : Self.ids["Work"]))
            #expect(server.asked.count == 1, "What the user chose isn't asked")
        }
    }

    @Test(
        "The sync alone confirms nothing, the word typed again after it does",
        arguments: Pair.kept, Moment.allCases)
    func synced(_ pair: Pair, _ moment: Moment) async throws {
        try await expectSyncedOnly(pair, moment, isOpenedAgain: false)
    }

    @Test("Nor do the sync and opening the draft again", arguments: Pair.kept, Moment.allCases)
    func syncedAndOpened(_ pair: Pair, _ moment: Moment) async throws {
        try await expectSyncedOnly(pair, moment, isOpenedAgain: true)
    }

    private func expectSyncedOnly(_ pair: Pair, _ moment: Moment, isOpenedAgain: Bool) async throws {
        try await sync("Work")
        let server = Server(pair.server)
        var add = try quickAdd(server)
        add.title = "Geschenk " + pair.words
        await add.parseNow()
        await expectKept(add)
        try await sync("Haus")
        if isOpenedAgain {
            let draft = add.draft
            add.invalidate()
            add = try quickAdd(server, relaunching: draft)
        }
        for title in ["Geschenk ", "Geschenke ", "Geschenk "] {
            add.title = title + pair.words
            await expectKept(add, "\(title)")
            await add.parseNow()
            await expectKept(add, "\(title), read again")
        }
        // Of two names that it has, the device alone takes neither. The server takes the first.
        try retype("#Haus", in: add)
        if moment == .answered { await add.parseNow() }
        await expectSaved(add, "Geschenk #Work", in: "Haus")
    }

    @Test("Typed again after the sync and saved offline, the text doesn't go to the Inbox", arguments: Pair.kept)
    func syncedOffline(_ pair: Pair) async throws {
        try await sync("Work")
        let server = Server(pair.server)
        let add = try quickAdd(server)
        add.title = "Geschenk " + pair.words
        await add.parseNow()
        try await sync("Haus")
        try retype("#Haus", in: add)
        server.set(offline: true)
        await expectKept(add, "Of two names that it has, the device takes neither")
        server.set(offline: false)
        await expectSaved(add, "Geschenk #Work", in: "Haus")
    }

    /// Alone, this device takes neither, and the text went to the Inbox if Add was pressed at once.
    @Test("Of two projects that this device has, the server takes the first", arguments: Moment.allCases)
    func bothHere(_ moment: Moment) async throws {
        try await sync("Work", "Haus")
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Haus #Work"
        server.set(offline: true)
        if moment == .answered { await add.parseNow() }
        #expect(add.projectID == nil)
        await expectKept(add, "As with a name that fits several projects")
        server.set(offline: false)
        await expectSaved(add, "Geschenk #Work", in: "Haus")
        add.present(in: .inbox)
        add.title = "Geschenk #Work #Haus"
        server.set(offline: true)
        #expect(await add.save() == false)
        add.shownProject = nil
        #expect(await add.save(), "The Inbox was chosen")
        #expect(add.lastSaved?.task.title == "Geschenk #Work #Haus" && add.lastSaved?.task.projectID == nil)
    }

    // MARK: - A word beside the one that counted

    /// `unmatched` said only that another word counted. Until December 2026 Add took it for an answer: the text went
    /// to the Inbox.
    @Test(
        "Once the word that counted is deleted, the other one is asked about",
        arguments: Moment.allCases, [false, true])
    func firstDeleted(_ moment: Moment, isOffline: Bool) async throws {
        try await sync("Work")
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Work #Haus"
        await add.parseNow()
        #expect(add.projectID == Self.ids["Work"])
        #expect(server.asked.count == 1)

        add.title = "Geschenk #Haus"
        server.set(offline: isOffline)
        if moment == .answered { await add.parseNow() }
        await expectKept(add)
        if !isOffline { #expect(server.asked == ["Geschenk #Work #Haus", "Geschenk #Haus"]) }
        // It is known by now.
        server.set(offline: true)
        for line in ["Geschenk #Haus #Work", "Geschenk #Haus"] {
            if isOffline { break }
            add.title = line
            await expectKept(add, "\(line)")
        }
        // Work is here, and typed alone it is meant.
        add.title = "Geschenk #Work"
        await expectSaved(add, "Geschenk", in: "Work")
    }

    @Test("A word that the server passed over is text, also once the other one is deleted")
    func passedOver() async throws {
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Nix #Haus"
        await add.parseNow()
        await expectKept(add)
        add.title = "Geschenk #Nix"
        await expectSaved(add, "Geschenk #Nix", in: nil)
        #expect(server.asked == ["Geschenk #Nix #Haus"], "It was asked about Nix as well")
    }

    @Test("A word that waits still waits after another one counted")
    func waitsBeside() async throws {
        try await sync("Work")
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Haus"
        await add.parseNow()
        await expectKept(add)
        // Typed before it, Work counts for the server.
        add.title = "Geschenk #Work #Haus"
        await add.parseNow()
        #expect(add.projectID == Self.ids["Work"])
        server.set(offline: true)
        add.title = "Geschenk #Haus"
        await expectKept(add)
        #expect(server.asked == ["Geschenk #Haus", "Geschenk #Work #Haus"])
    }

    @Test(
        "A project typed in front of a word that waits is asked about, and takes the text if it counts",
        arguments: [false, true])
    func typedInFront(isOnServer: Bool) async throws {
        try await sync("Work")
        let server = Server(isOnServer ? ["Work", "Haus"] : ["Haus"])
        let add = try quickAdd(server)
        // "#Haus" waits, and nobody has asked about Work.
        add.title = "Geschenk #Haus #Work"
        await add.parseNow()
        await expectKept(add)
        server.set(offline: true)
        add.title = "Geschenk #Work #Haus"
        await expectKept(add, "Nobody says that Work counts")
        server.set(offline: false)
        if isOnServer { await expectSaved(add, "Geschenk #Haus", in: "Work") } else { await expectKept(add) }
    }

    // MARK: - A mark in the name or behind it

    @Test("\"#Garden&Shed\" is asked about, and doesn't mean the Garden of this device", arguments: Moment.allCases)
    func markInName(_ moment: Moment) async throws {
        try await sync("Garden")
        let server = Server(["Garden", "Garden & Shed"])
        let add = try quickAdd(server)
        add.title = "Tools #Garden&Shed"
        if moment == .answered { await add.parseNow() }
        await expectKept(add)
        #expect(server.asked == ["Tools #Garden&Shed"])
        server.set(offline: true)
        add.title = "Tool #Garden&Shed"
        await expectKept(add, "Known by now, also offline")
        await add.parseNow()
        await expectKept(add, "Read again")
        try retype("#Garden&Shed", in: add)
        await expectKept(add, "Typed again before the sync")
        let draft = add.draft
        add.invalidate()
        for mode in QuickAddRecognitionMode.allCases {
            let opened = try quickAdd(server, relaunching: draft, mode: mode)
            opened.title = "Tools #Garden&Shed"
            await expectKept(opened, "Opened again, \(mode)")
            opened.invalidate()
        }
    }

    @Test("Once it is here, \"#Garden&Shed\" typed again goes there, and not to Garden offline")
    func markInNameSynced() async throws {
        try await sync("Garden")
        let server = Server(["Garden", "Garden & Shed"])
        let add = try quickAdd(server)
        add.title = "Tools #Garden&Shed"
        await expectKept(add)
        try await sync("Garden & Shed")
        await expectKept(add, "The sync alone")
        add.title = "Tool #Garden&Shed"
        await expectKept(add, "Typed on, and saved at once")
        await add.parseNow()
        await expectKept(add, "Read again")

        try retype("#Garden&Shed", in: add)
        server.set(offline: true)
        await expectKept(add, "The device alone reads \"#Garden\"")
        server.set(offline: false)
        await expectSaved(add, "Tool", in: "Garden & Shed")
    }

    @Test("A project of this device that only the server reads keeps the text while it is typed on")
    func markInNameHere() async throws {
        try await sync("Garden", "Garden & Shed")
        let server = Server(["Garden", "Garden & Shed"])
        for (isOpenedAgain, pauses) in [(false, false), (false, true), (true, false), (true, true)] {
            let note: Comment = "opened again: \(isOpenedAgain), paused: \(pauses)"
            server.set(offline: false)
            var add = try quickAdd(server)
            add.title = "Tools #Garden&Shed"
            await add.parseNow()
            #expect(add.projectID == Self.ids["Garden & Shed"] && add.projectName == "Garden & Shed", note)
            server.set(offline: true)
            if isOpenedAgain {
                let draft = add.draft
                add.invalidate()
                add = try quickAdd(server, relaunching: draft)
            }
            add.title = "Tool #Garden&Shed"
            if pauses { await add.parseNow() }
            #expect(await add.save(), note)
            #expect(add.lastSaved?.task.projectID == Self.ids["Garden & Shed"], note)
            #expect(add.lastSaved?.task.title == "Tool", note)
        }
    }

    @Test("If the server has no such project either, \"#Garden&Shed\" is Garden, as before", arguments: Moment.allCases)
    func markWithoutProject(_ moment: Moment) async throws {
        try await sync("Garden")
        let server = Server(["Garden", "Garden Shed"])
        let add = try quickAdd(server)
        add.title = "Tools #Garden&Shed"
        if moment == .answered { await add.parseNow() }
        await expectSaved(add, "Tools &Shed", in: "Garden")
        #expect(server.asked.count == 1)
    }

    @Test("A name before a punctuation mark is asked about only if this device doesn't have it")
    func punctuation() async throws {
        let server = Server(["Work", "Haus"])
        // The server takes the mark for a part of the name and finds nothing.
        let add = try quickAdd(server)
        add.title = "Geschenk #Haus."
        await expectSaved(add, "Geschenk #Haus.", in: nil)
        #expect(server.asked == ["Geschenk #Haus."])

        try await sync("Haus")
        for mark in [".", "!", "?", ")", ","] {
            add.present(in: .inbox)
            add.title = "Geschenk #Haus\(mark)"
            #expect(await add.save(), "\(mark)")
            #expect(add.lastSaved?.task.projectID == Self.ids["Haus"], "\(mark)")
        }
        #expect(server.asked.count == 1, "The device can tell")
    }

    @Test("What was said of \"#Haus.\" isn't said of \"#Haus\"", arguments: Moment.allCases)
    func punctuationDeleted(_ moment: Moment) async throws {
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Haus."
        await add.parseNow()
        #expect(add.projectID == nil)
        add.title = "Geschenk #Haus"
        if moment == .answered { await add.parseNow() }
        await expectKept(add)
        #expect(server.asked == ["Geschenk #Haus.", "Geschenk #Haus"])
    }

    @Test("A comma behind the name doesn't belong to it", arguments: Moment.allCases)
    func comma(_ moment: Moment) async throws {
        let server = Server(["Work", "Haus"])
        let add = try quickAdd(server)
        add.title = "Geschenk #Haus, bitte"
        if moment == .answered { await add.parseNow() }
        await expectKept(add)
        server.set(offline: true)
        add.title = "Geschenke #Haus, bitte"
        await expectKept(add, "Typed on")
        try retype("#Haus,", in: add)
        await expectKept(add, "Typed again")
        try retype("#Haus", in: add)
        await expectKept(add, "Typed again without the comma")
        add.title = "Geschenk"
        add.title = "Geschenk #Haus"
        await expectKept(add, "The same name")
        #expect(server.asked.count == 1)
    }

    // MARK: - Names of several words

    /// The server ends a name at the space, so it never takes one of several words. Its answer names Garden, and
    /// asking again for the whole name wouldn't change that.
    @Test("With spaces in it, the name of a project that only the server has is Garden", arguments: Moment.allCases)
    func severalWords(_ moment: Moment) async throws {
        try await sync("Garden")
        let friday = CalendarDay(year: 2026, month: 12, day: 25)
        for (line, others, title, due) in [
            ("Tools #Garden Shed", ["Garden Shed"], "Tools Shed", nil),
            ("Tools #Garden Shed", ["Garden Shed Roof"], "Tools Shed", nil),
            ("Tools #Garden Shed Roof", ["Garden Shed Roof"], "Tools Shed Roof", nil),
            ("Tools #Garden & Shed", ["Garden & Shed"], "Tools & Shed", nil),
            ("Tools #Garden Friday", ["Garden Friday"], "Tools", friday),
        ] as [(String, [String], String, CalendarDay?)] {
            let server = Server(Set(others + ["Garden"]))
            let add = try quickAdd(server)
            add.title = line
            if moment == .answered { await add.parseNow() }
            #expect(await add.save(), "\(line)")
            #expect(add.lastSaved?.task.title == title, "\(line)")
            #expect(add.lastSaved?.task.projectID == Self.ids["Garden"], "\(line)")
            #expect(add.lastSaved?.task.due?.date == due, "\(line)")
        }
    }

    @Test("Typed on to the third word after the answer, it is still Garden")
    func thirdWord() async throws {
        try await sync("Garden")
        let server = Server(["Garden", "Garden Shed Roof"])
        let add = try quickAdd(server)
        add.title = "Tools #Garden Shed"
        await add.parseNow()
        add.title = "Tools #Garden Shed Roof"
        await expectSaved(add, "Tools Shed Roof", in: "Garden")
    }

    @Test("Without its spaces the name of several words is one that only the server knows")
    func joined() async throws {
        try await sync("Garden")
        for (words, project) in [
            ("#GardenShedRoof", "Garden Shed Roof"), ("#GardenFriday", "Garden Friday"),
            ("#Garden-Shed", "Garden Shed"),
        ] {
            let server = Server(["Garden", project])
            let add = try quickAdd(server)
            add.title = "Tools " + words
            await expectKept(add, "\(words)")
            add.title = ""
            add.invalidate()
        }
    }

    @Test(
        "A name of several words that this device has is read whole, whatever the server says",
        arguments: Moment.allCases)
    func severalWordsHere(_ moment: Moment) async throws {
        try await sync("Garden", "Garden Shed", "Garden Friday")
        for (line, others, project) in [
            ("Tools #Garden Shed", ["Garden Shed"], "Garden Shed"),
            ("Tools #Garden Friday", ["Garden Friday"], "Garden Friday"),
        ] {
            let server = Server(Set(others + ["Garden"]))
            let add = try quickAdd(server)
            add.title = line
            if moment == .answered { await add.parseNow() }
            for _ in 1...2 {
                let title = add.title
                add.title = title + " "
                add.title = title
            }
            #expect(await add.save(), "\(line)")
            #expect(add.lastSaved?.task.title == "Tools" && add.lastSaved?.task.due == nil, "\(line)")
            #expect(add.lastSaved?.task.projectID == Self.ids[project], "\(line)")
            #expect(server.asked.count == (moment == .answered ? 1 : 0), "The device can tell")
        }
    }

    // MARK: - No answer, and nobody to ask

    /// A line in which the server could take another project than the one that the device reads in it.
    struct Doubt: Sendable, CustomTestStringConvertible {
        var title: String
        var words: String
        /// The project that the device has and reads there.
        var here: String
        var server: Set<String>
        /// The title of the task in ``here`` once the server has answered; `nil` if the text has to stay.
        var saved: String?
        var line: String { title + " " + words }
        var testDescription: String { "\(line), the server has \(server.sorted().joined(separator: " and "))" }

        static let all = [
            Doubt(title: "Geschenk", words: "#Haus #Work", here: "Work", server: ["Work", "Haus"]),
            Doubt(title: "Geschenk", words: "#Haus #Work", here: "Work", server: ["Haus"]),
            Doubt(title: "Geschenk", words: "#Haus #Work", here: "Work", server: ["Work"], saved: "Geschenk #Haus"),
            Doubt(title: "Tools", words: "#Garden&Shed", here: "Garden", server: ["Garden", "Garden & Shed"]),
            Doubt(
                title: "Tools", words: "#Garden&Shed", here: "Garden", server: ["Garden", "Garden Shed"],
                saved: "Tools &Shed"),
        ]
    }

    /// Until December 2026 Work and Garden took the text.
    @Test(
        "Never answered, a word that the server could take for another project keeps the text until it answers",
        arguments: Doubt.all, [false, true])
    func neverAnsweredInDoubt(_ doubt: Doubt, pauses: Bool) async throws {
        try await sync(doubt.here)
        let server = Server(doubt.server)
        server.set(offline: true)
        let add = try quickAdd(server)
        for title in [doubt.title, doubt.title + "e", doubt.title + " bitte", doubt.title] {
            add.title = title + " " + doubt.words
            if pauses { await add.parseNow() }
            for _ in 1...2 { await expectKept(add, "\(title)") }
        }
        server.set(offline: false)
        let asked = server.asked.count
        if let title = doubt.saved {
            await expectSaved(add, title, in: doubt.here)
        } else {
            await expectKept(add, "The server has another project")
        }
        #expect(server.asked.count == asked + 1)
    }

    /// The user can also delete the word or put it in quotes.
    @Test("Never answered, the user can still say what is meant", arguments: Doubt.all, Choice.allCases)
    func neverAnsweredButChosen(_ doubt: Doubt, _ choice: Choice) async throws {
        try await sync(doubt.here)
        let server = Server(doubt.server)
        server.set(offline: true)
        for typesOn in [false, true] {
            let add = try quickAdd(server)
            add.title = doubt.line
            await expectKept(add)
            let asked = server.asked.count
            add.shownProject = choice == .inbox ? nil : try #require(add.projectOptions.first).shown
            if typesOn { add.title = "Neu: " + doubt.line }
            #expect(await add.save(), "typed on: \(typesOn)")
            let task = try #require(add.lastSaved?.task)
            #expect(task.title == (typesOn ? "Neu: " : "") + doubt.line)
            #expect(task.projectID == (choice == .inbox ? nil : Self.ids[doubt.here]))
            #expect(server.asked.count == asked, "What the user chose isn't asked")
            #expect(await add.undoLastSave())
        }
    }

    @Test("Never answered, the project of this device takes the text once it is named alone", arguments: [false, true])
    func neverAnsweredThenAlone(isOpenedAgain: Bool) async throws {
        try await sync("Work", "Garden")
        let server = Server([])
        server.set(offline: true)
        for (line, corrected, title, project) in [
            ("Geschenk #Haus #Work", "Geschenk #Work", "Geschenk", "Work"),
            ("Geschenk #Haus #Work", "Geschenk \"#Haus\" #Work", "Geschenk \"#Haus\"", "Work"),
            ("Tools #Garden&Shed", "Tools #Garden", "Tools", "Garden"),
            ("Tools #Garden&Shed", "Tools #Garden &Shed", "Tools &Shed", "Garden"),
        ] {
            var add = try quickAdd(server)
            add.title = line
            await expectKept(add)
            if isOpenedAgain {
                let draft = add.draft
                add.invalidate()
                add = try quickAdd(server, relaunching: draft)
                await expectKept(add, "Opened again")
            }
            add.title = corrected
            #expect(await add.save(), "\(corrected)")
            #expect(add.lastSaved?.task.title == title, "\(corrected)")
            #expect(add.lastSaved?.task.projectID == Self.ids[project], "\(corrected)")
            #expect(await add.undoLastSave())
        }
    }

    @Test("Never answered, the text waits in the stored draft as well", arguments: Doubt.all, [false, true])
    func neverAnsweredAndOpenedAgain(_ doubt: Doubt, isSavedFirst: Bool) async throws {
        try await sync(doubt.here)
        let server = Server(doubt.server)
        server.set(offline: true)
        let first = try quickAdd(server)
        first.title = doubt.line
        await first.parseNow()
        if isSavedFirst { await expectKept(first) }
        let draft = first.draft
        first.invalidate()
        for title in [doubt.title, doubt.title + "e"] {
            for pauses in [false, true] {
                let add = try quickAdd(server, relaunching: draft)
                add.title = title + " " + doubt.words
                if pauses { await add.parseNow() }
                await expectKept(add, "\(title), paused: \(pauses)")
                add.invalidate()
            }
        }
    }

    @Test("What the server said holds offline: a word that it has no project for changes nothing")
    func answeredThenOffline() async throws {
        try await sync("Work", "Garden")
        for doubt in Doubt.all where doubt.saved != nil {
            let server = Server(doubt.server)
            let add = try quickAdd(server)
            add.title = doubt.line
            await add.parseNow()
            server.set(offline: true)
            add.title = "Neu: " + doubt.line
            #expect(await add.save(), "\(doubt)")
            #expect(add.lastSaved?.task.title == doubt.saved.map { "Neu: " + $0 }, "\(doubt)")
            #expect(add.lastSaved?.task.projectID == Self.ids[doubt.here], "\(doubt)")
            #expect(server.asked == [doubt.line])
        }
    }

    @Test("Never answered, any other line that names a project of this device goes there, as before")
    func neverAnswered() async throws {
        try await sync("Work", "Garden")
        let friday = CalendarDay(year: 2026, month: 12, day: 25)
        for (line, project, title, due) in [
            // The server takes the first word that it has a project for.
            ("Geschenk #Work #Haus", "Work", "Geschenk #Haus", nil), ("Geschenk #Work", "Work", "Geschenk", nil),
            ("Tools #Garden Shed", "Garden", "Tools Shed", nil),
            ("Tools #Garden & Shed", "Garden", "Tools & Shed", nil),
            ("Tools #Garden Friday", "Garden", "Tools", friday),
        ] as [(String, String, String, CalendarDay?)] {
            for pauses in [false, true] {
                let server = Server(["Haus"])
                server.set(offline: true)
                let add = try quickAdd(server)
                add.title = line
                if pauses { await add.parseNow() }
                #expect(await add.save(), "\(line)")
                #expect(add.lastSaved?.task.title == title, "\(line)")
                #expect(add.lastSaved?.task.projectID == Self.ids[project], "\(line)")
                #expect(add.lastSaved?.task.due?.date == due, "\(line)")
            }
        }
    }

    @Test("Without server recognition the device decides at once, and nobody is asked", arguments: [false, true])
    func onDevice(isEncrypted: Bool) async throws {
        try await sync("Work", "Garden")
        let server = Server([])
        for (line, project, title) in [
            ("Geschenk #Haus #Work", "Work", "Geschenk #Haus"), ("Geschenk #Work #Haus", "Work", "Geschenk #Haus"),
            ("Tools #Garden&Shed", "Garden", "Tools &Shed"), ("Geschenk #Haus.", nil, "Geschenk #Haus."),
            ("Geschenk #Garden #Work", nil, "Geschenk #Garden #Work"),
        ] as [(String, String?, String)] {
            for pauses in [false, true] {
                let add = try quickAdd(isEncrypted ? nil : server, mode: .onDevice)
                add.title = line
                if pauses { await add.parseNow() }
                #expect(await add.save(), "\(line)")
                #expect(add.lastSaved?.task.title == title, "\(line)")
                #expect(add.lastSaved?.task.projectID == project.flatMap { Self.ids[$0] }, "\(line)")
            }
        }
        #expect(server.asked.isEmpty)
    }
}
