import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

/// Issue #81: a `#project` that wasn't on this device when it was typed takes nothing until it is here and the user
/// named it again. This has what a stored draft remembers for it, and several workspaces.
/// ``LiveServerOnlyProjectTests`` has the rule itself, with the real repository and sync. Invented data only.
@Suite("Quick Add: a #project that came after it was typed", .timeLimit(.minutes(5)))
@MainActor
struct QuickAddConfirmedProjectTests {
    // MARK: - What a stored draft remembers

    private static func listed(_ ids: [String], named name: String? = nil) -> ListedProjects {
        ListedProjects(projects: ids.map { Project(id: ProjectID($0), name: name ?? $0) }, mark: RestoreMark())
    }

    @Test("The hash of a list says which projects there were, in any order and under any name")
    func fingerprint() {
        // Drafts outlive an update of the app, so the value may never change.
        let stored: UInt64 = 0x4398_f359_6fd0_e056
        #expect(Self.listed(["reno", "garden"]).fingerprint == stored)
        #expect(Self.listed(["garden", "reno"], named: "Home").fingerprint == stored)
        #expect(Self.listed(["reno"]).fingerprint != stored)
        #expect(Self.listed(["ab", "c"]).fingerprint != Self.listed(["a", "bc"]).fingerprint)
        #expect(Self.listed([]).fingerprint != Self.listed([""]).fingerprint)
    }

    @Test("A line is stored with the projects there were when its #words were typed")
    func storedList() {
        let (before, after) = (Self.listed(["reno"]), Self.listed(["reno", "attic"]))
        var typing = QuickAddTyping()
        typing.change(to: "Call", at: RestoreMark(), among: before)
        #expect(typing.oldestFingerprint == nil, "Nothing in it can name a project")
        typing.change(to: "Call #Attic", at: RestoreMark(), among: before)
        typing.change(to: "Call #Attic today", at: RestoreMark(), among: after)
        #expect(typing.oldestFingerprint == before.fingerprint)
        typing.change(to: "Call ", at: RestoreMark(), among: after)
        typing.change(to: "Call #Attic", at: RestoreMark(), among: after)
        #expect(typing.oldestFingerprint == after.fingerprint)

        // Opened again among more projects: the line is as old as it was.
        typing = QuickAddTyping(stored: "Call #Attic", among: after, fingerprint: before.fingerprint)
        #expect(typing.oldestFingerprint == before.fingerprint)
        typing.change(to: "Call #Attic to", at: RestoreMark(), among: after)
        #expect(typing.oldestFingerprint == before.fingerprint)
        // It doesn't say, or the window had no list yet.
        #expect(QuickAddTyping(stored: "Call #Attic", among: after).oldestFingerprint == nil)
        typing = QuickAddTyping()
        typing.change(to: "Call #Attic", at: RestoreMark())
        #expect(typing.oldestFingerprint == nil)
    }

    @Test("The stored draft has one number for it, and an earlier draft is read without")
    func coding() throws {
        var draft = QuickAddDraft(context: .inbox, title: "Call #Attic")
        draft.typedAmong = .max
        let data = try JSONEncoder().encode(draft)
        var stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((stored["typedAmong"] as? NSNumber)?.uint64Value == .max)
        #expect(try JSONDecoder().decode(QuickAddDraft.self, from: data) == draft)

        stored["typedAmong"] = nil
        let earlier = try JSONDecoder().decode(
            QuickAddDraft.self, from: try JSONSerialization.data(withJSONObject: stored))
        #expect(earlier.typedAmong == nil && earlier.title == draft.title)
    }

