import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81, through the store and the sync, with recorded answers of a 1.25.1 server
/// (Fixtures/quick-add-parse-v1.25.1.json): the line also names a project that this device has, but the server takes
/// one that is not here yet. `QuickAddRecordedAnswerTests` has more lines, and ``LiveServerOnlyProjectTests`` the ones
/// that name nothing else. Synthetic data only.
@Suite("A project that a 1.25.1 server takes instead of one this device has", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveServerAnswerProjectTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Keys = LiveRestoreTypedProjectTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let forms = LiveRestoreShownQuickAddTests()

    /// What is typed, and the two projects: the device has the first, and the server both.
    struct Line: Sendable, CustomTestStringConvertible {
        var title: String
        var words: String
        /// The words that name ``new``.
        var name: String
        var here: String
        var new: String
        /// The title of the task in ``new``.
        var saved: String
        /// What a server without ``new`` has, and the title of the task in ``here`` then.
        var others: Set<String>
        var savedHere: String
        var line: String { title + " " + words }
        var testDescription: String { line }

        static let all = [
            Line(
                title: "Geschenk", words: "#Haus #Work", name: "#Haus", here: "Work", new: "Haus",
                saved: "Geschenk #Work", others: ["Work"], savedHere: "Geschenk #Haus"),
            Line(
                title: "Tools", words: "#Garden&Shed", name: "#Garden&Shed", here: "Garden", new: "Garden & Shed",
                saved: "Tools", others: ["Garden", "Garden Shed"], savedHere: "Tools &Shed"),
        ]
    }

    // MARK: - The recorded answers

    private struct Recording {
        var projects: [String: ProjectID]
        var answer: String

        init(_ line: String, serverHas names: Set<String>) throws {
            let url = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("OpenTodoAPITests/Fixtures/quick-add-parse-v1.25.1.json")
            let all = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [[String: Any]])
            let found = try #require(
                all.first { entry in
                    entry["line"] as? String == line
                        && (entry["serverProjects"] as? [String: String]).map { Set($0.keys) } == names
                })
            projects = try #require(found["serverProjects"] as? [String: String]).mapValues { ProjectID($0) }
            answer = String(decoding: try JSONSerialization.data(withJSONObject: found["answer"] as Any), as: UTF8.self)
        }
    }

    /// A project of the recording's server, with the ID that its answers name.
    private static func write(_ name: String, _ recording: Recording, to h: Harness) throws -> ProjectID {
        let id = try #require(recording.projects[name])
        h.server.write("project", id.rawValue, "name", .string(name), ts: 3)
        h.server.write("project", id.rawValue, "position", .number(9), ts: 3)
        return id
    }

    private static func questions(_ h: Harness) -> Int { h.server.state.withLock { $0.quickAddParses.count } }

    /// Quick Add with server recognition. A line is read by `parseNow()` or a save.
    private func quickAdd(_ h: Harness, _ window: Window) async throws -> QuickAddModel {
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let add = forms.quickAdd(
            window,
            parsing: LocalFirstQuickAddParser(
                local: LocalQuickAddParser(repository: window.lists.repository, calendar: calendar, now: { now }),
                server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                mode: { .automatic }))
        try await forms.hears(add, h)
        return add
    }

    /// However often Add is pressed: nothing is written, nothing waits to be sent, the server gets nothing, and the
    /// form keeps the text and says that the project is unavailable.
    private func expectWaiting(
        _ h: Harness, _ add: QuickAddModel, not projects: [ProjectID], _ note: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let (line, before) = (add.title, try await Written(h))
        for _ in 1...2 {
            #expect(await add.save() == false, note, sourceLocation: sourceLocation)
            #expect(add.failure == .projectUnavailable && add.title == line, note, sourceLocation: sourceLocation)
            #expect(add.isPresented && add.lastSaved == nil, note, sourceLocation: sourceLocation)
            #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
        }
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        for project in projects {
            #expect(try await h.store.projectSnapshot(project).isEmpty, note, sourceLocation: sourceLocation)
        }
        #expect(try await h.outbox().isEmpty, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
    }

    // MARK: -

    @Test(
        "The text waits for the sync and the name typed again, and goes neither to the other project nor the Inbox",
        arguments: Line.all, [false, true])
    func waits(_ line: Line, isAnsweredFirst: Bool) async throws {
        let recording = try Recording(line.line, serverHas: [line.here, line.new])
        let h = try await Lists.makeAccount(.sqlite)
        let here = try Self.write(line.here, recording, to: h)
        try await Account.settle(h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try #require(window.lists.projects.project(here) != nil)
        let new = try Self.write(line.new, recording, to: h)
        h.server.update { $0.quickAddAnswer = recording.answer }
        let add = try await quickAdd(h, window)
        Keys.type(line.line, in: add)
        if isAnsweredFirst { await add.parseNow() }

        try await expectWaiting(h, add, not: [here, new], "Before the sync")
        #expect(Self.questions(h) == 1)
        h.server.update { $0.network = .offline }
        Keys.type("e", in: add, at: line.title.count)
        try await expectWaiting(h, add, not: [here, new], "Another title, saved at once")
        add.title = line.line
        try await expectWaiting(h, add, not: [here, new], "And back")
        #expect(Self.questions(h) == 1, "The server has said it")

        h.server.update { $0.network = .up }
        try await Account.settle(h)
        try await window.showsStored()
        try #require(window.lists.projects.project(new) != nil)
        try await expectWaiting(h, add, not: [here, new], "The sync alone")
        await add.parseNow()
        try await expectWaiting(h, add, not: [here, new], "Read again")

        add.title = line.line.replacingOccurrences(of: line.name, with: "")
        add.title = line.line
        try await forms.expectSaved(h, add, into: new, titled: line.saved)
        #expect(Lists.titlesOnServer(h, in: new.rawValue) == [line.saved])
        #expect(Lists.titlesOnServer(h, in: here.rawValue).isEmpty)
    }

    /// Until December 2026 the project that this device has took the task, and the next sync sent it there.
    @Test(
        "Offline and never answered, nothing is written or waits to be sent until the server says which project it is",
        arguments: Line.all, [false, true])
    func neverAnswered(_ line: Line, isOnServer: Bool) async throws {
        let recording = try Recording(line.line, serverHas: isOnServer ? [line.here, line.new] : line.others)
        let h = try await Lists.makeAccount(.sqlite)
        // The account has a Garden of its own. Of two, this device takes none.
        h.server.write("project", "garden", "name", .string("Balcony"), ts: 3)
        let here = try Self.write(line.here, recording, to: h)
        try await Account.settle(h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try #require(window.lists.projects.project(here) != nil)
        let new = isOnServer ? try Self.write(line.new, recording, to: h) : nil
        h.server.update { $0.quickAddAnswer = recording.answer }
        h.server.update { $0.network = .offline }
        let add = try await quickAdd(h, window)
        let projects = [here, new].compactMap(\.self)
        for pauses in [false, true] {
            Keys.type(line.line, in: add)
            if pauses {
                await add.parseNow()
                #expect(add.projectID == here, "What the device reads")
            }
            try await expectWaiting(h, add, not: projects, "Offline, paused: \(pauses)")
            try #require(add.title == line.line)
            Keys.type("e", in: add, at: line.title.count)
            try await expectWaiting(h, add, not: projects, "Another title, paused: \(pauses)")
            add.title = ""
        }
        #expect(Self.questions(h) == 0)

        Keys.type(line.line, in: add)
        try await expectWaiting(h, add, not: projects, "Typed again")
        h.server.update { $0.network = .up }
        if let new {
            try await expectWaiting(h, add, not: projects, "The server has the other project")
            #expect(Self.questions(h) == 1)
            #expect(Lists.titlesOnServer(h, in: new.rawValue).isEmpty)
            #expect(Lists.titlesOnServer(h, in: here.rawValue).isEmpty)
        } else {
            try await forms.expectSaved(h, add, into: here, titled: line.savedHere)
            #expect(Lists.titlesOnServer(h, in: here.rawValue) == [line.savedHere])
        }
    }

    /// This device has both projects and reads only "#Garden". The server reads the whole word.
    @Test(
        "\"#Garden&Shed\" is the project of that name if this device has it, but not one from before a restore",
        arguments: [false, true])
    func markInName(isRestored: Bool) async throws {
        let line = "Tools #Garden&Shed"
        let recording = try Recording(line, serverHas: ["Garden", "Garden & Shed"])
        let h = try await Lists.makeAccount(.sqlite)
        func write() throws -> [ProjectID] {
            try ["Garden", "Garden & Shed"].map { try Self.write($0, recording, to: h) }
        }
        let both = try write()
        try await Account.settle(h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try #require(both.allSatisfy { window.lists.projects.project($0) != nil })
        h.server.update { $0.quickAddAnswer = recording.answer }
        let add = try await quickAdd(h, window)
        Keys.type(line, in: add)
        if isRestored {
            h.server.restoreEmptyBackup(generation: "generation-2")
            _ = try write()
            try await Account.settle(h)
            try await window.showsStored()
            try await forms.hears(add, h)
            for pauses in [false, true] {
                if pauses { await add.parseNow() }
                try await expectWaiting(h, add, not: both, "Typed before the restore, paused: \(pauses)")
            }
            add.title = "Tools "
            add.title = line
        }

        try await forms.expectSaved(h, add, into: both[1], titled: "Tools")
        #expect(Lists.titlesOnServer(h, in: both[0].rawValue).isEmpty)
    }

    @Test("The first word counts: with the other project in front, the task goes there", arguments: [false, true])
    func firstIsHere(isAnsweredFirst: Bool) async throws {
        let recording = try Recording("Geschenk #Work #Haus", serverHas: ["Work", "Haus"])
        let h = try await Lists.makeAccount(.sqlite)
        let here = try Self.write("Work", recording, to: h)
        try await Account.settle(h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let new = try Self.write("Haus", recording, to: h)
        h.server.update { $0.quickAddAnswer = recording.answer }
        let add = try await quickAdd(h, window)
        Keys.type("Geschenk #Work #Haus", in: add)
        if isAnsweredFirst { await add.parseNow() }

        try await forms.expectSaved(h, add, into: here, titled: "Geschenk #Haus")
        #expect(Self.questions(h) == 1)
        #expect(Lists.titlesOnServer(h, in: here.rawValue) == ["Geschenk #Haus"])
        #expect(Lists.titlesOnServer(h, in: new.rawValue).isEmpty)
    }
}
