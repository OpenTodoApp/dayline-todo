import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")

/// Quick Add's destination when it is denied or gone, and what a retry or a relaunch writes
/// (issue #59): no text is lost, nothing goes to the Inbox unasked, and a task is stored
/// once. Invented data only.
@Suite("Quick Add: destination, retry and relaunch")
@MainActor
struct QuickAddDestinationRetryTests {
    /// A line with a project and a label, in both of the app's main languages.
    struct Line: Sendable, CustomTestStringConvertible {
        let project: String
        let label: String
        let text: String
        /// What stays of the title once project and label were read.
        let title: String

        var testDescription: String { text }
        static let all = [
            Line(project: "Plans", label: "client", text: "Call Sam #Plans @client", title: "Call Sam"),
            Line(project: "Pläne", label: "Kundin", text: "Jörg anrufen #Pläne @Kundin", title: "Jörg anrufen"),
        ]
    }

    let store = InMemoryQuickAddDraftStore()

    /// An account with one project "plans" and one label "client", whatever they are called.
    private func account(_ line: Line = Line.all[0], workspaces: [Workspace] = []) -> FixtureRepository {
        FixtureRepository(
            projects: [Project(id: "plans", name: line.project, position: 1)],
            labels: [TaskLabel(id: "client", name: line.label, position: 1)],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }, workspaces: workspaces)
    }

    private func makeModel(
        _ repository: any Repository, store: (any QuickAddDraftStore)? = nil, projects: ProjectsModel? = nil
    ) -> QuickAddModel {
        QuickAddModel(
            repository: repository,
            projects: projects ?? ProjectsModel(repository: repository, status: StatusModel(repository: repository)),
            store: store ?? self.store,
            parsing: LocalQuickAddParser(
                repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }),
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
    }

    /// The draft a killed app leaves when `line` was stored and its draft not yet removed.
    private func leftover(_ line: String, in repository: FixtureRepository) async -> QuickAddDraft? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("draft.json")
        let gate = WriteGate()
        let held = FailingWritesRepository(
            base: repository, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        // The app's stack: what is typed reaches the file half a second later.
        let model = makeModel(
            held, store: CoalescingQuickAddDraftStore(FileQuickAddDraftStore(url: url), delay: .seconds(60)))
        model.present(in: .inbox)
        model.title = line
        let saving = Task { await model.save() }
        await gate.reached()
        let file = FileQuickAddDraftStore(url: url).load()
        await gate.open()
        #expect(await saving.value)
        return file
    }

    // MARK: - Stored once

    @Test("Services waits for a new draft check that replaces the one already in progress", .timeLimit(.minutes(1)))
    func replacedCheck() async throws {
        let repository = account()
        let saved = try #require(await leftover("Already stored", in: repository))
        let empty = QuickAddDraft.new(
            for: .inbox, today: CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar))
        let drafts = InMemoryQuickAddDraftStore(draft: empty)
        let first = WriteGate()
        let second = WriteGate()
        let held = FailingWritesRepository(
            base: repository,
            afterRead: { id in
                if id == empty.taskID { await first.pass() }
                if id == saved.taskID { await second.pass() }
            }, fails: { _ in false })
        let model = makeModel(held, store: drafts)
        await first.reached()
        let incoming = Task.immediate {
            await model.waitUntilReady()
            return model.title
        }
        drafts.save(saved)
        model.retryDraft()
        await second.reached()
        await first.open()
        // The replaced read can finish before the current one. Give a premature return
        // a chance to capture the old task's title.
        try await Task.sleep(for: .milliseconds(50))
        await second.open()
        #expect(await incoming.value == "")
        #expect(drafts.draft == nil)
    }

    @Test("The app ends after the task was stored: its draft does not come back", arguments: Line.all)
    func leftoverIsDropped(line: Line) async throws {
        let repository = account(line)
        let draft = try #require(await leftover(line.text, in: repository))
        #expect(draft.title == line.text && draft.savedTitle == line.title, "The file has what was saved")

        let store = InMemoryQuickAddDraftStore(draft: draft)
        let model = makeModel(repository, store: store)
        #expect(model.presentRestoredDraft())
        #expect(await eventually { model.title.isEmpty })
        #expect(!model.isPresented, "Only the draft had opened it")
        #expect(!model.isEdited && store.draft == nil)
        #expect(await repository.allTasks().map(\.title) == [line.title])
    }

    @Test("A form the user opened stays open, empty and in its own context")
    func openedOverLeftover() async throws {
        let repository = account()
        let draft = try #require(await leftover("Buy milk p1", in: repository))
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: draft))
        model.present(in: .project("plans"))
        #expect(await eventually { model.title.isEmpty })
        #expect(model.isPresented && model.projectID == "plans" && model.priority == TaskItem.defaultPriority)
        model.title = "Water the herbs"
        #expect(await model.save())
        #expect(await repository.allTasks().map(\.title).sorted() == ["Buy milk", "Water the herbs"])
    }

    @Test("Add pressed at once on a stored draft writes nothing twice")
    func savedAtOnce() async throws {
        let repository = account()
        let draft = try #require(await leftover("Buy milk", in: repository))
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: draft))
        #expect(await model.save())
        #expect(model.title.isEmpty && model.failure == nil)
        #expect(await repository.allTasks().map(\.title) == ["Buy milk"])
    }

    @Test("Text added to a stored draft is a task of its own", arguments: [true, false])
    func leftoverEdited(deletedSince: Bool) async throws {
        let repository = account()
        let draft = try #require(await leftover("Buy milk", in: repository))
        if deletedSince {
            let task = try #require(await repository.task(draft.taskID))
            try await repository.perform(.delete(id: .generate(), task: task))
        }
        let model = makeModel(repository, store: InMemoryQuickAddDraftStore(draft: draft))
        model.title = "Buy milk and bread"
        #expect(await model.save())
        let titles = await repository.allTasks().map(\.title).sorted()
        #expect(titles == (deletedSince ? ["Buy milk and bread"] : ["Buy milk", "Buy milk and bread"]))
        #expect(model.lastSaved?.task.title == "Buy milk and bread" && model.lastSaved?.id != draft.commandID)
    }

    @Test(
        "A longer or shorter title left during a save stays as the next draft",
        arguments: ["Buy milk Call the plumber", "Buy"])
    func typedOn(title: String) async throws {
        let repository = account()
        var draft = try #require(await leftover("Buy milk", in: repository))
        draft.title = title
        let store = InMemoryQuickAddDraftStore(draft: draft)
        let model = makeModel(repository, store: store)
        #expect(await eventually { model.draft.commandID != draft.commandID })
        #expect(model.title == title)
        #expect(store.draft?.commandID == model.draft.commandID, "Stored under its new ID")
    }

    @Test("A changed project with an unchanged title survives the relaunch")
    func changedProject() async throws {
        let repository = account()
        var draft = try #require(await leftover("Buy milk", in: repository))
        draft.projectID = "plans"
        let store = InMemoryQuickAddDraftStore(draft: draft)
        let model = makeModel(repository, store: store)
        await model.waitUntilReady()
        #expect(model.title == draft.title)
        #expect(store.draft?.projectID == draft.projectID)
        #expect(model.draft.commandID != draft.commandID)
        #expect(await repository.allTasks().map(\.projectID) == [nil])
    }

    @Test("A save that failed although the task was stored is not repeated")
    func retryAfterLostAnswer() async throws {
        let repository = account()
        let model = makeModel(repository)
        model.present(in: .inbox)
        model.title = "Buy milk"
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await !model.save())
        #expect(model.failure == .error(.timeout()) && model.title == "Buy milk")
        let task = model.draft.task(createdAt: Fixtures.referenceDate)
        try await repository.perform(.create(id: model.draft.commandID, task: task))

        #expect(await model.save())
        #expect(model.failure == nil && model.title.isEmpty && !model.isPresented)
        #expect(await repository.allTasks().map(\.title) == ["Buy milk"])
    }

    @Test("A stored Inbox draft taken to another workspace is a task there, too")
    func leftoverInAnotherWorkspace() async throws {
        let repository = account(workspaces: [personal, work])
        let scoped = WorkspaceScopedRepository(
            base: repository, selection: WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore()))
        let model = makeModel(scoped)
        #expect(await eventually { model.draftWorkspace == personal })
        model.present(in: .inbox)
        model.title = "Buy milk"
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await !model.save())
        let task = model.draft.task(createdAt: Fixtures.referenceDate)
        try await repository.perform(.create(id: model.draft.commandID, task: task))

        scoped.selection.choose("ws-work")
        #expect(await !model.save())
        #expect(model.failure == .otherWorkspace && model.title == "Buy milk")
        model.projectID = nil
        #expect(model.draftWorkspace == work)
        #expect(await model.save())
        let places = await repository.allTasks().map { $0.workspaceID?.rawValue ?? "default" }
        #expect(places.sorted() == ["default", "ws-work"])
    }

    // MARK: - Two servers with the same IDs

    @Test("Two servers with the same workspace, project and label IDs never share a draft")
    func collidingIDs() async {
        let accounts = [account(workspaces: [personal, work]), account(workspaces: [personal, work])]
        let files = [InMemoryQuickAddDraftStore(), InMemoryQuickAddDraftStore()]
        let slot = QuickAddDraftSlot(delay: .seconds(60))
        func open(_ index: Int) -> QuickAddModel {
            slot.use(files[index])
            let scoped = WorkspaceScopedRepository(
                base: accounts[index],
                selection: WorkspaceSelection(account: "same", store: InMemoryWorkspaceChoiceStore()))
            return makeModel(scoped, store: slot.store)
        }
        let first = open(0)
        #expect(await eventually { first.draftWorkspace == personal })
        first.present(in: .project("plans"))
        first.title = "Call Sam @client"
        await first.parseNow()
        #expect(first.draft.labelIDs == ["client"])

        let second = open(1)
        #expect(files[0].draft?.title == "Call Sam @client", "Written before the server changed")
        first.invalidate()
        #expect(await !first.save())
        #expect(second.title.isEmpty && second.draft.labelIDs.isEmpty && second.projectID == nil)
        second.present(in: .project("plans"))
        second.title = "Water the herbs"
        #expect(await second.save())
        #expect(await accounts[0].allTasks().isEmpty)
        #expect(await accounts[1].allTasks().map(\.title) == ["Water the herbs"])

        let back = open(0)
        #expect(back.title == "Call Sam @client" && back.projectID == "plans")
        #expect(await back.save())
        #expect(await accounts[0].allTasks().map(\.title) == ["Call Sam"])
        #expect(await accounts[0].allTasks().map(\.labelIDs) == [["client"]])
        #expect(await accounts[1].allTasks().count == 1)
    }

    // MARK: - Destinations that are gone

    /// How "plans" stops taking tasks.
    enum Loss: CaseIterable, Sendable { case archived, deleted, viewOnly }

    @Test(
        "A typed project that takes no tasks any more is refused, never swapped for the Inbox", arguments: Line.all,
        Loss.allCases)
    func typedProjectGone(line: Line, loss: Loss) async throws {
        let repository = account(line)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let first = makeModel(repository, projects: lists.projects)
        first.present(in: .inbox)
        first.title = line.text
        await first.parseNow()
        #expect(first.projectID == "plans" && first.isRecognised(.project))

        switch loss {
        case .archived: await repository.setArchived(true, of: "plans")
        case .deleted: try await repository.perform(StructureCommand(.deleteProject("plans")))
        case .viewOnly:
            await repository.setTeam(
                Team(me: "me", memberships: [ProjectMembership(projectID: "plans", role: .viewer)]))
        }
        // The next launch reads the line again, and finds no such project.
        let restored = InMemoryQuickAddDraftStore(draft: store.draft)
        let model = makeModel(repository, store: restored, projects: lists.projects)
        model.team = lists.team
        #expect(await !model.save())
        #expect(model.failure == .projectUnavailable)
        #expect(model.title == line.text && model.projectID == "plans" && restored.draft?.title == line.text)
        #expect(await repository.allTasks().isEmpty)
        if loss == .deleted {
            #expect(await eventually { lists.projects.hasLoaded && lists.projects.name(for: "plans") == nil })
            #expect(!model.isRecognised(.project), "The form says the project is unavailable, not Inbox")
        }
        // Trying again changes nothing; the user's choice does.
        #expect(await !model.save())
        model.projectID = nil
        #expect(model.failure == nil)
        #expect(await model.save())
        #expect(await repository.allTasks().map(\.projectID) == [nil])
        #expect(await repository.allTasks().allSatisfy { $0.title.hasPrefix(line.title) && $0.title.contains("#") })
    }

    @Test("A label deleted after the line was read is not saved; its words stay", arguments: Line.all)
    func labelGone(line: Line) async throws {
        let repository = account(line)
        let model = makeModel(repository)
        model.present(in: .inbox)
        #expect(await eventually { !model.knownLabels.isEmpty })
        model.title = line.text
        await model.parseNow()
        #expect(model.draft.labelIDs == ["client"])

        try await repository.perform(StructureCommand(.deleteLabel("client")))
        #expect(await model.save())
        let task = try #require(await repository.allTasks().first)
        #expect(task.labelIDs.isEmpty && task.projectID == "plans")
        #expect(task.title == "\(line.title) @\(line.label)")
    }

    // MARK: - Section

    @Test("The next line typed while a section's task is saved stays in that section")
    func sectionOfNextLine() async throws {
        let base = makeRepositoryWithSections()
        let gate = WriteGate()
        let repository = FailingWritesRepository(
            base: base, beforeWrite: { _ in await gate.pass() }, fails: { _ in false })
        let section = ProjectSection(
            id: Fixtures.SampleSection.planning.id(.english), name: "Planning", projectID: P.work.en, position: 2)
        let model = makeModel(repository)
        model.presentInline(in: P.work.en, section: section)
        model.title = "Book the room"
        let saving = Task { await model.save() }
        await gate.reached()
        model.title = "Book the room Order lunch"
        await gate.open()
        #expect(await saving.value)
        #expect(model.title == "Order lunch" && model.draft.section == section)
        #expect(await model.save())
        let saved = await base.allTasks().filter { ["Book the room", "Order lunch"].contains($0.title) }
        #expect(saved.map(\.sectionID) == [section.id, section.id])
    }

    @Test("× on the project takes the section with it, also when the project is typed again")
    func clearedSection() {
        let model = makeModel(makeRepositoryWithSections())
        let section = ProjectSection(id: "planning", name: "Planning", projectID: P.work.en, position: 2)
        model.presentInline(in: P.work.en, section: section)
        model.title = "Book the room"
        model.clear(.project)
        #expect(model.projectID == nil && model.draft.initialSection == nil)
        model.projectID = P.work.en
        #expect(model.draft.section == nil)
    }
}
