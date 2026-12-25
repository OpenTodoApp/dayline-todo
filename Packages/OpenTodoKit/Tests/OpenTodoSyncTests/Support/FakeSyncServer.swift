import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization

@testable import OpenTodoSync

/// An in-memory OpenTodo sync server, written from the documented behaviour of
/// `POST /api/v1/sync` (upstream docs/sync.md v1.15.0; no upstream code or test data):
///
/// - ops are deduplicated by op ID ("A resent op is counted in `duplicates`");
/// - each field is a last-writer-wins register with the winner rule
///   `op.ts > cur.ts || (op.ts == cur.ts && op.device > cur.device)`;
/// - every stored op gets the next `seq`; a pull returns the ops after the request's
///   cursor that another device wrote, at most ``State/pageSize`` per answer, with
///   `hasMore` when more are waiting, and `cursor` the last `seq` it looked at;
/// - a refused op is listed in `rejected`, and the answer carries the server's winning
///   op of the refused field ("the device drops its local change and shows the server's
///   value");
/// - with the `clock_skew` feature an op too far ahead of `serverTime` is refused with
///   `clock_skew` instead of being clamped;
/// - purge markers travel in `purged` once their `seq` is passed, and late ops for a
///   purged entity are dropped and counted as duplicates ("Late ops are discarded");
/// - `generation` changes when the server is restored from a backup.
///
/// Faults are queued per request (``Fault``).
final class FakeSyncServer: SyncTransport {
    struct Key: Hashable, Sendable, Comparable {
        var entity: String
        var entityId: String
        var field: String

        static func < (a: Key, b: Key) -> Bool {
            (a.entity, a.entityId, a.field) < (b.entity, b.entityId, b.field)
        }
    }

    struct Register: Hashable, Sendable {
        var opID: String
        var value: JSONValue
        var ts: Int64
        var device: String
    }

    enum LogEntry: Sendable {
        case op(SyncOp)
        case purge(seq: Int64, entity: String, entityId: String)

        var seq: Int64 {
            switch self {
            case let .op(op): op.seq ?? 0
            case let .purge(seq, _, _): seq
            }
        }
    }

    enum Fault: Sendable {
        /// The request goes through: the fault after it is for a later one.
        case none
        /// Nothing reaches the server.
        case offline
        /// The device "crashes" after planning, before the request leaves.
        case crashBeforeServer
        /// Applied on the server; the answer is lost (timeout).
        case lostResponse
        /// Applied on the server; the device "crashes" before it reads the answer.
        case crashAfterServer
        /// The whole request is refused.
        case refusal(OpenTodoRefusal)
        /// Nothing reaches the server: the transport classifies the answer as this failure
        /// (a challenge, an HTML or proxy page, Access).
        case failure(AppError)
    }

    struct State {
        var registers: [Key: Register] = [:]
        var log: [LogEntry] = []
        var seq: Int64 = 0
        var seenOpIDs: Set<String> = []
        /// Ops stored (not duplicates, not refused), across all requests.
        var applied = 0
        var duplicates = 0
        var requests: [SyncRequest] = []
        var pageSize = 1_000
        var serverTime: Int64 = 1_773_223_200_000
        var generation = "generation-1"
        /// The reason to refuse an op with, or `nil` to take it.
        var refuse: @Sendable (SyncOp) -> String? = { _ in nil }
        /// With `clock_skew` requested: ops more than this far ahead of `serverTime` are
        /// refused with `clock_skew`. `nil`: never.
        var maximumAhead: Int64?
        /// Shared projects listed in `memberships`; `nil` leaves the key out.
        var memberships: [String]?
        /// Whole `memberships` entries as JSON objects (issue #159); when set, they are sent
        /// instead of ``memberships``.
        var membershipObjects: [JSONValue]?
        /// The account's workspaces as JSON objects; `nil` leaves the key out (issue #196).
        var workspaces: [JSONValue]?
        var backfillSeq: Int64?
        var faults: [Fault] = []
        /// Purged entities, as `entity/id`.
        var purged: Set<String> = []
        /// The account that asks: the owner of every project not listed as shared.
        var account = "account-a"
        /// Answers of the members route to give instead of the server's own.
        var members: [String: ProjectMembersAnswer] = [:]
        var historyPageSize = 200
        /// Thrown by the next requests of the two routes, one each; `nil` answers.
        var readFaults: [(any Error)?] = []
        /// The requests of the two routes, as `members reno` and `history reno before 5`.
        var reads: [String] = []
        /// How many of ``requests`` had come when each of ``reads`` did.
        var requestsBeforeRead: [Int] = []
    }

    let state = Mutex(State())

