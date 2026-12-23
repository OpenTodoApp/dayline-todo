import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

private let sharedProject: ProjectID = "same-project"
private let firstSection: SectionID = "same-section-1"
private let secondSection: SectionID = "same-section-2"
private let sharedTask: TaskID = "same-task"
/// The signed-in user on Alpha, a colleague on Beta.
private let firstUser: UserID = "user-1"
/// A colleague on Alpha, the signed-in user on Beta.
private let secondUser: UserID = "user-2"

/// What one server means by the IDs that both use.
private struct Server: Sendable {
    var project: String
    /// The names of ``firstSection`` and ``secondSection``.
    var first: String
    var second: String
    var me: ProjectMember
    var colleague: ProjectMember?

    static let alpha = Server(
        project: "Workshop", first: "Orders", second: "Repairs",
        me: ProjectMember(id: firstUser, name: "Alex", role: .owner),
        colleague: ProjectMember(id: secondUser, name: "Kim", role: .editor))
    static let beta = Server(
        project: "Garden", first: "Beds", second: "Greenhouse",
        me: ProjectMember(id: secondUser, name: "Sam", role: .editor),
        colleague: ProjectMember(id: firstUser, name: "Noor", role: .owner))

    var membership: ProjectMembership {
        let members = [me] + (colleague.map { [$0] } ?? [])
        return ProjectMembership(
            projectID: sharedProject, role: me.role, ownerID: members.first { $0.role == .owner }?.id, members: members)
    }

    /// In the first section, assigned to ``secondUser`` on either server.
    var task: TaskItem {
        var task = TaskItem(id: sharedTask, title: "\(project) task", createdAt: testNow)
        task.projectID = sharedProject
        task.sectionID = firstSection
        task.assigneeID = secondUser
        return task
    }
}

/// One window on the account that was open when it was made. It stays usable after another
/// server opened, as a window does whose last action is still running.
@MainActor
private struct Window {
    let repository: LiveRepository
    let lists: TaskLists
    let headings: ProjectSectionsModel
    let detail: TaskDetailModel
    let add: QuickAddModel
    let runs: [Task<Void, Never>]

    func close() {
        for run in runs { run.cancel() }
    }

    /// "Project › Section" above the task's title.
    var place: [String?] {
        let breadcrumb = detail.breadcrumb(calendar: .current)
        return [breadcrumb?.projectName, breadcrumb?.sectionName]
    }

    func heading(_ id: SectionID) -> ProjectSection? {
        headings.sections.first { $0.section?.id == id }?.section
    }

    func titles(under id: SectionID) -> [String] {
        headings.sections.first { $0.section?.id == id }?.tasks.map(\.title) ?? []
    }

    /// Opens the add field under a heading and types `title`.
    func capture(_ title: String, under id: SectionID) throws {
        let section = try #require(heading(id))
        add.presentInline(in: sharedProject, section: section)
        try #require(add.inlineHeading == .section(sharedProject, id))
        add.title = title
    }
}

/// Issue #59: a shared project, its sections, its members and a task have the same IDs on two
/// servers, with other names and roles. The screens' models run on ``AccountSession`` and the
/// accounts' own SQLite stores. Quick Add has no assignee, so assigning is tested where the app
/// offers it, in the task's detail. Invented data only; nothing syncs.
@MainActor
@Suite("Account session: equal section and assignee IDs on two servers")
struct AccountSessionCollidingTargetsTests {
    private let accounts = AccountSessionServersTests()
    /// The windows' draft, which follows the open account as in the app.
    private let drafts = QuickAddDraftSlot(delay: .seconds(60))

    // MARK: - Two servers

