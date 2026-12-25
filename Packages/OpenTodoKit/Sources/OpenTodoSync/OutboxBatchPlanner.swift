import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Which outbox ops go into the next request, and how they look on the wire.
///
/// Rules (upstream docs/sync.md v1.15.0, "Exchange", client loop step 1, and "Limits";
/// docs/build-a-client.md, "Submit a batch"):
/// - "every queued op of one entity goes in one request, each request's ops in outbox
///   order, about 500 ops per request and never more than 1,000 ops or 2 MB";
/// - "An entity with more than 1,000 queued ops or 2 MB goes alone over several requests
///   within both limits";
/// - "1000 ops per request, 64 KB per value counted as the JSON value's UTF-8 bytes
///   (256 KB for a document field such as `task.notes_doc`), 4 MB per request body".
package enum OutboxBatchPlanner {
    package static let serverMaximumOps = 1_000
    /// The limits a text is checked against before it is written (``SyncValueSize``, audit 7),
    /// so a draft that passes is never left out here.
    package static let maximumValueBytes = SyncValueSize.maximumBytes
    package static let maximumDocumentValueBytes = SyncValueSize.maximumDocumentBytes
    /// Document fields ("a document field such as `task.notes_doc`").
    package static let documentFields: Set<String> = ["notes_doc"]

    /// The next batch, in outbox order: whole entities until `opLimit` ops or
    /// `byteLimit` estimated bytes, at least one entity (cut to the limits if it alone
    /// exceeds them), never more than the server's 1,000 ops.
    package static func nextBatch(_ ops: [PendingOp], limit opLimit: Int, byteLimit: Int = .max) -> [PendingOp] {
        let byEntity = Dictionary(grouping: ops, by: \.entity)
        var seen = Set<EntityRef>()
        let entities = ops.prefix(prefixLimit(opLimit)).map(\.entity).filter { seen.insert($0).inserted }
        return nextBatch(entities, limit: opLimit, byteLimit: byteLimit) { entity, visit in
            for op in byEntity[entity, default: []] {
                if !visit(op) { break }
            }
        }
    }

    /// An entity first appearing past this prefix cannot enter the batch. All preceding
    /// entities would have to be chosen, which already fills the count budget.
    private static func prefixLimit(_ opLimit: Int) -> Int {
        min(serverMaximumOps, max(1, opLimit))
    }

    /// The next batch of the store's outbox. Entities in `held` are left out: an earlier
    /// op of theirs waits for a release (``HeldOps``), and the order within an entity is kept.
    static func nextBatch(
        in tx: any LocalStoreTransaction, limit opLimit: Int, byteLimit: Int, excluding held: Set<EntityRef> = []
    ) throws -> [PendingOp] {
        guard let paging = tx as? any SendableOutboxPaging else {
            let ops = try tx.pendingOps(.sendable, limit: nil).filter { !held.contains($0.entity) }
            return nextBatch(ops, limit: opLimit, byteLimit: byteLimit)
        }
        // The prefix is counted in ops, so it grows by the ops left out.
        var waiting = 0
        for entity in held {
            try paging.visitSendableOps(of: entity) { _ in
                waiting += 1
                return true
            }
        }
        let entities = try paging.sendableEntities(prefixLimit: prefixLimit(opLimit) + waiting)
            .filter { !held.contains($0) }
        return try nextBatch(entities, limit: opLimit, byteLimit: byteLimit, visitOps: paging.visitSendableOps)
    }

    private static func nextBatch(
        _ entities: [EntityRef], limit opLimit: Int, byteLimit: Int,
        visitOps: (EntityRef, (PendingOp) -> Bool) throws -> Void
    ) rethrows -> [PendingOp] {
        let limit = prefixLimit(opLimit)
        var batch: [PendingOp] = []
        var bytes = 0
        for entity in entities {
            let first = batch.isEmpty
            let remainingCount = first ? serverMaximumOps : limit - batch.count
            var group: [PendingOp] = []
            var groupBytes = 0
            var fits = true
            try visitOps(entity) { op in
                let size = estimatedBytes(op)
                if group.count == remainingCount
                    || ((!first || !group.isEmpty) && bytes + groupBytes + size > byteLimit)
                {
                    fits = false
                    return false
                }
                group.append(op)
                groupBytes += size
                return true
            }
            // Only the first entity can span requests. Later entities must fit whole.
            if !first && !fits { break }
            batch += group
            bytes += groupBytes
            if !fits || batch.count >= limit || bytes >= byteLimit { break }
        }
        return batch.sorted { $0.sequence < $1.sequence }
    }

    /// The request bytes an op may take: its value grown by a third and 100 bytes (as
    /// the web app counts, room for encryption), plus the envelope.
    package static func estimatedBytes(_ op: PendingOp) -> Int {
        op.value.count + op.value.count / 3 + 100 + op.entity.id.utf8.count + op.field.utf8.count + 160
    }

    /// The wire form of `op`, or `nil` when the server would refuse the whole request
    /// for it (400 `invalid_op`): a malformed entity ID, a value that is not JSON, or a
    /// value over the size limit. `deviceID` replaces a device only the server may use
    /// (docs/sync.md, "Log generation": "A field last written by a device only the
    /// server may use … is sent with its stored `ts` and the device's own id").
    package static func wireOp(_ op: PendingOp, deviceID: String) -> SyncOp? {
        guard isWellFormedID(op.entity.id), !op.entity.kind.rawValue.isEmpty, !op.field.isEmpty else { return nil }
        let limit = documentFields.contains(op.field) ? maximumDocumentValueBytes : maximumValueBytes
        guard op.value.count <= limit, let value = try? JSONDecoder().decode(JSONValue.self, from: op.value) else {
            return nil
        }
        let device = isClientDevice(op.device) ? op.device : deviceID
        return SyncOp(
            id: op.id.rawValue, entity: op.entity.kind.rawValue, entityId: op.entity.id, field: op.field,
            value: value, ts: op.ts, device: device)
    }

    /// "`entityId` is 1 to 64 characters from ASCII letters, digits and
    /// `. _ : @ + = ~ -`" (docs/sync.md, "Operation").
    package static func isWellFormedID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count)
            && id.utf8.allSatisfy { byte in
                switch byte {
                case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                    UInt8(ascii: "0")...UInt8(ascii: "9"):
                    true
                default:
                    Array("._:@+=~-".utf8).contains(byte)
                }
            }
    }

    /// `false` for ids `/api/v1/sync` refuses from devices: "`server` and
    /// `server:<suffix>`, `agent:`, `caldav:`, `issues:`, `rule:`, `calsync:`, `public:`,
    /// `page:`", and for empty or over-long ones ("non-empty and at most 64 bytes")
    /// (docs/sync.md, "Device ids").
    package static func isClientDevice(_ device: String) -> Bool {
        guard (1...64).contains(device.utf8.count), device != "server" else { return false }
        let reserved = ["server:", "agent:", "caldav:", "issues:", "rule:", "calsync:", "public:", "page:"]
        return !reserved.contains { device.hasPrefix($0) }
    }
}