    func update(_ change: (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    var requests: [SyncRequest] { state.withLock { $0.requests } }
    var applied: Int { state.withLock { $0.applied } }
    var latestSeq: Int64 { state.withLock { $0.seq } }

    /// The stored values of one entity, by field.
    func values(_ entity: String, _ id: String) -> [String: JSONValue] {
        state.withLock { state in
            var values: [String: JSONValue] = [:]
            for (key, register) in state.registers where key.entity == entity && key.entityId == id {
                values[key.field] = register.value
            }
            return values
        }
    }

    /// Every stored register, as `(key, value, ts, device)` sorted by key.
    var registers: [(Key, Register)] {
        state.withLock { $0.registers.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
    }

    /// IDs of the entities of `kind` the server has registers for.
    func ids(_ kind: String) -> Set<String> {
        state.withLock { Set($0.registers.keys.filter { $0.entity == kind }.map(\.entityId)) }
    }

    /// Stores an op as another device would send it.
    @discardableResult
    func write(
        _ entity: String, _ id: String, _ field: String, _ value: JSONValue, ts: Int64,
        device: String = "web-device", actor: String? = nil
    ) -> String {
        let op = SyncOp(
            id: UUID().uuidString.lowercased(), entity: entity, entityId: id, field: field, value: value, ts: ts,
            device: device, actor: actor)
        state.withLock { state in
            state.seenOpIDs.insert(op.id)
            Self.store(op, in: &state)
        }
        return op.id
    }

    /// Purges an entity: removes its registers and logs a purge marker. With
    /// `withTaskMarkers`, purging a project also logs a marker for each of its tasks.
    func purge(_ entity: String, _ id: String, withTaskMarkers: Bool = false) {
        state.withLock { state in
            var targets = [(entity, id)]
            if entity == "project" {
                let tasks = state.registers.filter {
                    $0.key.entity == "task" && $0.key.field == "project_id" && $0.value.value == .string(id)
                }.map(\.key.entityId)
                for task in Set(tasks).sorted() {
                    state.registers = state.registers.filter { !($0.key.entity == "task" && $0.key.entityId == task) }
                    if withTaskMarkers { targets.append(("task", task)) }
                }
            }
            for (entity, id) in targets {
                state.registers = state.registers.filter { !($0.key.entity == entity && $0.key.entityId == id) }
                state.seq += 1
                state.log.append(.purge(seq: state.seq, entity: entity, entityId: id))
                state.purged.insert("\(entity)/\(id)")
            }
        }
    }

    /// The server's data, to restore later (``restore(_:generation:)``).
    func backup() -> State { state.withLock { $0 } }

    /// Restores `backup` under a new generation; faults, settings and the request log are kept.
    func restore(_ backup: State, generation: String) {
        state.withLock { state in
            state.registers = backup.registers
            state.log = backup.log
            state.seq = backup.seq
            state.seenOpIDs = backup.seenOpIDs
            state.purged = backup.purged
            state.generation = generation
        }
    }

    var reads: [String] { state.withLock { $0.reads } }

    /// The ID of the operation that holds a field's value.
    func opID(_ entity: String, _ id: String, _ field: String) -> String? {
        state.withLock { $0.registers[Key(entity: entity, entityId: id, field: field)]?.opID }
    }

    // MARK: - SyncTransport

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        await Task.yield()
        let fault = state.withLock { $0.faults.isEmpty ? nil : $0.faults.removeFirst() }
        switch fault {
        case .offline?: throw AppError.offline
        case .crashBeforeServer?: throw CancellationError()
        case let .refusal(refusal)?: throw refusal
        case let .failure(error)?: throw error
        default: break
        }
        let body = state.withLock { Self.answer(request, state: &$0) }
        await Task.yield()
        switch fault {
        case .lostResponse?: throw AppError.timeout(cfRay: nil)
        case .crashAfterServer?: throw CancellationError()
        default: break
        }
        return try JSONDecoder().decode(SyncResponse.self, from: body)
    }

    private struct WireResponse: Encodable {
        struct Rejection: Encodable {
            var id: String
            var reason: String
            var serverTime: Int64?
        }

        struct Purge: Encodable {
            var entity: String
            var entityId: String
        }

        var applied: Int
        var duplicates: Int
        var ops: [SyncOp]
        var cursor: Int64
        var hasMore: Bool
        var serverTime: Int64
        var generation: String
        var rejected: [Rejection]
        var purged: [Purge]
        var memberships: [JSONValue]?
        var workspaces: [JSONValue]?
        var backfillSeq: Int64?
    }

    private static func answer(_ request: SyncRequest, state: inout State) -> Data {
        state.requests.append(request)
        let features = Set(request.features ?? [])
        var applied = 0
        var duplicates = 0
        var rejected: [WireResponse.Rejection] = []
        var refusedKeys: [Key] = []
        for op in request.ops {
            if state.seenOpIDs.contains(op.id) || state.purged.contains("\(op.entity)/\(op.entityId)") {
                duplicates += 1
                continue
            }
            if let limit = state.maximumAhead, features.contains("clock_skew"), op.ts > state.serverTime + limit {
                rejected.append(.init(id: op.id, reason: "clock_skew", serverTime: state.serverTime))
                continue
            }
            if let reason = state.refuse(op) {
                rejected.append(.init(id: op.id, reason: reason))
                refusedKeys.append(Key(entity: op.entity, entityId: op.entityId, field: op.field))
                continue
            }
            state.seenOpIDs.insert(op.id)
            applied += 1
            store(op, in: &state)
        }
        state.applied += applied
        state.duplicates += duplicates

        // Pull: entries after the cursor, without the requesting device's own ops.
        var ops: [SyncOp] = []
        var purged: [WireResponse.Purge] = []
        var cursor = min(request.cursor, state.seq)
        var hasMore = false
        for entry in state.log where entry.seq > request.cursor {
            if ops.count + purged.count >= state.pageSize {
                hasMore = true
                break
            }
            cursor = entry.seq
            switch entry {
            case let .op(op) where op.device != request.device: ops.append(op)
            case .op: continue
            case let .purge(_, entity, entityId): purged.append(.init(entity: entity, entityId: entityId))
            }
        }
        if !hasMore { cursor = max(cursor, state.seq) }

        // The server's value of every refused field.
        let pulledIDs = Set(ops.map(\.id))
        for key in refusedKeys {
            guard let register = state.registers[key], !pulledIDs.contains(register.opID) else { continue }
            ops.append(
                SyncOp(
                    id: register.opID, entity: key.entity, entityId: key.entityId, field: key.field,
                    value: register.value, ts: register.ts, device: register.device))
        }

        let response = WireResponse(
            applied: applied, duplicates: duplicates, ops: ops, cursor: cursor, hasMore: hasMore,
            serverTime: state.serverTime, generation: state.generation, rejected: rejected, purged: purged,
            memberships: state.membershipObjects
                ?? state.memberships?.map { .object(["projectId": .string($0), "role": .string("editor")]) },
            workspaces: state.workspaces, backfillSeq: state.backfillSeq)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(response)) ?? Data()
    }

    /// Applies `op` with the winner rule; a winner is logged with the next `seq`.
    private static func store(_ op: SyncOp, in state: inout State) {
        let key = Key(entity: op.entity, entityId: op.entityId, field: op.field)
        if let current = state.registers[key],
            !(op.ts > current.ts || (op.ts == current.ts && op.device > current.device))
        {
            return
        }
        state.registers[key] = Register(opID: op.id, value: op.value, ts: op.ts, device: op.device)
        state.seq += 1
        var logged = op
        logged.seq = state.seq
        state.log.append(.op(logged))
    }
}

/// `GET /projects/{id}/members` and `/history` (upstream docs/api.md v1.18.0): a project that
/// exists and is not listed as shared is the asking account's own; one it cannot see is a 404.
extension FakeSyncServer: ProjectOwnershipSource {
    func members(of project: ProjectID) async throws -> ProjectMembersAnswer {
        try read("members \(project.rawValue)") { state in
            try Self.requireVisible(project, in: state)
            return state.members[project.rawValue]
                ?? ProjectMembersAnswer(
                    projectId: project.rawValue, role: "owner", ownerId: state.account,
                    members: [.init(userId: state.account, role: "owner")])
        }
    }

