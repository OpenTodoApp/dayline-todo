import Foundation
import Testing
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Issue #159 (T7): a task's comments in its detail. English sample data at the reference
/// date with a few comments; the account IDs are invented.
@Suite("Task detail: comments")
@MainActor
struct TaskCommentsModelTests {
    nonisolated static let me = "account-me"
    nonisolated static let other = "account-other"
    nonisolated static let now = Fixtures.referenceDate

    static func comment(
        _ id: CommentID, by author: String, _ body: String, minutesAgo: Double, parent: CommentID? = nil,
        deleted: Bool = false, on task: T = .buyMilk
    ) -> TaskComment {
        TaskComment(
            id: id, taskID: task.en, authorID: author, parentID: parent, body: body,
            createdAt: now.addingTimeInterval(-minutesAgo * 60), deletedAt: deleted ? now : nil)
    }

    static let seeded = [
        comment("c1", by: other, "Which brand?", minutesAgo: 60),
        comment("c2", by: me, "The usual one", minutesAgo: 50, parent: "c1"),
        comment("c3", by: other, "Gone", minutesAgo: 40, deleted: true),
        // A reply keeps the deleted comment's thread, with a placeholder.
        comment("c6", by: other, "Still here", minutesAgo: 35, parent: "c3"),
        comment("c4", by: me, "Also bread", minutesAgo: 30),
        comment("c5", by: other, "Elsewhere", minutesAgo: 20, on: .expenseReport),
    ]

    func makeRepository(encrypting encrypted: T? = nil) -> FixtureRepository {
        let data = Fixtures.sample(.english)
        let tasks = data.tasks.map { task in
            var task = task
            if task.id == encrypted?.en { task.title = "enc:v1:dGl0bGU" }
            return task
        }
        return FixtureRepository(
            projects: data.projects, tasks: tasks, comments: Self.seeded, calendar: Fixtures.referenceCalendar,
            now: { Self.now })
    }

    private func open(
        _ task: T = .buyMilk, account: String? = me, lists: TaskLists
    ) -> (TaskCommentsModel, Task<Void, Never>) {
        let model = lists.commentsModel(task.en, accountID: account)
        return (model, Task { await model.run() })
    }

