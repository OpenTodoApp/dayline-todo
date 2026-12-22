import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

/// A draft belongs to the workspace it was begun in (issue #59): it is saved there or not at
/// all, whatever this device shows by then. Both workspaces have a project "Plans" and a
/// label "client", so that a wrong reading shows. Invented data only.
@Suite("Quick Add: a draft and its workspace")
@MainActor
struct QuickAddWorkspaceDraftTests {
    /// Answers a reading only once ``open()`` was called, with the project of Work.
    private actor Gate: QuickAddDeviceReading {
        private(set) var isWaiting = false
        private var isOpen = false
        private var waiting: CheckedContinuation<Void, Never>?

        func preview(_ line: String) async -> QuickAddParseResult? {
            if !isOpen {
                isWaiting = true
                await withCheckedContinuation { waiting = $0 }
            }
            let token = QuickAddToken(value: .project("work-plans"), range: 0..<4, in: line)
            return QuickAddParseResult(tokens: token.map { [$0] } ?? [])
        }

        func parse(_ line: String) async throws -> QuickAddParseResult? { nil }

        func open() {
            isOpen = true
            waiting?.resume()
            waiting = nil
        }
    }

    let base = FixtureRepository(
        projects: [
            Project(id: "home-plans", name: "Plans", position: 1),
            Project(id: "work-plans", name: "Plans", position: 2, workspaceID: "ws-work"),
        ],
        labels: [
            TaskLabel(id: "home-client", name: "client", position: 1),
            TaskLabel(id: "work-client", name: "client", position: 2, workspaceID: "ws-work"),
        ],
        calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, workspaces: [personal, work])
    let store = InMemoryQuickAddDraftStore()

    private func scoped(showing workspace: WorkspaceID? = nil) -> WorkspaceScopedRepository {
        let choices = InMemoryWorkspaceChoiceStore(workspace.map { ["a": $0] } ?? [:])
        return WorkspaceScopedRepository(base: base, selection: WorkspaceSelection(account: "a", store: choices))
    }