/// Values the engine keeps beside the checkpoint (`sync_meta`), written in the same
/// transaction as the cursor.
struct SyncMetadata: Hashable, Sendable {
    /// "`backfillAck` echoes the `backfillSeq` of the last replay page the device
    /// applied" (docs/sync.md, "Exchange").
    var backfillAck: Int64 = 0
    /// `true` once a pull answered `hasMore: false` since the last copy from cursor 0;
    /// until then requests carry `latest_docs` ("the web app sends it from cursor 0 until a
    /// page answers `hasMore: false`, and keeps doing so across reloads until then (a
    /// restore's re-seed starts a new first copy)", docs/sync.md, "First copy").
    var firstCopyComplete = false
    /// The project IDs the last `memberships` listed; `nil` before any was seen.
    var sharedProjects: Set<String>?
    /// The answer stored last: every one gets a new ID here. That tells a run whether another one stored
    /// an answer while its request was out, also when the cursor stayed (``ExchangePlan/overtaken(by:in:)``).
    /// `nil` before any, and in a store that only versions without it wrote.
    var lastAnswer: UUID?

    private enum Key {
        static let backfillAck = "backfill_ack"
        static let firstCopyComplete = "first_copy_complete"
        static let sharedProjects = "shared_projects"
        static let lastAnswer = "last_answer"
    }

    static func read(_ tx: any LocalStoreTransaction) throws -> SyncMetadata {
        var metadata = SyncMetadata()
        if let data = try tx.syncMetadata(Key.backfillAck) {
            metadata.backfillAck = (try? JSONDecoder().decode(Int64.self, from: data)) ?? 0
        }
        if let data = try tx.syncMetadata(Key.firstCopyComplete) {
            metadata.firstCopyComplete = (try? JSONDecoder().decode(Bool.self, from: data)) ?? false
        }
        if let data = try tx.syncMetadata(Key.sharedProjects) {
            metadata.sharedProjects = (try? JSONDecoder().decode([String].self, from: data)).map(Set.init)
        }
        if let data = try tx.syncMetadata(Key.lastAnswer) {
            metadata.lastAnswer = try? JSONDecoder().decode(UUID.self, from: data)
        }
        return metadata
    }

    func write(_ tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(JSONCoding.encode(backfillAck), for: Key.backfillAck)
        try tx.setSyncMetadata(JSONCoding.encode(firstCopyComplete), for: Key.firstCopyComplete)
        try tx.setSyncMetadata(sharedProjects.map { JSONCoding.encode($0.sorted()) }, for: Key.sharedProjects)
        try tx.setSyncMetadata(lastAnswer.map { JSONCoding.encode($0) }, for: Key.lastAnswer)
    }
}