    /// Written as fields, so this also says what a version does that doesn't know them.
    @Test("The stored draft says where the open and the picked names are, and an earlier draft is read without")
    func codingNames() throws {
        let draft = QuickAddDraft(context: .inbox, title: "Call #Plans #Hobby")
        var fields = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        #expect(fields["typedNames"] == nil)
        #expect(try Self.stored(draft, without: "typedNames") == draft)

        let places = ["open": [[5, 11], [12, 18]], "picked": [[12, 18]]]
        fields["typedNames"] = places
        let read = try JSONDecoder().decode(
            QuickAddDraft.self, from: try JSONSerialization.data(withJSONObject: fields))
        let again = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(read)) as? [String: Any])
        #expect(again["typedNames"] as? [String: [[Int]]] == places)
        #expect(again.count == fields.count, "Nothing else in the file")
        #expect(read.title == draft.title && read.taskID == draft.taskID && read.commandID == draft.commandID)
        #expect(try Self.stored(read, without: "typedNames") == draft)
    }

    /// `draft` without the fields named `keys`, as a version stored it that didn't have them.
    private static func stored(_ draft: QuickAddDraft, without keys: String...) throws -> QuickAddDraft {
        var fields = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(draft)) as? [String: Any])
        for key in keys { fields[key] = nil }
        return try JSONDecoder().decode(QuickAddDraft.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// ``LiveEarlierDraftTests`` has the files of 1.0.0.
    @Test("Only a project from the words of a draft that says nothing of the projects there were is held back")
    func unproven() throws {
        func words(_ text: String, _ start: Int, _ project: ProjectID) -> QuickAddToken {
            QuickAddToken(value: .project(project), range: start..<start + text.count, text: text)
        }
        let line = "Call #Reno #Attic p1"
        let priority = QuickAddToken(value: .priority(1), range: 18..<20, text: "p1")
        let read = QuickAddDraft(
            context: .inbox, title: line, projectID: "attic", priority: 1,
            tokens: [words("#Reno", 5, "reno"), words("#Attic", 11, "attic"), priority],
            optionsFromWords: [.project, .priority])

        var earlier = try Self.stored(read, without: "isProjectProven")
        #expect(earlier.projectID == "attic" && !earlier.isProjectProven)
        #expect(earlier.holdUnprovenProject() == "attic")
        let untold = QuickAddModel.untoldProject
        #expect(earlier.projectID == untold)
        #expect(earlier.tokens == [words("#Reno", 5, untold), words("#Attic", 11, untold), priority])
        #expect(earlier.title == line && earlier.priority == 1)
        #expect((earlier.taskID, earlier.commandID) == (read.taskID, read.commandID))
        // Stored like that, it is one of this version.
        var again = try Self.stored(earlier)
        #expect(again == earlier && again.holdUnprovenProject() == nil && again == earlier)

        // Read by this version, or by the first ones that went by the hash.
        var hashed = read
        hashed.typedAmong = 7
        for draft in [try Self.stored(read), try Self.stored(hashed, without: "isProjectProven")] {
            var opened = draft
            #expect(opened.isProjectProven && opened.holdUnprovenProject() == nil && opened == draft)
        }
        // Chosen by hand; the one the form was opened in; none.
        var (chosen, context, none) = (read, read, read)
        chosen.keepWordsAsText(for: .project)
        context.initialProjectID = "attic"
        none.keepWordsAsText(for: .project)
        none.projectID = nil
        for draft in [chosen, context, none] {
            var opened = try Self.stored(draft, without: "isProjectProven")
            #expect(opened.holdUnprovenProject() == nil && opened.projectID == draft.projectID)
            #expect(opened.tokens == draft.tokens)
        }
    }

    // MARK: - Several workspaces

    /// The way to the server. While it is silent, a question ends only when it is given up, and the time that a save
    /// waits is over at once. Otherwise that time never ends. So nothing depends on how busy the Mac is.
    private final class Connection: Sendable {
        private let silent = Mutex(false)

        var isSilent: Bool { silent.withLock { $0 } }
        func set(silent isSilent: Bool) { silent.withLock { $0 = isSilent } }
        func answer() async throws { if isSilent { try await Task.sleep(for: .seconds(3_600)) } }
        func limit() async throws { if !isSilent { try await Task.sleep(for: .seconds(3_600)) } }
    }

    /// The device's reading, and then the server's: it knows `names` as well, of every workspace.
    private struct Server: QuickAddStagedParsing {
        var device: LocalQuickAddParser
        var connection: Connection
        var names: [String: ProjectID] = [:]
        var asksServer: Bool { true }

        func preview(_ line: String) async -> QuickAddParseResult? { await device.preview(line) }
        func parse(_ line: String) async throws -> QuickAddParseResult? { try await device.parse(line) }

        func refined(_ line: String, preview: QuickAddParseResult?) async throws -> QuickAddParseResult? {
            try await connection.answer()
            guard let (words, id) = names.first(where: { line.contains($0.key) }), let found = line.range(of: words)
            else { return preview }
            let start = line.distance(from: line.startIndex, to: found.lowerBound)
            let token = QuickAddToken(value: .project(id), range: start..<start + words.count, in: line)
            return QuickAddParseResult(tokens: token.map { [$0] } ?? [])
        }
    }

    /// An account with "Reno" and "Hobby" in Personal and "Plans" in Work, shown in one window.
    @MainActor
    private final class Window {
        let base = FixtureRepository(
            projects: [
                Project(id: "reno", name: "Reno", position: 1), Project(id: "hobby", name: "Hobby", position: 2),
                Project(id: "plans", name: "Plans", position: 3, workspaceID: "ws-work"),
            ],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, workspaces: [personal, work])
        let repository: WorkspaceScopedRepository
        let projects: ProjectsModel
        let connection = Connection()
        private let run: Task<Void, Never>

        init(showing workspace: WorkspaceID = "ws-work") {
            repository = WorkspaceScopedRepository(
                base: base,
                selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore(["a": workspace])))
            projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
            run = Task { [projects] in await projects.run() }
        }

        deinit { run.cancel() }

        func quickAdd(
            server names: [String: ProjectID] = [:], draft: QuickAddDraft? = nil,
            recognises: @escaping @MainActor () -> Bool = { true }
        ) async throws -> QuickAddModel {
            let device = LocalQuickAddParser(
                repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
            let add = QuickAddModel(
                repository: repository, projects: projects, store: InMemoryQuickAddDraftStore(draft: draft),
                parsing: Server(device: device, connection: connection, names: names), recognitionEnabled: recognises,
                // Typing never pauses long enough: a line is read by `parseNow()` or a save.
                parseDelay: .seconds(3_600), serverInterval: .zero,
                sleep: { [connection] _ in try await connection.limit() }, calendar: Fixtures.referenceCalendar,
                now: { Fixtures.referenceDate })
            add.present(in: .inbox)
            try #require(await eventually { add.draftWorkspace != nil && projects.hasLoaded })
            return add
        }

        /// Another device made the project, and a sync brings it.
        func add(_ id: ProjectID, _ name: String, in workspace: WorkspaceID?) async throws {
            _ = try await base.perform(
                StructureCommand(
                    .createProject(id, name: name, color: "#22c55e", parentID: nil, workspaceID: workspace)))
        }

        func show(_ workspace: WorkspaceID, listing project: ProjectID) async throws {
            repository.selection.choose(workspace)
            try await lists(project)
        }

        func lists(_ project: ProjectID) async throws {
            try #require(await eventually { projects.project(project) != nil })
        }

        var tasks: [TaskItem] { get async { await base.allTasks() } }
    }

    private func expectWaiting(
        _ window: Window, _ add: QuickAddModel, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let line = add.title
        #expect(await add.save() == false, note, sourceLocation: sourceLocation)
        #expect(add.failure == .projectUnavailable && add.title == line, note, sourceLocation: sourceLocation)
        #expect(add.projectID == QuickAddModel.untoldProject, note, sourceLocation: sourceLocation)
        #expect(await window.tasks.isEmpty, note, sourceLocation: sourceLocation)
    }

    @Test("A project that comes to the draft's workspace has to be typed again, whichever one is shown")
    func comesToWorkspace() async throws {
        for showsAnother in [false, true] {
            let note: Comment = "another workspace was shown when it came: \(showsAnother)"
            let window = Window()
            let add = try await window.quickAdd(server: ["#Attic": "attic"])
            add.title = "Call Sam #Attic"
            await add.parseNow()
            await expectWaiting(window, add, note)

            if showsAnother { try await window.show("ws-personal", listing: "reno") }
            try await window.add("attic", "Attic", in: "ws-work")
            if showsAnother {
                #expect(await add.save() == false, note)
                #expect(add.failure == .otherWorkspace && add.title == "Call Sam #Attic", note)
            }
            try await window.show("ws-work", listing: "attic")
            add.title = "Call Sam #Attic today"
            await add.parseNow()
            await expectWaiting(window, add, note)

            add.title = "Call Sam"
            add.title = "Call Sam #Attic"
            #expect(await add.save(), note)
            let tasks = await window.tasks
            #expect(tasks.map(\.projectID) == ["attic"] && tasks.map(\.title) == ["Call Sam"], note)
        }
    }

    @Test("A project the server names in another workspace takes nothing, before and after it comes")
    func namedElsewhere() async throws {
        let window = Window()
        let add = try await window.quickAdd(server: ["#Hobby": "hobby", "#Attic": "attic"])
        // This device has the first one, in Personal.
        for words in ["#Hobby", "#Attic"] {
            add.title = "Call Sam " + words
            await add.parseNow()
            await expectWaiting(window, add, "\(words)")
        }
        try await window.add("attic", "Attic", in: nil)
        add.title = "Call Sam"
        add.title = "Call Sam #Attic"
        await expectWaiting(window, add, "Typed again, it is still not in Work")

        // Chosen where it is, it takes the task there.
        try await window.show("ws-personal", listing: "attic")
        add.shownProject = try #require(add.projectOptions.first { $0.id == "attic" }).shown
        #expect(add.failure == nil && add.draftWorkspace == personal)
        #expect(await add.save())
        #expect(await window.tasks.map(\.projectID) == ["attic"])
    }

    /// Why the "#Plans" of a stored draft waits, whatever the server says at Add.
    enum Held: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case earlierVersion = "read by an earlier version"
        case serverOnly = "a project that only the server had"
        case gone = "a project that is gone"
        var testDescription: String { rawValue }
    }

    private static func draft(_ held: Held) throws -> QuickAddDraft {
        let project: ProjectID =
            switch held {
            case .earlierVersion: "plans"
            case .serverOnly: QuickAddModel.untoldProject
            case .gone: "gone"
            }
        let words = QuickAddToken(value: .project(project), range: 9..<15, text: "#Plans")
        let draft = QuickAddDraft(
            context: .inbox, title: "Call Sam #Plans", projectID: project, tokens: [words],
            optionsFromWords: [.project])
        return held == .earlierVersion ? try stored(draft, without: "isProjectProven") : try stored(draft)
    }

    @Test(
        "A draft of an earlier version waits in the workspace that is shown, not in the one of its project",
        arguments: [false, true])
    func earlierVersion(isAnsweredLate: Bool) async throws {
        let window = Window(showing: "ws-personal")
        let add = try await window.quickAdd(draft: try Self.draft(.earlierVersion))
        try #require(await eventually { add.draft.workspace != nil })
        #expect(add.draftWorkspace == personal)
        window.connection.set(silent: isAnsweredLate)
        await expectWaiting(window, add)
        window.connection.set(silent: false)
        await add.parseNow()
        await expectWaiting(window, add)

        try await window.show("ws-work", listing: "plans")
        #expect(await add.save() == false)
        #expect(add.failure == .otherWorkspace && add.title == "Call Sam #Plans")
        add.shownProject = try #require(add.projectOptions.first { $0.id == "plans" }).shown
        #expect(add.failure == nil && add.draftWorkspace == work)
        #expect(await add.save())
        #expect(await window.tasks.map(\.projectID) == ["plans"])
    }

    /// What the user does with the text at last.
    enum Choice: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case project = "another project"
        case inbox = "the Inbox"
        case typedAgain = "the word typed again"
        var testDescription: String { rawValue }
    }

    /// The server knows none of the words. Only those that wait for nothing but its answer are text by that. Typed in
    /// front of the others they don't change what the others wait for, and neither does "#Hobby", which is here.
    @Test(
        "An answer that was missing at Add doesn't settle words that waited before", arguments: Held.allCases,
        ["#Plans", "#nowhere #Plans", "#Plans #Hobby", "#nowhere #Plans #Hobby"])
    func answeredLate(_ held: Held, words: String) async throws {
        for choice in Choice.allCases {
            for pauses in [false, true] {
                let note: Comment = "then \(choice), read before Add: \(pauses)"
                let window = Window(showing: "ws-personal")
                let add = try await window.quickAdd(draft: try Self.draft(held))
                try #require(await eventually { add.draft.workspace != nil })

                // The time is over twice, each time for a line that was not read yet.
                window.connection.set(silent: true)
                for title in ["Call Sam \(words) soon", "Call Sam \(words)"] {
                    add.title = title
                    await expectWaiting(window, add, note)
                }
                add.title = add.title.replacingOccurrences(of: " #Hobby", with: "")
                window.connection.set(silent: false)
                if pauses { await add.parseNow() }
                for _ in 1...2 { await expectWaiting(window, add, note) }
                add.title = "Call Sam #Plans"
                if pauses { await add.parseNow() }
                await expectWaiting(window, add, note)

                try await expectSaved(window, add, choosing: choice, note)
            }
        }
    }

    /// The user makes `choice` for "Call Sam #Plans", and it goes there.
    private func expectSaved(
        _ window: Window, _ add: QuickAddModel, choosing choice: Choice, _ note: Comment,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        switch choice {
        case .project: add.shownProject = try #require(add.projectOptions.first { $0.id == "hobby" }).shown
        case .inbox: add.shownProject = nil
        case .typedAgain:
            add.title = "Call Sam"
            add.title = "Call Sam #Plans"
        }
        #expect(await add.save(), note, sourceLocation: sourceLocation)
        let tasks = await window.tasks
        #expect(tasks.map(\.title) == ["Call Sam #Plans"], note, sourceLocation: sourceLocation)
        #expect(
            tasks.map(\.projectID) == [choice == .project ? "hobby" : nil], note, sourceLocation: sourceLocation)
    }

    /// When the line is read, and what comes between "#Hobby" and its deletion.
    enum Way: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case atOnce = "Add at once"
        case pauses = "typing pauses"
        case unanswered = "the server is silent once it is deleted"
        case relaunched = "the app ends in between"
        var testDescription: String { rawValue }
    }

    /// "#Plans" waits. "#Hobby", typed beside it, counts for the server and has the text while it stands there. Until
    /// December 2026 that settled "#Plans", too: with "#Hobby" deleted, the task went to the Inbox.
    @Test(
        "Words that waited wait again once the project named beside them is deleted", arguments: Held.allCases,
        ["#Plans #Hobby", "#Hobby #Plans"])
    func besideDeleted(_ held: Held, words: String) async throws {
        for way in Way.allCases {
            for choice in Choice.allCases {
                let note: Comment = "\(way), then \(choice)"
                let window = Window(showing: "ws-personal")
                var add = try await window.quickAdd(draft: try Self.draft(held))
                try #require(await eventually { add.draft.workspace != nil })
                add.title = "Call Sam " + words
                await add.parseNow()
                #expect(add.projectID == "hobby" && add.savedTitle == "Call Sam #Plans", note)

                if way == .relaunched {
                    let draft = try Self.stored(add.draft)
                    add.invalidate()
                    add = try await window.quickAdd(draft: draft)
                    #expect(add.projectID == "hobby", note)
                }
                add.title = "Call Sam #Plans"
                if way == .pauses { await add.parseNow() }
                window.connection.set(silent: way == .unanswered)
                await expectWaiting(window, add, note)
                window.connection.set(silent: false)
                for title in ["Call Sam #Plans soon", "Call Sam #Plans"] {
                    add.title = title
                    await add.parseNow()
                    await expectWaiting(window, add, note)
                }

                try await expectSaved(window, add, choosing: choice, note)
            }
        }
    }

    /// The user's own choice settles the words, also if it is taken back: as text, they name nothing any more.
    @Test(
        "What the user says of the words beside another project counts", arguments: Held.allCases,
        ["#Plans #Hobby", "#Hobby #Plans"])
    func besideDecided(_ held: Held, words: String) async throws {
        func type(_ window: Window) async throws -> QuickAddModel {
            let add = try await window.quickAdd(draft: try Self.draft(held))
            try #require(await eventually { add.draft.workspace != nil })
            add.title = "Call Sam " + words
            await add.parseNow()
            #expect(add.projectID == "hobby")
            return add
        }
        // The project beside them takes the text.
        var window = Window(showing: "ws-personal")
        #expect(try await type(window).save())
        #expect(await window.tasks.map(\.projectID) == ["hobby"])
        #expect(await window.tasks.map(\.title) == ["Call Sam #Plans"])

        for pauses in [false, true] {
            // Typed again beside it, the word is a new one, which nobody has a project for.
            window = Window(showing: "ws-personal")
            var add = try await type(window)
            add.title = "Call Sam #Hobby"
            add.title = "Call Sam " + words
            if pauses { await add.parseNow() }
            add.title = "Call Sam #Plans"
            if pauses { await add.parseNow() }
            #expect(await add.save(), "typed again, paused: \(pauses)")
            #expect(await window.tasks.map(\.projectID) == [nil])

            // Chosen in the menu, or with the × of the chip.
            for project in ["reno", nil] as [ProjectID?] {
                window = Window(showing: "ws-personal")
                add = try await type(window)
                if let project {
                    add.shownProject = try #require(add.projectOptions.first { $0.id == project }).shown
                } else {
                    add.clear(.project)
                }
                add.title = "Call Sam #Plans"
                if pauses { await add.parseNow() }
                #expect(await add.save(), "\(project?.rawValue ?? "Inbox"), paused: \(pauses)")
                #expect(await window.tasks.map(\.projectID) == [project])
                #expect(await window.tasks.map(\.title) == ["Call Sam #Plans"])
            }
        }
    }

    /// Nothing held them before: the server says that it has no such project.
    @Test("New words beside a project are text once it is deleted", arguments: ["#Plans #Hobby", "#Hobby #Plans"])
    func besideNew(words: String) async throws {
        for isSilentFirst in [false, true] {
            for pauses in [false, true] {
                let note: Comment = "silent first: \(isSilentFirst), paused: \(pauses)"
                let window = Window(showing: "ws-personal")
                let add = try await window.quickAdd()
                window.connection.set(silent: isSilentFirst)
                if isSilentFirst {
                    add.title = "Call Sam #Plans"
                    await expectWaiting(window, add, note)
                }
                add.title = "Call Sam " + words
                window.connection.set(silent: false)
                await add.parseNow()
                #expect(add.projectID == "hobby", note)
                add.title = "Call Sam #Plans"
                if pauses { await add.parseNow() }
                #expect(await add.save(), note)
                #expect(await window.tasks.map(\.title) == ["Call Sam #Plans"], note)
                #expect(await window.tasks.map(\.projectID) == [nil], note)
            }
        }
    }

    @Test("Without recognition the words that waited beside a project are text")
    func besideWithoutRecognition() async throws {
        let window = Window(showing: "ws-personal")
        let isOn = Mutex(true)
        let add = try await window.quickAdd(
            draft: try Self.draft(.earlierVersion), recognises: { isOn.withLock { $0 } })
        try #require(await eventually { add.draft.workspace != nil })
        add.title = "Call Sam #Plans #Hobby"
        await add.parseNow()
        #expect(add.projectID == "hobby")
        isOn.withLock { $0 = false }
        add.recognitionPreferenceChanged()
        add.title = "Call Sam #Plans"
        #expect(await add.save())
        #expect(await window.tasks.map(\.projectID) == [nil])
    }

    @Test("A project of the draft's workspace that is typed while another one is shown takes the text there")
    func typedElsewhere() async throws {
        for isStored in [false, true] {
            let window = Window()
            var add = try await window.quickAdd()
            add.title = "Call Sam"
            try await window.show("ws-personal", listing: "reno")
            add.title = "Call Sam #Plans"
            if isStored {
                let draft = try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(add.draft))
                add.invalidate()
                add = try await window.quickAdd(draft: draft)
            }
            #expect(await add.save() == false)
            #expect(add.failure == .otherWorkspace)

            try await window.show("ws-work", listing: "plans")
            #expect(await add.save(), "stored in between: \(isStored)")
            #expect(await window.tasks.map(\.projectID) == ["plans"])
        }
    }
}
