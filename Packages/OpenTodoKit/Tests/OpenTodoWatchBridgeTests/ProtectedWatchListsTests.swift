import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

// Issue #81: an encrypted account's lists next to Today, as an ordinary account has them: up to
// three projects, and a task completed from a list can be reopened there. All of it only in the
// answers of one unlocked period.

@Suite("Encrypted account on the iPhone: projects and reopening (issue #81)")
@MainActor
struct ProtectedWatchListsTests {
    private static let glaze = TaskItem(
        id: "glaze", title: "Glaze the bowls", projectID: "pottery", createdAt: Times.at(-86_400))
    private static let clay = TaskItem(
        id: "clay", title: "Order clay", projectID: "pottery", createdAt: Times.at(-86_400))
    private static let pottery = WatchListID.project("pottery")

    let transport = FakeTransport()
    let account = FakeEncryptedAccount(tasks: Tasks.all + [Self.glaze, Self.clay])

    init() {
        account.choose((id: "pottery", name: "Pottery"))
    }

    private func makeAccess(now: @escaping @Sendable () -> Date = { Times.now }) -> ProtectedWatchAccess {
        ProtectedWatchAccess(
            accountKey: fixtureAccountKey, port: account.port, transport: transport, calendar: Times.calendar,
            readLimit: .seconds(2), now: now)
    }

    private func answer(
        _ access: ProtectedWatchAccess, _ command: WatchCommand? = nil, session: String? = nil
    ) async throws -> ProtectedWatchReply {
        var replies: [ProtectedWatchReply] = []
        let request = ProtectedWatchRequest(
            id: UUID().uuidString, accountKey: fixtureAccountKey, sessionID: session, command: command)
        await access.answer(request) { replies.append($0) }
        #expect(replies.count == 1, "Answered exactly once")
        return try #require(replies.first)
    }

    /// The unlocked period, begun with an answer that shows the lists.
    private func openSession(_ access: ProtectedWatchAccess) async throws -> String {
        try #require(try await answer(access).content?.sessionID)
    }

    private func complete(
        _ id: TaskID, _ command: CommandID = "c1", at date: Date = Times.now, namesake: String? = nil
    ) -> WatchCommand {
        .complete(id, id: command, issuedAt: date, accountKey: fixtureAccountKey, namesake: namesake)
    }

    private func reopen(_ id: TaskID, _ command: CommandID = "c2", namesake: String? = nil) -> WatchCommand {
        .uncomplete(id, id: command, issuedAt: Times.now, accountKey: fixtureAccountKey, namesake: namesake)
    }

    private func lists(_ reply: ProtectedWatchReply) throws -> WatchLists {
        try #require(reply.content?.snapshot.lists)
    }

    private func ids(_ reply: ProtectedWatchReply, _ list: WatchListID) throws -> [TaskID] {
        try #require(try lists(reply).list(list)).groups.flatMap(\.taskIDs)
    }

    /// The task as the lists have it; `nil` when no list does.
    private func row(_ reply: ProtectedWatchReply, _ id: TaskID) throws -> TodaySnapshot.Item? {
        try lists(reply).tasks.first { $0.id == id }
    }

    // MARK: Projects

    @Test("The chosen projects, at most three, in the reply and nowhere else")
    func projects() async throws {
        account.choose(
            (id: "pottery", name: "Pottery"), (id: "garden", name: "Garden"), (id: "books", name: "Books"),
            (id: "boat", name: "Boat"))
        let reply = try await answer(makeAccess())
        let lists = try lists(reply)
        #expect(lists.lists.map(\.id) == [.inbox, .upcoming, Self.pottery, .project("garden"), .project("books")])
        #expect(lists.list(Self.pottery)?.name == "Pottery")
        #expect(lists.list(Self.pottery)?.openCount == 2)
        #expect(try ids(reply, Self.pottery) == ["clay", "glaze"])
        #expect(transport.drain().isEmpty)
    }

    @Test("Locked, before or while they are read: no project and no name", arguments: [true, false])
    func lockedProjects(_ isLockedBefore: Bool) async throws {
        if isLockedBefore {
            account.status = .locked
        } else {
            account.onRead { $0.status = .locked }
        }
        let reply = try await answer(makeAccess())
        #expect(reply.content == nil)
        #expect(reply.refusal == .locked)
        let body = String(decoding: try WatchEnvelope.protected(.reply(reply)).body, as: UTF8.self)
        #expect(!body.contains("Pottery"))
        #expect(transport.drain().isEmpty)
    }

    // MARK: Reopening