    private func makeModel(
        _ repository: any Repository, store: (any QuickAddDraftStore)? = nil, parsing: (any QuickAddParsing)? = nil
    ) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store ?? self.store, parsing: parsing,
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    private func parser(_ repository: any Repository) -> LocalQuickAddParser {
        LocalQuickAddParser(
            repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    private func isKnown(_ model: QuickAddModel) async -> Bool {
        await eventually { model.draftWorkspace != nil }
    }

    // MARK: - Bound, kept and refused

    @Test(
        "An Inbox draft keeps its workspace through a switch and a relaunch, and is saved only there",
        arguments: [("ws-personal", "ws-work", nil), ("ws-work", "ws-personal", "ws-work")]
            as [(WorkspaceID, WorkspaceID, WorkspaceID?)])
    func keptThroughRelaunch(own: WorkspaceID, other: WorkspaceID, stored: WorkspaceID?) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("draft.json")
        let repository = scoped(showing: own)
        let first = makeModel(repository, store: FileQuickAddDraftStore(url: url))
        #expect(await isKnown(first))
        first.present(in: .inbox)
        first.title = "Buy milk"
        #expect(first.draft.workspace?.id == own)
        #expect(first.showsDraftWorkspace && first.workspaceFailure == nil)

        repository.selection.choose(other)
        #expect(first.workspaceFailure == .otherWorkspace, "Known before any save")

        let model = makeModel(repository, store: FileQuickAddDraftStore(url: url))
        #expect(await isKnown(model))
        #expect(model.title == "Buy milk" && model.draftWorkspace?.id == own)
        #expect(await !model.save())
        #expect(model.failure == .otherWorkspace)
        #expect(model.title == "Buy milk" && model.draft.workspace?.id == own)
        #expect(await base.allTasks().isEmpty)

        repository.selection.choose(own)
        #expect(await eventually { model.failure == nil }, "Its workspace is shown again")
        #expect(await model.save())
        let tasks = await base.allTasks()
        #expect(tasks.map(\.title) == ["Buy milk"])
        #expect(tasks.first?.workspaceID == stored)
        #expect(FileQuickAddDraftStore(url: url).load() == nil)
    }

    @Test("Text typed before the workspaces are known belongs to the one shown then")
    func typedBeforeKnown() async {
        let repository = scoped()
        let model = makeModel(repository)
        model.title = "Buy milk"
        #expect(model.draft.workspace == nil)
        repository.selection.choose("ws-work")

        #expect(await eventually { model.draft.workspace == personal })
        #expect(store.draft?.workspace == personal, "Stored without another edit")
        #expect(await !model.save())
        #expect(model.failure == .otherWorkspace)
        #expect(await base.allTasks().isEmpty)
    }

    @Test("Opened from another workspace's project, an unsaved draft keeps its own target")
    func contextOfAnotherWorkspace() async {
        let repository = scoped()
        let model = makeModel(repository)
        #expect(await isKnown(model))
        model.present(in: .inbox)
        model.title = "Buy milk"

        repository.selection.choose("ws-work")
        model.present(in: .project("work-plans"))
        #expect(model.projectID == nil && model.draftWorkspace == personal)

        repository.selection.choose("ws-personal")
        model.present(in: .project("home-plans"))
        #expect(model.projectID == "home-plans", "Within its workspace a context applies as before")
    }

    // MARK: - Words

    @Test("Another workspace's project and label of the same name never replace the draft's")
    func sameNames() async {
        let repository = scoped(showing: "ws-work")
        let model = makeModel(repository, parsing: parser(repository))
        #expect(await isKnown(model))
        model.title = "Call Sam #Plans @client"
        await model.parseNow()
        #expect(model.projectID == "work-plans" && model.draft.labelIDs == ["work-client"])

        repository.selection.choose("ws-personal")
        model.title = "Call Sam back #Plans @client"
        await model.parseNow()
        #expect(model.projectID == "work-plans" && model.draft.labelIDs == ["work-client"])
        #expect(model.projectName == "Plans")
        #expect(await !model.save())
        #expect(model.failure == .otherWorkspace && model.title == "Call Sam back #Plans @client")

        // Saved at once after the switch back: the line is read with Work's names.
        repository.selection.choose("ws-work")
        #expect(await model.save())
        let task = await base.allTasks().first
        #expect(task?.title == "Call Sam back")
        #expect(task?.projectID == "work-plans" && task?.labelIDs == ["work-client"])
    }

    @Test("While another workspace is shown, its names are not suggested for the draft (issue #42)")
    func suggestions() async throws {
        let repository = scoped(showing: "ws-work")
        let model = makeModel(repository, parsing: parser(repository))
        model.present(in: .inbox)
        #expect(await isKnown(model))
        model.title = "Call Sam @cl"
        #expect(await eventually { model.completion(caret: 12)?.items.map(\.text) == ["client"] })

        // The same label name exists there, but the line would not be read with it.
        repository.selection.choose("ws-personal")
        model.refreshLabels()
        #expect(await eventually { model.completion(caret: 12) == nil })
        #expect(await staysTrue { model.completion(caret: 12) == nil })

        repository.selection.choose("ws-work")
        model.refreshLabels()
        #expect(await eventually { model.completion(caret: 12)?.items.map(\.text) == ["client"] })
    }

    @Test("A project chosen where the user is now takes the draft there; its labels are read again")
    func chosenElsewhere() async {
        let repository = scoped(showing: "ws-work")
        let model = makeModel(repository, parsing: parser(repository))
        #expect(await isKnown(model))
        model.title = "Call Sam #Plans @client"
        await model.parseNow()
        repository.selection.choose("ws-personal")
        #expect(await !model.save())

        model.projectID = "home-plans"
        #expect(model.failure == nil && model.draftWorkspace == personal)
        #expect(model.draft.labelIDs.isEmpty)
        #expect(await model.save())
        let task = await base.allTasks().first
        #expect(task?.projectID == "home-plans" && task?.labelIDs == ["home-client"])
        #expect(task?.title == "Call Sam #Plans", "The words given up stay as text")
    }

    // MARK: - Races

    @Test("A switch while the line is read: the reading is dropped and nothing is saved")
    func switchWhileReading() async throws {
        let gate = Gate()
        let repository = scoped()
        let model = makeModel(repository, parsing: gate)
        #expect(await isKnown(model))
        model.title = "Plan the offsite"
        let save = Task { await model.save() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while await !gate.isWaiting, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }

        repository.selection.choose("ws-work")
        await gate.open()
        #expect(await !save.value)
        #expect(model.failure == .otherWorkspace)
        #expect(model.title == "Plan the offsite" && model.projectID == nil && model.tokens.isEmpty)
        #expect(await base.allTasks().isEmpty)
    }

    @Test("A switch at any point of a save: the task is in the draft's workspace, or refused and kept")
    func switchWhileSaving() async {
        let repository = scoped()
        let model = makeModel(repository)
        #expect(await isKnown(model))
        for round in 0..<30 {
            let title = "Round \(round)"
            model.title = title
            let save = Task { await model.save() }
            for _ in 0..<round { await Task.yield() }
            repository.selection.choose("ws-work")
            if await !save.value {
                #expect(model.failure == .otherWorkspace && model.title == title)
                #expect(await !base.allTasks().contains { $0.title == title })
                repository.selection.choose("ws-personal")
                #expect(await model.save())
            }
            repository.selection.choose("ws-personal")
            let saved = await base.allTasks().filter { $0.title == title }
            #expect(saved.count == 1 && saved.first?.workspaceID == nil)
        }
    }

    @Test("The repository creates a task in the workspace it was written for, or nowhere")
    func createInWorkspace() async throws {
        let repository = scoped(showing: "ws-work")
        let task = TaskItem(id: "new", title: "New", createdAt: Fixtures.referenceDate)
        await #expect(throws: WorkspaceScopeError.notShown) {
            try await repository.create(task, id: .generate(), in: personal)
        }
        await #expect(throws: WorkspaceScopeError.gone) {
            try await repository.create(task, id: .generate(), in: Workspace(id: "ws-left", name: "Left"))
        }
        #expect(await base.allTasks().isEmpty)
        try await repository.create(task, id: .generate(), in: work)
        #expect(await base.taskSnapshot("new")?.workspaceID == "ws-work")
    }

    // MARK: - Targets that are gone

    @Test("A workspace the account left: refused by name, until the user chooses the Inbox here")
    func workspaceLeft() async {
        let repository = scoped(showing: "ws-work")
        let model = makeModel(repository)
        #expect(await isKnown(model))
        model.title = "Draft the agenda"

        await base.setWorkspaces([personal])
        #expect(await !model.save())
        #expect(model.failure == .workspaceUnavailable)
        #expect(await eventually { model.workspaceFailure == .workspaceUnavailable })
        #expect(model.title == "Draft the agenda" && model.draftWorkspace?.name == "Work")
        #expect(model.showsDraftWorkspace, "Also with one workspace left")
        #expect(await base.allTasks().isEmpty)

        model.projectID = nil
        #expect(model.failure == nil && model.draftWorkspace == personal)
        #expect(await model.save())
        #expect(await base.allTasks().map(\.workspaceID) == [nil])
    }

    @Test("A typed project that is gone after a relaunch is refused, not swapped for the Inbox")
    func typedProjectGone() async {
        let repository = scoped(showing: "ws-work")
        let first = makeModel(repository, parsing: parser(repository))
        #expect(await isKnown(first))
        first.title = "Call Sam #Plans"
        await first.parseNow()
        #expect(store.draft?.projectID == "work-plans")

        await base.setArchived(true, of: "work-plans")
        let model = makeModel(
            repository, store: InMemoryQuickAddDraftStore(draft: store.draft), parsing: parser(repository))
        #expect(await isKnown(model))
        #expect(await !model.save())
        #expect(model.failure == .projectUnavailable)
        #expect(model.title == "Call Sam #Plans" && model.projectID == "work-plans")
        #expect(await base.allTasks().isEmpty)

        model.projectID = nil
        #expect(await model.save())
        let task = await base.allTasks().first
        #expect(task?.title == "Call Sam #Plans" && task?.workspaceID == "ws-work")
    }

    // MARK: - What stays as it was

    @Test("A draft stored before workspaces were kept opens, gets the workspace shown and is saved")
    func earlierDraft() async throws {
        let earlier = QuickAddDraft(context: .inbox, title: "Buy milk")
        let data = try JSONEncoder().encode(earlier)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["workspace"] == nil, "The format of a draft without one is unchanged")
        let store = InMemoryQuickAddDraftStore(draft: try JSONDecoder().decode(QuickAddDraft.self, from: data))

        let model = makeModel(scoped(showing: "ws-work"), store: store)
        #expect(model.title == "Buy milk")
        #expect(await eventually { model.draft.workspace == work })
        #expect(await model.save())
        #expect(await base.allTasks().map(\.workspaceID) == ["ws-work"])
    }

    @Test("An earlier draft with a project belongs to the project's workspace")
    func earlierDraftWithProject() async {
        let store = InMemoryQuickAddDraftStore(
            draft: QuickAddDraft(context: .inbox, title: "Buy milk", projectID: "home-plans"))
        let model = makeModel(scoped(showing: "ws-work"), store: store)
        #expect(await eventually { model.draft.workspace == personal })
        #expect(await !model.save())
        #expect(model.failure == .otherWorkspace && model.projectID == "home-plans")
    }

    @Test("Without workspaces, or on the account's own repository, drafts have none", arguments: [false, true])
    func noWorkspaces(isScoped: Bool) async {
        await base.setWorkspaces([])
        let model = makeModel(isScoped ? scoped() : base)
        model.present(in: .inbox)
        model.title = "Buy milk"
        #expect(await model.save())
        #expect(model.lastSaved?.task.title == "Buy milk")
        #expect(model.draftWorkspace == nil && !model.showsDraftWorkspace && model.workspaceFailure == nil)
        #expect(await base.allTasks().map(\.workspaceID) == [nil])
    }
}