    @Test("The threads in order, a deleted comment as a placeholder, and the count")
    func threads() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.threads.count == 3 && model.task != nil })
        #expect(model.threads.map(\.id) == ["c1", "c3", "c4"])
        #expect(model.threads[0].replies.map(\.id) == ["c2"])
        #expect(model.threads[1].root.isDeleted)
        #expect(model.threads[1].replies.map(\.id) == ["c6"])
        #expect(model.count == 4)
        #expect(model.canCompose)
        #expect(model.canDelete(Self.seeded[1]))
        #expect(!model.canDelete(Self.seeded[0]))
        // Someone else's deleted comment, and one's own deleted one, can't be deleted.
        #expect(!model.canDelete(Self.seeded[2]))
    }

    @Test("Authors are named from the membership lists; unknown ones stay unnamed (issue #334)")
    func authorNames() async {
        let repository = makeRepository()
        let home = Fixtures.sample(.english).tasks.first { $0.id == T.buyMilk.en }?.projectID
        await repository.setTeam(
            Team(
                me: UserID(Self.me),
                memberships: [
                    ProjectMembership(
                        projectID: "elsewhere", role: .editor,
                        members: [
                            ProjectMember(id: UserID(Self.other), name: "Alex"),
                            ProjectMember(id: "nameless", name: ""),
                        ])
                ]))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.task != nil && lists.team.team.sharesProjects })
        #expect(home == nil || !lists.team.isShared(home))
        // Named from another shared project's list when the task's project has none.
        #expect(model.authorName(of: Self.seeded[0]) == "Alex")
        #expect(model.authorName(of: Self.comment("n", by: "nameless", "Hi", minutesAgo: 1)) == nil)
        #expect(model.authorName(of: Self.comment("s", by: "stranger", "Hi", minutesAgo: 1)) == nil)
        // A role belongs to its project: the one from elsewhere is not shown here (issue #397).
        #expect(model.authorRole(of: Self.seeded[0]) == nil)
        #expect(model.authorID(of: Self.seeded[0]) == UserID(Self.other))
        let presentation = CommentPresentation(
            Self.seeded[0], accountID: Self.me, memberName: model.authorName(of: Self.seeded[0]), now: Self.now,
            calendar: Fixtures.referenceCalendar, locale: Locale(identifier: "en"))
        #expect(presentation.author == "Alex")
    }

    /// Decides whether an encrypted session offers the field for a new comment (issue #81).
    @Test("Only the task's own project decides whether its comments are shared")
    func sharedProject() async throws {
        let repository = makeRepository()
        let tasks = Fixtures.sample(.english).tasks.filter { !$0.isDeleted }
        let shared = try #require(tasks.first { $0.projectID != nil })
        let project = try #require(shared.projectID)
        let personal = try #require(tasks.first { $0.projectID != project })
        await repository.setTeam(
            Team(me: UserID(Self.me), memberships: [ProjectMembership(projectID: project, role: .viewer)]))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        for (task, isShared) in [(shared, true), (personal, false)] {
            let model = lists.commentsModel(task.id, accountID: Self.me)
            #expect(!model.isInSharedProject, "Unknown until the task is found")
            let modelRun = Task { await model.run() }
            defer { modelRun.cancel() }
            #expect(await eventually { model.task != nil && lists.team.team.sharesProjects })
            #expect(model.isInSharedProject == isShared)
        }
    }

    @Test("Sending writes a top-level comment by the account, clears the field and offers Undo")
    func send() async throws {
        let repository = makeRepository()
        await repository.setOffline(true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.canCompose })
        #expect(!model.canSend)
        model.draft = "  \n "
        #expect(!model.canSend)
        model.draft = "  Get **oat** milk\n"
        #expect(model.canSend)
        #expect(await model.send())
        #expect(model.draft.isEmpty)
        #expect(lists.undo.toast?.action == .commentAdded)
        let pending = try #require(await repository.pendingCommands().last)
        guard case let .addComment(_, written) = pending else {
            Issue.record("expected a new comment, got \(pending)")
            return
        }
        #expect(written.body == "Get **oat** milk")
        #expect(written.authorID == Self.me)
        #expect(written.taskID == T.buyMilk.en)
        #expect(written.parentID == nil)
        #expect(written.createdAt == Self.now)
        #expect(await eventually { model.threads.last?.id == written.id })
        // Offline: it waits, and says so; going online sends it.
        #expect(model.sendStates[written.id] == .sending)
        await repository.setOffline(false)
        #expect(await eventually { model.sendStates.isEmpty })
        #expect(model.count == 5)
    }

    @Test("Undoing a comment before it was sent drops it")
    func undoUnsent() async {
        let repository = makeRepository()
        await repository.setOffline(true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.canCompose })
        model.draft = "Typo"
        #expect(await model.send())
        #expect(await eventually { model.count == 5 })
        await lists.undo.undo()
        #expect(await eventually { model.count == 4 && model.sendStates.isEmpty })
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Deleting one's own comment leaves a placeholder; Undo restores it")
    func delete() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.count == 4 })
        // Someone else's comment is not deleted.
        await model.delete(Self.seeded[0])
        #expect(await staysTrue { model.count == 4 })
        await model.delete(Self.seeded[4])
        #expect(lists.undo.toast?.action == .commentDeleted)
        #expect(await eventually { model.count == 3 })
        // c4 had no replies: its thread disappears.
        #expect(model.threads.map(\.id) == ["c1", "c3"])
        await lists.undo.undo()
        #expect(await eventually { model.count == 4 && model.threads.map(\.id) == ["c1", "c3", "c4"] })
    }

    @Test("A comment that cannot be sent says so; one the server refuses comes back into the field")
    func failures() async {
        let repository = makeRepository()
        await repository.setFailure(.failingSync(.server(statusCode: 503)))
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.canCompose })
        model.draft = "Waiting"
        #expect(await model.send())
        #expect(await eventually { model.sendStates.values.contains(.notSent) })

        let refusing = makeRepository()
        await refusing.setFailure(.rejecting(reason: "forbidden"))
        let (refusingLists, refusingRun) = makeLists(refusing)
        defer { refusingRun.cancel() }
        let (refused, refusedRun) = open(lists: refusingLists)
        defer { refusedRun.cancel() }
        #expect(await eventually { refused.canCompose })
        refused.draft = "Not allowed"
        #expect(await refused.send())
        #expect(await eventually { refused.wasRefused })
        #expect(refused.draft == "Not allowed")
        #expect(refused.count == 4)
        #expect(refused.sendStates.isEmpty)
    }

    @Test("Nothing is written without the account, on an encrypted task, or over the limit")
    func cannotCompose() async {
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (anonymous, anonymousRun) = open(account: nil, lists: lists)
        defer { anonymousRun.cancel() }
        #expect(await eventually { anonymous.task != nil && anonymous.count == 4 })
        #expect(!anonymous.canCompose)
        anonymous.draft = "Hello"
        #expect(!anonymous.canSend)
        #expect(await anonymous.send() == false)
        #expect(!anonymous.canDelete(Self.seeded[1]))

        let (model, modelRun) = open(lists: lists)
        defer { modelRun.cancel() }
        #expect(await eventually { model.canCompose })
        model.draft = String(repeating: "a", count: CommentText.maximumBytes)
        #expect(model.isDraftTooLong)
        #expect(!model.canSend)

        let encrypted = makeRepository(encrypting: .buyMilk)
        let (encryptedLists, encryptedRun) = makeLists(encrypted)
        defer { encryptedRun.cancel() }
        let (locked, lockedRun) = open(lists: encryptedLists)
        defer { lockedRun.cancel() }
        #expect(await eventually { locked.task != nil && locked.count == 4 })
        #expect(!locked.canCompose)
    }
}
