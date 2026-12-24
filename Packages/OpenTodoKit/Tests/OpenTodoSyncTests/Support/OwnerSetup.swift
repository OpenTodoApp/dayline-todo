import Foundation
import OpenTodoAPI
import OpenTodoModel

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// The device of `account-a`, which owns the project `reno` and shares it with `account-b`
/// (issue #81). ``backup`` is from before the sharing. After it came: the sharing, a task and a
/// comment of the other account, and a new title and a task of this device. Synthetic data only.
struct OwnerSetup {
    /// The answer that lists `reno` as this account's shared project.
    static func membership(
        _ project: String = "reno", role: String = "owner", owner: String = "account-a"
    ) -> JSONValue {
        .object([
            "projectId": .string(project), "role": .string(role), "ownerId": .string(owner),
            "members": .array(
                ["account-a", "account-b"].map { id in
                    .object(["userId": .string(id), "role": .string(id == owner ? "owner" : "editor")])
                }),
        ])
    }

    /// When this device trashed `old`, in milliseconds.
    static let trashedAt: Int64 = 1_773_223_200_000
    /// Everything that is in `reno` before a restore.
    static let contents: Set<String> = [
        "reno", "open", "child", "old", "new", "theirs", "phase", "remark", "their-remark", "paper",
    ]

    var server = FakeSyncServer()
    var device: Device
    var backup = FakeSyncServer.State()
    /// Whether the engines can read the members and history routes.
    var asks = true

    /// - Parameters:
    ///   - isShared: whether the sharing and what came after it happen here.
    ///   - asks: whether this device reads what a proof needs.
    init(sqlite: Bool = false, isShared: Bool = true, asks: Bool = true) async throws {
        device = try sqlite ? Device(sqlite: "opentodo-apple:device-a") : Device("opentodo-apple:device-a")
        self.asks = asks
        server.update { $0.membershipObjects = [] }
        server.write("project", "home", "name", .string("Home"), ts: 2)
        server.write("project", "reno", "name", .string("Plan"), ts: 2)
        server.write("project", "reno", "created_at", .number(1_773_000_000_000), ts: 2)
        for (task, project) in [("chore", "home"), ("open", "reno"), ("old", "reno")] {
            server.write("task", task, "title", .string("Step \(task)"), ts: 3)
            server.write("task", task, "project_id", .string(project), ts: 3)
        }
        server.write("task", "child", "title", .string("Substep"), ts: 3)
        server.write("task", "child", "parent_id", .string("open"), ts: 3)
        server.write("section", "phase", "name", .string("Phase"), ts: 3)
        server.write("section", "phase", "project_id", .string("reno"), ts: 3)
        server.write("note", "paper", "title", .string("Paper"), ts: 3)
        server.write("note", "paper", "project_id", .string("reno"), ts: 3)
        server.write("comment", "remark", "body", .string("Remark"), ts: 3)
        server.write("comment", "remark", "task_id", .string("open"), ts: 3)
        await sync()
        // Only this device ever had this change: no pull brings it back.
        try await device.edit("old", .deletedAt, JSONCoding.encode(Self.trashedAt))
        await sync()
        backup = server.backup()
        guard isShared else { return }

        server.update { $0.membershipObjects = [Self.membership()] }
        server.write("task", "theirs", "title", .string("Step of the other"), ts: 50, device: "device-of-b")
        server.write("task", "theirs", "project_id", .string("reno"), ts: 50, device: "device-of-b")
        server.write("comment", "their-remark", "body", .string("Their remark"), ts: 50, device: "device-of-b")
        server.write("comment", "their-remark", "task_id", .string("open"), ts: 50, device: "device-of-b")
        await sync()
        try await device.edit("open", .title, JSONCoding.encode("Step open, revised"))
        try await device.createTask("new", title: "Step new", projectID: "reno")
        await sync()
    }

    /// The same device and server, whose engines read the two routes or not.
    init(copying other: OwnerSetup, asks: Bool) {
        self = other
        self.asks = asks
    }

    /// The server comes back with ``backup``, which lists no shared projects unless told.
    func restore(_ generation: String = "generation-2", memberships: [JSONValue]? = []) {
        server.restore(backup, generation: generation)
        server.update { $0.membershipObjects = memberships }
    }

    /// A whole run of a new engine, as after a relaunch.
    @discardableResult
    func sync(exchanges: Int = 10_000) async -> SyncRunReport {
        var configuration = SyncEngineConfiguration.tests
        configuration.maximumExchangesPerRun = exchanges
        return await sync(ownership: asks ? server : nil, configuration: configuration)
    }

    @discardableResult
    func sync(
        ownership: (any ProjectOwnershipSource)?, configuration: SyncEngineConfiguration = .tests
    ) async -> SyncRunReport {
        await device.engine(server, ownership: ownership, configuration: configuration).sync()
    }

    // MARK: - What there is

    func notice() async throws -> RestoreAccessNotice? {
        try await device.store.read { tx in try RestoreAccessLoss.notice(tx) }
    }

    func restored() async throws -> RestoredProjects {
        try await device.store.read { tx in try RestoredProjects.read(tx) }
    }

    func anchors() async throws -> ProjectAnchors? {
        try await device.store.read { tx in try ProjectAnchors.read(tx) }
    }

    func metadata(_ key: String) async throws -> Data? {
        try await device.store.read { tx in try tx.syncMetadata(key) }
    }

    /// The IDs in every register, row and queued change of the store, reduced to `ids`.
    func present(_ ids: Set<String> = contents) async throws -> Set<String> {
        try await device.store.read { tx in
            var found = Set(try tx.fieldRegisters().map(\.entity.id) + tx.pendingOps(.all, limit: nil).map(\.entity.id))
            for id in ids {
                let isRow =
                    try tx.project(ProjectID(id)) != nil || tx.task(TaskID(id)) != nil
                    || tx.section(SectionID(id)) != nil || tx.comment(CommentID(id)) != nil
                if isRow { found.insert(id) }
            }
            return found.intersection(ids)
        }
    }

    /// Every op the server got after its first `requests` requests.
    func sent(after requests: Int = 0) -> [SyncOp] {
        server.requests.dropFirst(requests).flatMap(\.ops)
    }

    /// The IDs of ``contents`` that these ops are about or name.
    func mentioned(after requests: Int) -> Set<String> {
        let named = sent(after: requests).flatMap { op -> [String] in
            guard case let .string(value) = op.value else { return [op.entityId] }
            return [op.entityId, value]
        }
        return Set(named).intersection(Self.contents)
    }

    func outbox() async throws -> [PendingOp] {
        try await device.store.pendingOps(.all, limit: nil)
    }
}
