import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A server restore cuts off a pull that has brought a title but not yet the project it belongs to
/// (issue #81). Queued again like every other field, the title of somebody else's task would go
/// into this account's Inbox. So what has no known place is neither sent nor shown until the
/// restored server says where it belongs, and the user's changes to it wait. Items of this device
/// and of earlier, complete pulls are sent as ever. Synthetic data only.
@Suite("A restore before the place of an item is known (issue #81)")
struct UnplacedItemsRestoreTests {
    /// A new device of `account-a` and its server, which lists `reno` as shared and sends one op per
    /// page.
    private struct Setup {
        var server = FakeSyncServer()
        var device: Device

        init(role: Role = .editor, isShared: Bool = true, sqlite: Bool = false) throws {
            device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
            server.update {
                $0.pageSize = 1
                $0.membershipObjects = isShared ? [role.membership] : []
            }
        }

        /// A whole run of a new engine, as after a relaunch, or one that stops after `exchanges`.
        @discardableResult
        func sync(exchanges: Int = 10_000) async -> SyncRunReport {
            var configuration = SyncEngineConfiguration.tests
            configuration.maximumExchangesPerRun = exchanges
            return await device.engine(server, configuration: configuration).sync()
        }

        /// The server comes back without any data of the account.
        func restoreEmpty(_ generation: String = "generation-2") {
            server.restore(FakeSyncServer.State(), generation: generation)
            server.update { $0.membershipObjects = [] }
        }

        /// The task `open`: its title first, its project on the next page.
        func writeTask(in project: JSONValue = .string("reno")) {
            server.write("task", "open", "title", .string("Secret step"), ts: 3)
            server.write("task", "open", "project_id", project, ts: 3)
        }

        func record() async throws -> UnplacedItems {
            try await device.store.read { tx in try UnplacedItems.read(tx) }
        }

        /// Whether the store has a row for any of these IDs.
        func rows(_ ids: String...) async throws -> Set<String> {
            try await device.store.read { tx in
                Set(
                    try ids.filter { id in
                        try tx.task(TaskID(id)) != nil || tx.section(SectionID(id)) != nil
                            || tx.comment(CommentID(id)) != nil
                    })
            }
        }

        func registers(_ entity: EntityRef) async throws -> Set<String> {
            try await device.store.read { tx in Set(try tx.fieldRegisters(of: entity).map(\.field)) }
        }

        func outbox() async throws -> [PendingOp] {
            try await device.store.pendingOps(.all, limit: nil)
        }

        /// The IDs of all items the server got ops about after its first `requests` requests.
        func sent(after requests: Int = 0) -> Set<String> {
            Set(server.requests.dropFirst(requests).flatMap(\.ops).map(\.entityId))
        }

        /// A subtask of `parent`, as the app writes it: `project_id` is `null` like the parent's.
        func createSubtask(_ id: String, of parent: String) async throws {
            let now = device.clock.now
            var draft = TaskItem(id: TaskID(id), title: "My \(id)", createdAt: now)
            draft.parentID = TaskID(parent)
            let task = draft
            let ops = TaskField.allCases.filter { $0.isWritten(creating: task) }.map { field in
                LocalOp(entity: .task(task.id), field: field.rawValue, value: field.value(of: task))
            }
            _ = try await device.store.write { tx in
                try tx.applyLocalChange(LocalChange(commandID: .generate(), tasks: [task], ops: ops, now: now))
            }
        }
    }

    enum Role: CaseIterable, Sendable {
        case owner, editor

        var membership: JSONValue {
            OwnerSetup.membership(
                role: self == .owner ? "owner" : "editor", owner: self == .owner ? "account-a" : "account-b")
        }
    }

    /// An item whose content comes on a page before its place.
    enum Part: CaseIterable, Sendable {
        case task, section, note, comment, commentOnNote, attachment

        var entity: EntityRef { EntityRef(kind: kind, id: "x") }

        private var kind: EntityKind {
            switch self {
            case .task: .task
            case .section: .section
            case .note: "note"
            case .comment, .commentOnNote: .comment
            case .attachment: "attachment"
            }
        }

        /// Arrives before the restore.
        var content: String {
            switch self {
            case .task, .note: "title"
            case .section, .attachment: "name"
            case .comment, .commentOnNote: "body"
            }
        }

        /// The field that names the place, and its value. It doesn't arrive.
        var link: (field: String, id: String) {
            switch self {
            case .task, .section, .note: ("project_id", "reno")
            case .comment, .attachment: ("task_id", "open")
            case .commentOnNote: ("note_id", "paper")
            }
        }
    }