    func history(of project: ProjectID, before: Int64?) async throws -> ProjectHistoryPage {
        try read("history \(project.rawValue)" + (before.map { " before \($0)" } ?? "")) { state in
            try Self.requireVisible(project, in: state)
            let ops = state.log.compactMap { entry -> SyncOp? in
                guard case let .op(op) = entry, op.entity == "project", op.entityId == project.rawValue,
                    op.ts < before ?? .max
                else { return nil }
                return op
            }
            let times = Set(ops.map(\.ts)).sorted().suffix(state.historyPageSize)
            let page = ops.filter { times.contains($0.ts) }
            return ProjectHistoryPage(
                id: project.rawValue, creationOps: page.filter { $0.field == "created_at" }.map(\.id),
                before: page.count < ops.count ? times.first : nil)
        }
    }

    private func read<Answer>(_ name: String, _ answer: (State) throws -> Answer) throws -> Answer {
        try state.withLock { state in
            state.reads.append(name)
            state.requestsBeforeRead.append(state.requests.count)
            if !state.readFaults.isEmpty, let fault = state.readFaults.removeFirst() { throw fault }
            return try answer(state)
        }
    }

    private static func requireVisible(_ project: ProjectID, in state: State) throws {
        let exists = state.registers.contains { $0.key.entity == "project" && $0.key.entityId == project.rawValue }
        guard exists else { throw OpenTodoRefusal.notFound }
    }
}

extension OpenTodoRefusal {
    /// What the server answers for a project the account cannot see.
    static var notFound: OpenTodoRefusal {
        OpenTodoRefusal(statusCode: 404, code: .notFound, message: "not found")
    }
}