    @Test("Completed from a project: it stays there, completed, until it is reopened there")
    func reopenInAProject() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        let completed = try await answer(access, complete("glaze"), session: session)
        #expect(completed.outcome == .stored)
        // The next renewal has it too.
        for reply in [completed, try await answer(access, session: session)] {
            #expect(try row(reply, "glaze")?.isCompleted == true)
            #expect(try ids(reply, Self.pottery) == ["clay", "glaze"])
            #expect(try lists(reply).list(Self.pottery)?.openCount == 1)
        }
        let reopened = try await answer(access, reopen("glaze"), session: session)
        #expect(reopened.outcome == .stored)
        #expect(try row(reopened, "glaze")?.isCompleted == false)
        #expect(try lists(reopened).list(Self.pottery)?.openCount == 2)
        #expect(account.performed.map(\.id) == ["c1", "c2"])
        #expect(transport.drain().isEmpty)
    }

    @Test("The same from the Inbox and from a day of the next seven", arguments: [Tasks.inbox, Tasks.tomorrow])
    func reopenElsewhere(_ task: TaskItem) async throws {
        let list: WatchListID = task.due == nil ? .inbox : .upcoming
        let access = makeAccess()
        let session = try await openSession(access)
        let completed = try await answer(access, complete(task.id), session: session)
        #expect(try row(completed, task.id)?.isCompleted == true)
        let group = try #require(try lists(completed).list(list)?.groups.first)
        #expect(group == WatchLists.Group(day: task.due?.date, taskIDs: [task.id]))
        let reopened = try await answer(access, reopen(task.id), session: session)
        #expect(try row(reopened, task.id)?.isCompleted == false)
        #expect(try lists(reopened).list(list)?.groups == [group])
    }

    @Test("Lists that are a moment behind the change: the row neither turns back nor goes")
    func lateLists() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        account.holdLists(true)
        let completed = try await answer(access, complete("glaze"), session: session)
        #expect(try row(completed, "glaze")?.isCompleted == true)
        #expect(try lists(completed).list(Self.pottery)?.openCount == 1)

        // Now they have the completion, and then are behind the undo.
        account.holdLists(false)
        account.holdLists(true)
        let reopened = try await answer(access, reopen("glaze"), session: session)
        #expect(try row(reopened, "glaze")?.isCompleted == false)
        #expect(try ids(reopened, Self.pottery) == ["clay", "glaze"])
    }

    @Test("Only the ID is kept: a completed row reads as its task does now")
    func rereads() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        account.change("glaze") { $0.title = "Glaze the plates" }
        #expect(try row(try await answer(access, session: session), "glaze")?.title == "Glaze the plates")
        // Deleted on the iPhone.
        account.change("glaze") { $0.deletedAt = Times.now }
        #expect(try row(try await answer(access, session: session), "glaze") == nil)
    }

    @Test("Reopened on the iPhone: open again, once")
    func reopenedElsewhere() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        account.change("glaze") { $0.completedAt = nil }
        let reply = try await answer(access, session: session)
        #expect(try row(reply, "glaze")?.isCompleted == false)
        #expect(try ids(reply, Self.pottery) == ["clay", "glaze"])
    }

    @Test("The next day the completed rows are gone")
    func nextDay() async throws {
        let clock = TestClock()
        let access = makeAccess(now: clock.closure)
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        clock.advance(by: 86_400)
        #expect(try row(try await answer(access, session: session), "glaze") == nil)
    }

    @Test("At most five completed rows a list, the latest ones")
    func limit() async throws {
        let tasks = (1...7).map {
            TaskItem(id: TaskID("p\($0)"), title: "Pot \($0)", projectID: "pottery", createdAt: Times.at(-86_400))
        }
        let account = FakeEncryptedAccount(tasks: tasks)
        account.choose((id: "pottery", name: "Pottery"))
        let access = ProtectedWatchAccess(
            accountKey: fixtureAccountKey, port: account.port, transport: transport, calendar: Times.calendar,
            readLimit: .seconds(2), now: { Times.now })
        let session = try await openSession(access)
        var last: ProtectedWatchReply?
        for (index, task) in tasks.enumerated() {
            let command = complete(task.id, CommandID("c\(index)"), at: Times.at(Double(index)))
            last = try await answer(access, command, session: session)
            #expect(last?.outcome == .stored)
        }
        #expect(try ids(try #require(last), Self.pottery) == ["p7", "p6", "p5", "p4", "p3"])
    }

    // MARK: Another task with the same ID

    /// The marks of the task's rows, in Today and in the lists.
    private func marks(_ reply: ProtectedWatchReply, _ id: TaskID) throws -> [String?] {
        let snapshot = try #require(reply.content?.snapshot)
        return (snapshot.items + (snapshot.lists?.tasks ?? [])).filter { $0.id == id }.map(\.namesake)
    }

    @Test(
        "After a restore its row is marked wherever the Watch shows it, and it can be completed and reopened",
        arguments: [Tasks.today.id, Tasks.inbox.id, Tasks.tomorrow.id, "glaze"] as [TaskID])
    func namesake(_ id: TaskID) async throws {
        account.mark(id, as: "n1")
        let access = makeAccess()
        let first = try await answer(access)
        let session = try #require(first.content?.sessionID)
        #expect(try marks(first, id) == ["n1"])
        #expect(try marks(first, "clay") == [nil])

        let completed = try await answer(access, complete(id, namesake: "n1"), session: session)
        #expect(completed.outcome == .stored)
        #expect(try marks(completed, id) == ["n1"])
        let reopened = try await answer(access, reopen(id, namesake: "n1"), session: session)
        #expect(reopened.outcome == .stored)
        #expect(try marks(reopened, id) == ["n1"])
        #expect(account.rows == [ShownTask(id, namesake: "n1"), ShownTask(id, namesake: "n1")])
        #expect(transport.drain().isEmpty)
    }

    @Test("Without the mark, or with an earlier one, nothing is written", arguments: [nil, "n0"])
    func otherMark(_ namesake: String?) async throws {
        account.mark("glaze", as: "n1")
        let access = makeAccess()
        let session = try await openSession(access)
        let reply = try await answer(access, complete("glaze", namesake: namesake), session: session)
        #expect(reply.outcome == .refused)
        #expect(try row(reply, "glaze")?.isCompleted == false)
        #expect(account.performed.isEmpty)
    }

    @Test("The earlier task is back: a change made on the other one is refused, one made on it is not")
    func earlierTaskReturns() async throws {
        account.mark("glaze", as: "n1")
        let access = makeAccess()
        let session = try await openSession(access)
        account.mark("glaze", as: nil)
        let stale = try await answer(access, complete("glaze", namesake: "n1"), session: session)
        #expect(stale.outcome == .refused)
        #expect(account.performed.isEmpty)
        #expect(try marks(stale, "glaze") == [nil])
        #expect(try await answer(access, complete("glaze", "c2"), session: session).outcome == .stored)
        #expect(account.rows == [ShownTask("glaze")])
    }

    @Test("Lists that can't be read: Today's rows are marked all the same")
    func namesakeWithoutLists() async throws {
        account.mark(Tasks.today.id, as: "n1")
        var port = account.port
        port.lists = { AsyncStream { $0.finish() } }
        let access = ProtectedWatchAccess(
            accountKey: fixtureAccountKey, port: port, transport: transport, calendar: Times.calendar,
            readLimit: .seconds(2), now: { Times.now })
        let reply = try await answer(access)
        #expect(reply.content?.snapshot.lists == nil)
        #expect(try marks(reply, Tasks.today.id) == ["n1"])
    }

    // MARK: Loss of access

    @Test("Locked: the period's completed rows are forgotten, and its undo is refused")
    func lockEndsReopening() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        account.status = .locked
        access.statusChanged()
        let locked = try await answer(access, reopen("glaze"), session: session)
        #expect(locked.refusal == .locked)
        #expect(locked.content == nil)
        account.status = .unlocked
        access.statusChanged()
        let ended = try await answer(access, reopen("glaze"), session: session)
        #expect(ended.refusal == .ended)
        #expect(ended.outcome == .notStored)
        #expect(account.performed.map(\.id) == ["c1"])
        let next = try await answer(access)
        #expect(next.content?.sessionID != session)
        #expect(try row(next, "glaze") == nil)
        #expect(try ids(next, Self.pottery) == ["clay"])
    }

    @Test("Locked between the look at the task and the undo: nothing is written")
    func locksBeforeTheUndo() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        account.onRead { $0.status = .locked }
        let reply = try await answer(access, reopen("glaze"), session: session)
        #expect(reply.outcome == .notStored)
        #expect(reply.content == nil)
        #expect(account.performed.map(\.id) == ["c1"])
    }

    @Test("Locked right after the write: stored, without a task, and not carried into the next period")
    func locksAfterTheWrite() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        account.onStored { $0.status = .locked }
        let reply = try await answer(access, complete("glaze"), session: session)
        #expect(reply.outcome == .stored)
        #expect(reply.refusal == .locked)
        #expect(reply.content == nil)
        access.statusChanged()
        account.status = .unlocked
        access.statusChanged()
        #expect(try row(try await answer(access), "glaze") == nil)
    }

    @Test("Closed: nothing is reopened and nothing answered")
    func closed() async throws {
        let access = makeAccess()
        let session = try await openSession(access)
        _ = try await answer(access, complete("glaze"), session: session)
        access.close()
        let reply = try await answer(access, reopen("glaze"), session: session)
        #expect(reply.refusal == .otherAccount)
        #expect(reply.content == nil)
        #expect(account.performed.map(\.id) == ["c1"])
    }
}