    /// Writes what a sync would leave in the account's database.
    private func write(
        on id: AccountID, _ change: @Sendable (any LocalStoreTransaction) throws -> Void
    ) async throws {
        let store = try LiveRepository.openStore(at: #require(accounts.manager().databaseURL(for: id)))
        try await store.write(change)
        try store.closeForUpgrade()
    }

    private func setMembership(_ server: Server, on id: AccountID) async throws {
        let memberships = try JSONEncoder().encode([server.membership])
        try await write(on: id) { try $0.setSyncMetadata(memberships, for: "memberships") }
    }

    private func seed(_ server: Server, on id: AccountID) async throws {
        try await write(on: id) { tx in
            try tx.upsertProject(Project(id: sharedProject, name: server.project))
            try tx.upsertSection(
                ProjectSection(id: firstSection, name: server.first, projectID: sharedProject, position: 1))
            try tx.upsertSection(
                ProjectSection(id: secondSection, name: server.second, projectID: sharedProject, position: 2))
            try tx.upsertTask(server.task)
        }
        try await setMembership(server, on: id)
    }

    /// Alpha and Beta are signed in, and Alpha is open.
    private func launch() async throws -> (session: AccountSession, a: AccountID, b: AccountID) {
        var first = AccountSessionServersTests.resultA(userID: firstUser.rawValue)
        var second = AccountSessionServersTests.resultB(userID: secondUser.rawValue)
        first.account.encryptionEnabled = false
        second.account.encryptionEnabled = false
        let a = accounts.manager().store(first).account.id
        let session = accounts.launchOnDisk()
        let drafts = drafts
        session.prepareForServerChange = {
            drafts.flush()
            return true
        }
        try await seed(.alpha, on: a)
        try await session.addServer(second)
        await session.waitUntilOpened()
        let b = try #require(session.account?.id)
        try await seed(.beta, on: b)
        try await open(a, in: session)
        return (session, a, b)
    }

    private func open(_ id: AccountID, in session: AccountSession) async throws {
        try await session.switchServer(to: id)
        await session.waitUntilOpened()
        try #require(session.account?.id == id)
    }

    /// A window on the open account, once it shows the project, its headings and the task.
    private func openWindow(_ session: AccountSession) async throws -> Window {
        let repository = try #require(session.repository as? LiveRepository)
        let edits = try #require(session.taskEditDrafts)
        let draftStore = try #require(session.quickAddDraftStore)
        let lists = TaskLists(repository: repository, editDrafts: edits, toastDuration: .seconds(60))
        drafts.use(draftStore)
        let add = QuickAddModel(repository: repository, projects: lists.projects, store: drafts.store)
        add.team = lists.team
        let headings = lists.projectSectionsModel(sharedProject)
        let detail = lists.detailModel(sharedTask)
        let window = Window(
            repository: repository, lists: lists, headings: headings, detail: detail, add: add,
            runs: [
                Task { await lists.runForTaskWindow() }, Task { await headings.run() }, Task { await detail.run() },
            ])
        try #require(
            await eventually {
                lists.projects.hasLoaded && lists.team.isShared(sharedProject) && headings.hasLoaded
                    && detail.phase == .loaded && !detail.sections.isEmpty
            })
        return window
    }

    private func stored(_ repository: LiveRepository) async throws -> TaskItem {
        try #require(try await repository.currentTask(sharedTask))
    }

    // MARK: - Task detail