    // MARK: - Not sent, not shown, not deleted

    @Test(
        "One page, then a restore to an empty server: the part that came is neither sent nor shown",
        arguments: Part.allCases, Role.allCases)
    func cutOff(part: Part, role: Role) async throws {
        let setup = try Setup(role: role)
        let (kind, id) = (part.entity.kind.rawValue, part.entity.id)
        setup.server.write(kind, id, part.content, .string("Secret"), ts: 3)
        setup.server.write(kind, id, part.link.field, .string(part.link.id), ts: 3)
        await setup.sync(exchanges: 1)
        #expect(try await setup.record().arriving == [part.entity])
        let fields = try await setup.registers(part.entity)
        #expect(fields == [part.content])
        setup.restoreEmpty()

        for _ in 0..<3 { await setup.sync() }

        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("x").isEmpty)
        #expect(try await setup.outbox().isEmpty)
        // Nothing is deleted either.
        #expect(try await setup.registers(part.entity) == fields)
        #expect(try await setup.record().protected == [part.entity])

        // A further restore changes nothing about it.
        setup.restoreEmpty("generation-3")
        for _ in 0..<2 { await setup.sync() }
        #expect(setup.sent().isEmpty)
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.record().protected == [part.entity])
    }

    @Test("What hangs on a task without a place is protected with it")
    func dependents() async throws {
        let setup = try Setup()
        setup.server.write("comment", "remark", "task_id", .string("open"), ts: 3)
        setup.server.write("comment", "remark", "author_id", .string("account-b"), ts: 3)
        setup.server.write("comment", "remark", "body", .string("Secret remark"), ts: 3)
        setup.server.write("task", "child", "parent_id", .string("open"), ts: 3)
        setup.server.write("task", "child", "title", .string("Secret substep"), ts: 3)
        setup.server.write("task", "child", "project_id", .null, ts: 3)
        setup.writeTask()
        // All but the last page, which names the project.
        await setup.sync(exchanges: 7)
        #expect(try await setup.rows("open", "child", "remark") == ["open", "child", "remark"])
        setup.restoreEmpty()

        for _ in 0..<2 { await setup.sync() }

        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("open", "child", "remark").isEmpty)
        #expect(try await setup.registers(.task("child")) == ["parent_id", "title", "project_id"])
    }

    @Test("The same when only the pull of later changes was cut off, with the database of the app")
    func laterPull() async throws {
        let setup = try Setup(sqlite: true)
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 2)
        await setup.sync()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        #expect(try await setup.rows("open") == ["open"])
        setup.restoreEmpty()

        for _ in 0..<2 { await setup.sync() }

        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("open").isEmpty)
        #expect(try await setup.record().protected == [.task("open")])
    }

    // MARK: - The user's own

    @Test(
        "Changes to it wait with their IDs and go once it is back; the user's own tasks go at once",
        arguments: Role.allCases, [false, true])
    func userChanges(role: Role, sqlite: Bool) async throws {
        let setup = try Setup(role: role, sqlite: sqlite)
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        try await setup.createSubtask("substep", of: "open")
        for (field, value) in [("body", "My reply"), ("task_id", "open"), ("author_id", "account-a")] {
            try await setup.device.op(.comment("reply"), field, JSONCoding.encode(value))
        }
        let waiting = try await setup.outbox().map(\.id)
        // One names the Inbox, the other one no place at all.
        try await setup.device.createTask("explicit", title: "Mine")
        try await setup.device.op(.task("bare"), "title", JSONCoding.encode("Mine too"))
        setup.restoreEmpty()

        await setup.sync()
        #expect(setup.sent() == ["explicit", "bare"])
        #expect(setup.server.ids("task") == ["explicit", "bare"])
        #expect(try await setup.outbox().map(\.id) == waiting)
        #expect(try await setup.rows("open", "substep", "reply").isEmpty)
        #expect(try await setup.rows("explicit") == ["explicit"])

        // Later changes to the own tasks go too.
        try await setup.device.edit("explicit", .title, JSONCoding.encode("Mine, edited"))
        try await setup.device.createTask("later", title: "Mine as well")
        await setup.sync()
        #expect(setup.sent() == ["explicit", "bare", "later"])
        #expect(setup.server.values("task", "explicit")["title"] == .string("Mine, edited"))
        #expect(try await setup.outbox().map(\.id) == waiting)

        // The project is shared again, and another client sends the task.
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 2)
        setup.writeTask()
        setup.server.update { $0.membershipObjects = [role.membership] }
        for _ in 0..<2 { await setup.sync() }
        let task = try #require(try await setup.device.store.task("open"))
        #expect(task.title == "Edited offline")
        #expect(task.projectID == "reno")
        #expect(try await setup.rows("substep", "reply") == ["substep", "reply"])
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(setup.server.values("task", "substep")["parent_id"] == .string("open"))
        #expect(setup.server.values("comment", "reply")["body"] == .string("My reply"))
        #expect(Set(waiting).isSubset(of: setup.server.requests.flatMap(\.ops).map { OpID($0.id) }))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.record() == UnplacedItems())
    }

    @Test("Tasks of this device are sent again after a second restore, before the first pull is complete")
    func ownTasksAcrossRestores() async throws {
        let setup = try Setup()
        for number in 1...4 {
            setup.server.write("label", "label-\(number)", "name", .string("Label"), ts: 2)
        }
        let shared = setup.server.backup()
        await setup.sync(exchanges: 1)
        try await setup.device.createTask("explicit", title: "Mine")
        try await setup.device.op(.task("bare"), "title", JSONCoding.encode("Mine too"))
        setup.server.restore(shared, generation: "generation-2")
        // The first answer names the restore; the tasks go with the next request.
        await setup.sync(exchanges: 3)
        #expect(setup.server.ids("task") == ["explicit", "bare"])
        #expect(try await setup.device.store.syncCheckpoint().cursor < setup.server.latestSeq)
        #expect(try await setup.record() == UnplacedItems())

        setup.restoreEmpty("generation-3")
        await setup.sync()
        #expect(setup.server.ids("task") == ["explicit", "bare"])
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("A task that a complete pull brought without a place is in the Inbox and is sent as ever")
    func completePull() async throws {
        let setup = try Setup()
        setup.server.write("task", "loose", "title", .string("Mine from the web"), ts: 3)
        setup.server.write("label", "last", "name", .string("Label"), ts: 3)
        await setup.sync()
        #expect(try await setup.record() == UnplacedItems())
        // Twice, and the second time before the pull is complete.
        let shared = setup.server.backup()
        setup.server.restore(shared, generation: "generation-2")
        await setup.sync(exchanges: 1)
        #expect(try await setup.rows("loose") == ["loose"])
        setup.restoreEmpty("generation-3")
        await setup.sync()
        #expect(setup.server.ids("task") == ["loose"])
        #expect(try await setup.outbox().isEmpty)
    }

    /// Its place is as unknown as that of the item it hangs on now. It must not stay in the lists
    /// either, where every edit would wait without a word.
    @Test(
        "An own task that another device puts below it is out of sight with its subtasks until that ends",
        arguments: [false, true], [false, true])
    func ownTaskBelow(isTakenAway: Bool, sqlite: Bool) async throws {
        let setup = try Setup(sqlite: sqlite)
        try await setup.device.createTask("mine", title: "Mine")
        try await setup.createSubtask("step", of: "mine")
        await setup.sync()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        setup.restoreEmpty()
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.rows("open", "mine", "step") == ["mine", "step"])
        #expect(setup.server.ids("task") == ["mine", "step"])

        let ts = Int64(setup.device.clock.now.timeIntervalSince1970 * 1_000) + 1_000
        setup.server.write("task", "mine", "parent_id", .string("open"), ts: ts)
        await setup.sync()
        #expect(try await setup.rows("open", "mine", "step").isEmpty)
        #expect(try await setup.record().protected == [.task("open")])
        #expect(try await !setup.registers(.task("mine")).isEmpty)
        let hidden = try await setup.device.store.read { tx in
            try RestoreHiddenTasks.among(["open", "mine", "step"], in: tx)
        }
        #expect(hidden == ["open", "mine", "step"])

        if isTakenAway {
            setup.server.write("task", "mine", "parent_id", .null, ts: ts + 1)
        } else {
            setup.writeTask()
            setup.server.update { $0.membershipObjects = [Role.editor.membership] }
        }
        for _ in 0..<2 { await setup.sync() }
        let shown: Set<String> = isTakenAway ? ["mine", "step"] : ["open", "mine", "step"]
        #expect(try await setup.rows("open", "mine", "step") == shown)
        let mine = try #require(try await setup.device.store.task("mine"))
        #expect(mine.title == "Mine")
        #expect(mine.parentID == (isTakenAway ? nil : "open"))
        #expect(try await setup.device.store.task("step")?.parentID == "mine")
        #expect(try await setup.outbox().isEmpty)
        #expect(setup.server.values("task", "mine")["title"] == .string("Mine"))
    }

    @Test("An account without shared projects sends the part that came, as before")
    func nothingShared() async throws {
        let setup = try Setup(isShared: false)
        setup.writeTask(in: .string("home"))
        await setup.sync(exchanges: 1)
        #expect(try await setup.record() == UnplacedItems())
        setup.restoreEmpty()
        await setup.sync()
        #expect(setup.server.values("task", "open") == ["title": .string("Secret step")])
        #expect(try await setup.rows("open") == ["open"])
    }

    // MARK: - What the restored server says

    @Test("It is out of sight only until the restored server names its project", arguments: [false, true])
    func serverStillHasIt(sqlite: Bool) async throws {
        let setup = try Setup(sqlite: sqlite)
        setup.writeTask()
        setup.server.write("project", "reno", "name", .string("Secret plan"), ts: 3)
        await setup.sync(exchanges: 1)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        setup.server.restore(setup.server.backup(), generation: "generation-2")

        // The answer that names the restore, and the page with the title.
        await setup.sync(exchanges: 2)
        #expect(try await setup.rows("open").isEmpty)
        #expect(try await setup.record().returned == [.task("open")])
        #expect(setup.sent().isEmpty)

        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.device.store.task("open")?.projectID == "reno")
        #expect(setup.server.values("task", "open")["title"] == .string("Edited offline"))
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.record() == UnplacedItems())
    }

    @Test("If the restored server has it without a place, it is in the Inbox with the last page")
    func broughtWithoutPlace() async throws {
        let setup = try Setup()
        setup.server.write("task", "loose", "title", .string("Mine from the web"), ts: 3)
        setup.server.write("label", "last", "name", .string("Label"), ts: 3)
        await setup.sync(exchanges: 1)
        setup.server.restore(setup.server.backup(), generation: "generation-2")
        await setup.sync(exchanges: 2)
        #expect(try await setup.rows("loose").isEmpty)

        await setup.sync()
        let task = try #require(try await setup.device.store.task("loose"))
        #expect(task.projectID == nil)
        #expect(try await setup.record() == UnplacedItems())
        #expect(try await setup.outbox().isEmpty)
    }

    @Test(
        "If it belongs to a project that is gone, it goes as well, and an owner's is kept aside",
        arguments: Role.allCases)
    func placedOutOfReach(role: Role) async throws {
        let setup = try Setup(role: role)
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        setup.restoreEmpty()
        await setup.sync()

        // Another client sends its copy, and the project is not listed.
        setup.writeTask()
        for _ in 0..<2 { await setup.sync() }

        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("open").isEmpty)
        #expect(try await setup.registers(.task("open")).isEmpty)
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.record() == UnplacedItems())
        let withheld = try await setup.device.store.read { tx in try RestoredProjects.read(tx).withheld["reno"] }
        #expect(withheld?.changes == (role == .owner ? 1 : nil))
    }

    @Test("If the server deleted it, nothing of it is left, and the user's own subtask is an ordinary task")
    func purged() async throws {
        let setup = try Setup()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.createSubtask("substep", of: "open")
        setup.restoreEmpty()
        await setup.sync()
        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("substep").isEmpty)

        setup.server.purge("task", "open")
        await setup.sync()
        #expect(try await setup.registers(.task("open")).isEmpty)
        #expect(try await setup.record() == UnplacedItems())
        #expect(setup.sent() == ["substep"])
        #expect(try await setup.rows("open", "substep") == ["substep"])
        #expect(setup.server.values("task", "substep")["title"] == .string("My substep"))
        #expect(try await setup.outbox().isEmpty)
    }

    // MARK: - Beside the lists

    @Test("An old undo step, a notification and a stored draft treat it like the rest that a restore hid")
    func besideTheLists() async throws {
        let setup = try Setup()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.createSubtask("substep", of: "open")
        try await setup.device.createTask("explicit", title: "Mine")
        let store = setup.device.store
        let mark = try await store.read { tx in try RestoreProtection.mark(in: tx) }
        func hidden() async throws -> (undo: Set<EntityRef>, tasks: Set<TaskID>, drafts: [Set<String>]) {
            try await store.read { tx in
                (
                    try RestoreProtection.protectedEntities(since: mark, in: tx).filter { $0.kind == .task },
                    try RestoreHiddenTasks.among(["open", "substep", "explicit", "never-seen"], in: tx),
                    try ["open", "substep", "explicit"].map { try WithheldTasks.keys(of: $0, in: tx) }
                )
            }
        }
        let before = try await hidden()
        #expect(before.undo.isEmpty && before.tasks.isEmpty && before.drafts == [[], [], []])

        setup.restoreEmpty()
        await setup.sync()
        let after = try await hidden()
        #expect(after.undo == [.task("open"), .task("substep")])
        #expect(after.tasks == ["open", "substep"])
        #expect(after.drafts == [[UnplacedItems.key], [UnplacedItems.key], []])

        setup.writeTask()
        setup.server.update { $0.membershipObjects = [Role.editor.membership] }
        await setup.sync()
        #expect(try await setup.rows("open", "substep") == ["open", "substep"])
        let back = try await hidden()
        #expect(back.undo.isEmpty && back.tasks.isEmpty && back.drafts == [[], [], []])
    }

    /// Nobody can tell whether it was in the account's own project, which is kept aside, or is new in
    /// the other one. So nothing that was here before goes there.
    @Test("In another owner's project with the ID of the own one it stays closed, with the user's old changes")
    func placedInAnotherWithTheSameID() async throws {
        let setup = try Setup(role: .owner)
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.device.edit("open", .title, JSONCoding.encode("Edited offline"))
        let waiting = try await setup.outbox().map(\.id)
        setup.restoreEmpty()
        await setup.sync()
        let withheld = try await setup.device.store.read { tx in Set(try RestoredProjects.read(tx).withheld.keys) }
        #expect(withheld == ["reno"])

        setup.server.write("project", "reno", "name", .string("Plan of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "open", "title", .string("Step of the other"), ts: 60, device: "device-of-b")
        setup.server.write("task", "open", "project_id", .string("reno"), ts: 60, device: "device-of-b")
        setup.server.update { $0.membershipObjects = [Role.editor.membership] }
        for _ in 0..<3 { await setup.sync() }
        #expect(try await setup.device.project("reno")?.name == "Plan of the other")
        #expect(setup.sent().isEmpty)
        #expect(try await setup.rows("open").isEmpty)
        #expect(try await setup.outbox().map(\.id) == waiting)

        // It goes with that project, and the user is told about the change.
        setup.server.update { $0.membershipObjects = [] }
        for _ in 0..<2 { await setup.sync() }
        #expect(setup.sent().isEmpty)
        #expect(try await setup.outbox().isEmpty)
        #expect(try await setup.record() == UnplacedItems())
        #expect(try await setup.device.store.read { tx in try PurgedUnsentChanges.count(tx) } == 1)
    }

    // MARK: - Other accounts and damage

    @Test("An account that encrypts gets it back without sending its fields again")
    func encrypted() async throws {
        let setup = try Setup()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.device.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: EncryptedRestoreReplay.encryptionMarkerKey)
        }
        setup.server.restore(setup.server.backup(), generation: "generation-2")
        await setup.sync(exchanges: 1)
        #expect(try await setup.rows("open").isEmpty)
        for _ in 0..<2 { await setup.sync() }
        #expect(try await setup.device.store.task("open")?.projectID == "reno")
        #expect(setup.sent().isEmpty)
        #expect(try await setup.outbox().isEmpty)
    }

    @Test("A record that cannot be read stops the sync instead of sending anything")
    func damagedRecord() async throws {
        let setup = try Setup()
        setup.writeTask()
        await setup.sync(exchanges: 1)
        try await setup.device.store.write { tx in try tx.setSyncMetadata(Data("{".utf8), for: UnplacedItems.key) }
        setup.restoreEmpty()
        let requests = setup.server.requests.count
        let report = await setup.sync()
        #expect(report.outcome == .localStoreFailure)
        #expect(setup.server.requests.count == requests)
        #expect(setup.sent().isEmpty)
    }

    @Test("The record holds no content and outlives an answer that got lost")
    func lostAnswer() async throws {
        let setup = try Setup(sqlite: true)
        setup.writeTask()
        await setup.sync(exchanges: 1)
        setup.restoreEmpty()
        let stored = try await setup.device.store.read { tx in try tx.syncMetadata(UnplacedItems.key) }
        let text = String(decoding: try #require(stored), as: UTF8.self)
        #expect(!text.contains("Secret"))

        setup.server.update { $0.faults = [.crashAfterServer] }
        await setup.sync()
        #expect(try await setup.record().arriving == [.task("open")])
        #expect(try await setup.rows("open") == ["open"])

        await setup.sync()
        #expect(try await setup.record().protected == [.task("open")])
        #expect(try await setup.rows("open").isEmpty)
        #expect(setup.sent().isEmpty)
    }
}