    @Test("The same assignee and section are each server's own person and heading, also for a window left open")
    func assigneeAndSection() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await launch()
        let onA = try await openWindow(session)
        defer { onA.close() }
        #expect(onA.place == ["Workshop", "Orders"])
        #expect(onA.detail.assigneeMember?.name == "Kim")
        #expect(onA.detail.assignment?.members.map(\.name) == ["Alex", "Kim"])
        await onA.detail.assign(to: firstUser)
        await onA.detail.moveToSection(secondSection)
        #expect(onA.lists.undo.toast?.action == .moved(projectName: "Workshop › Repairs"))
        #expect(
            await eventually {
                onA.place == ["Workshop", "Repairs"] && onA.detail.assignment?.assignee == .you
            })

        try await open(b, in: session)
        let onB = try await openWindow(session)
        defer { onB.close() }
        let untouched = try await stored(onB.repository)
        #expect(untouched.assigneeID == secondUser && untouched.sectionID == firstSection)
        #expect(onB.place == ["Garden", "Beds"])
        #expect(onB.detail.assignment?.assignee == .you, "Kim's ID is the user's own here")
        #expect(onB.detail.assignment?.members.map(\.name) == ["Sam", "Noor"])

        // Alpha's window assigns once more while Beta is open.
        await onA.detail.assign(to: secondUser)
        let alpha = try await stored(onA.repository)
        #expect(alpha.assigneeID == secondUser && alpha.sectionID == secondSection)
        #expect(try await stored(onB.repository) == untouched)
        #expect(try await onB.repository.unsentChangeCount() == 0)

        await onB.detail.assign(to: firstUser)
        #expect(await eventually { onB.detail.assigneeMember?.name == "Noor" })
        #expect(try await stored(onB.repository).assigneeID == firstUser)
        #expect(try await stored(onA.repository) == alpha)

        // Kim leaves Alpha's project. Beta still has a member with that ID.
        onA.close()
        var left = Server.alpha
        left.colleague = nil
        try await setMembership(left, on: a)
        try await open(a, in: session)
        let again = try await openWindow(session)
        defer { again.close() }
        #expect(again.place == ["Workshop", "Repairs"])
        #expect(again.detail.assignment?.assignee == .someoneElse(secondUser))
        #expect(again.detail.assigneeMember?.name == "")
        #expect(again.detail.assignment?.members.map(\.name) == ["Alex"])
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    // MARK: - Permissions

    @Test("Access lost on one server refuses assigning, moving and adding there, and the other server takes all three")
    func accessLost() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await launch()
        let opened = try #require(session.repository as? LiveRepository)
        let rowOnA = try await stored(opened)
        try await open(b, in: session)
        let onB = try await openWindow(session)
        defer { onB.close() }
        let rowOnB = try await stored(onB.repository)
        #expect(!onB.detail.isReadOnly && onB.detail.assignment?.isEditable == true)
        try onB.capture("Plant the beans", under: firstSection)

        // The window still has the old role, so the write itself must refuse.
        var viewer = Server.beta
        viewer.me.role = .viewer
        try await setMembership(viewer, on: b)
        await onB.detail.assign(to: firstUser)
        #expect(onB.lists.undo.failure?.reason == .unsupported(.readOnlyProject))
        onB.lists.undo.dismissFailure()
        await onB.detail.moveToSection(secondSection)
        #expect(onB.lists.undo.failure?.reason == .unsupported(.readOnlyProject))
        #expect(await !onB.add.save())
        #expect(onB.add.failure == .sectionUnavailable && onB.add.showsModal)
        #expect(onB.add.title == "Plant the beans")
        #expect(try await stored(onB.repository) == rowOnB)
        #expect(try await onB.repository.unsentChangeCount() == 0)

        try await open(a, in: session)
        let onA = try await openWindow(session)
        defer { onA.close() }
        #expect(try await stored(onA.repository) == rowOnA)
        #expect(!onA.detail.isReadOnly && !onA.add.isEdited)
        #expect(onA.add.projectOptions.map(\.project.name) == ["Workshop"])
        await onA.detail.assign(to: firstUser)
        await onA.detail.moveToSection(secondSection)
        #expect(onA.lists.undo.failure == nil)
        try onA.capture("Sharpen the saw", under: firstSection)
        #expect(await onA.add.save())
        let edited = try await stored(onA.repository)
        #expect(edited.assigneeID == firstUser && edited.sectionID == secondSection)
        let added = try #require(onA.add.lastSaved?.task)
        #expect(try await onA.repository.currentTask(added.id)?.sectionID == firstSection)

        // Beta's next window knows the role. Its draft is still there, and still refused.
        onB.close()
        try await open(b, in: session)
        let again = try await openWindow(session)
        defer { again.close() }
        #expect(again.detail.isReadOnly && again.detail.assignment?.isEditable == false)
        #expect(again.add.projectOptions.isEmpty)
        #expect(again.add.title == "Plant the beans" && again.add.draft.section?.name == "Beds")
        #expect(await !again.add.save())
        #expect(again.add.failure == .sectionUnavailable && again.add.title == "Plant the beans")
        #expect(try await again.repository.currentTask(added.id) == nil)
        #expect(try await stored(again.repository) == rowOnB)
        #expect(try await again.repository.unsentChangeCount() == 0)
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    // MARK: - Capture under a heading

    @Test("A task typed under a heading is saved once on its own server, also when Add comes after the switch")
    func sectionCapture() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await launch()
        let onA = try await openWindow(session)
        defer { onA.close() }
        try onA.capture("Cut the boards", under: firstSection)
        #expect(onA.add.draft.section?.name == "Orders")

        try await open(b, in: session)
        let onB = try await openWindow(session)
        defer { onB.close() }
        #expect(!onB.add.isEdited && onB.add.draft.section == nil)
        try onB.capture("Sow the beans", under: firstSection)
        #expect(onB.add.draft.section?.name == "Beds")
        #expect(await onB.add.save())
        #expect(await onA.add.save())

        let sown = try #require(onB.add.lastSaved?.task)
        let cut = try #require(onA.add.lastSaved?.task)
        #expect(try await onB.repository.currentTask(sown.id)?.sectionID == firstSection)
        #expect(try await onA.repository.currentTask(cut.id)?.sectionID == firstSection)
        #expect(try await onA.repository.currentTask(sown.id) == nil)
        #expect(try await onB.repository.currentTask(cut.id) == nil)
        #expect(await eventually { onB.titles(under: firstSection).contains("Sow the beans") })
        #expect(!onB.titles(under: firstSection).contains("Cut the boards"))
        #expect(try await onB.repository.unsentChangeCount() == 1)

        // Alpha's file still had the draft. It is not offered as a second task.
        try await open(a, in: session)
        let again = try await openWindow(session)
        defer { again.close() }
        #expect(await eventually { again.add.title.isEmpty })
        #expect(again.titles(under: firstSection).contains("Cut the boards"))
        #expect(try await again.repository.unsentChangeCount() == 1)
        #expect(accounts.fixture.transport.requests.isEmpty)
    }

    @Test("A heading deleted on one server refuses its draft; the other server's heading with that ID takes tasks")
    func sectionLost() async throws {
        defer { accounts.cleanUp() }
        let (session, a, b) = try await launch()
        let onA = try await openWindow(session)
        defer { onA.close() }
        try onA.capture("Cut the boards", under: firstSection)

        try await open(b, in: session)
        onA.close()
        try await write(on: a) { tx in
            try tx.upsertSection(
                ProjectSection(
                    id: firstSection, name: Server.alpha.first, projectID: sharedProject, position: 1,
                    deletedAt: testNow))
        }
        let onB = try await openWindow(session)
        defer { onB.close() }
        try onB.capture("Sow the beans", under: firstSection)
        #expect(await onB.add.save())
        let sown = try #require(onB.add.lastSaved?.task)
        #expect(try await onB.repository.currentTask(sown.id)?.sectionID == firstSection)

        try await open(a, in: session)
        let again = try await openWindow(session)
        defer { again.close() }
        #expect(again.heading(firstSection) == nil && again.heading(secondSection)?.name == "Repairs")
        #expect(again.add.title == "Cut the boards" && again.add.draft.section?.name == "Orders")
        #expect(await !again.add.save())
        #expect(again.add.failure == .sectionUnavailable && again.add.title == "Cut the boards")
        #expect(try await again.repository.unsentChangeCount() == 0)

        // The user chooses the project again, without the lost heading.
        again.add.projectID = sharedProject
        #expect(await again.add.save())
        let cut = try #require(again.add.lastSaved?.task)
        let saved = try #require(try await again.repository.currentTask(cut.id))
        #expect(saved.projectID == sharedProject && saved.sectionID == nil)
        #expect(try await onB.repository.currentTask(cut.id) == nil)
        #expect(try await onB.repository.unsentChangeCount() == 1)
        #expect(accounts.fixture.transport.requests.isEmpty)
    }
}
