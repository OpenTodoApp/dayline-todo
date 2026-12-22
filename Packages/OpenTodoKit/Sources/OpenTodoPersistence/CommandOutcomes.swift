import Foundation
import OpenTodoModel

// Per-command sync state (issue #75). Acknowledged ops leave the outbox, so once a
// command's ops are gone the outbox alone cannot tell "confirmed" from "purged" or
// "never performed". The store therefore records each command's outcome in the same
// transaction that removes or refuses its ops, in `sync_meta` (no migration).

/// What became of a command whose ops can no longer show it.
public enum CommandOutcome: Hashable, Sendable, Codable {
    /// The server acknowledged every op of the command.
    case confirmed
    /// The server refused an op of the command for good. Never replaced by
    /// ``confirmed``: the command as a whole was not stored as made.
    case rejected(reason: String)
    /// The command was undone before any op was sent; its ops were dropped.
    case cancelled
    /// The command produced no op: there was nothing for the server to store.
    case nothingToSend
}

/// One command as the store sees it: its ops still in the outbox, and its recorded
/// outcome.
public struct CommandRecord: Hashable, Sendable {
    /// The command's ops in outbox order.
    public var ops: [PendingOp]
    /// The recorded outcome, if any.
    public var outcome: CommandOutcome?

    public init(ops: [PendingOp] = [], outcome: CommandOutcome? = nil) {
        self.ops = ops
        self.outcome = outcome
    }

    /// The command's state (see ``CommandSyncState`` for the combination rule), or
    /// ``CommandSyncState/unknown`` when the store holds neither ops nor an outcome.
    public var syncState: CommandSyncState {
        if case let .rejected(reason)? = outcome { return .rejected(reason: reason) }
        guard !ops.isEmpty else {
            switch outcome {
            case .confirmed?, .nothingToSend?: return .confirmed
            case .cancelled?: return .cancelled
            case .rejected?, nil: return .unknown
            }
        }
        var failure: AppError?
        var refusal: String?
        var sent = false
        for op in ops {
            switch op.status {
            case let .rejected(reason): refusal = reason
            case let .failed(error): failure = error
            case .pending: break
            }
            if op.attempts > 0 { sent = true }
        }
        if let refusal { return .rejected(reason: refusal) }
        if let failure { return .failed(failure) }
        return sent ? .sent : .pending
    }
}

/// The recorded outcomes, kept under one `sync_meta` key as a JSON list, newest last,
/// at most ``limit`` entries (enough for every command a Watch or a UI could still
/// ask about).
struct CommandOutcomeLog: Codable, Hashable, Sendable {
    static let key = "command_outcomes"
    static let limit = 1_000

    struct Entry: Codable, Hashable, Sendable {
        var command: CommandID
        var outcome: CommandOutcome
    }

    var entries: [Entry] = []

    static func read(_ tx: any LocalStoreTransaction) throws -> CommandOutcomeLog {
        try decode(tx.syncMetadata(key))
    }

    static func decode(_ data: Data?) throws -> CommandOutcomeLog {
        guard let data else { return CommandOutcomeLog() }
        do {
            return try JSONDecoder().decode(CommandOutcomeLog.self, from: data)
        } catch {
            throw LocalStoreError.corruptValue("sync_meta.\(key)")
        }
    }

    func write(_ tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(JSONEncoder().encode(self), for: Self.key)
    }

    func outcome(of command: CommandID) -> CommandOutcome? {
        entries.last { $0.command == command }?.outcome
    }

    /// Records `outcome`, except that a refusal is never replaced by a confirmation.
    mutating func record(_ outcome: CommandOutcome, for command: CommandID) {
        if case .rejected? = self.outcome(of: command), outcome == .confirmed { return }
        entries.removeAll { $0.command == command }
        entries.append(Entry(command: command, outcome: outcome))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }
}

/// A Watch receipt lives in the account database as long as that account exists.
/// Its final outcome outlives the bounded history for ordinary phone commands.
struct WatchCommandReceipt: Codable, Sendable {
    var outcome: CommandOutcome?

    static func key(_ id: CommandID) -> String { "watch_command." + id.rawValue }

    static func decode(_ data: Data?) throws -> Self? {
        try data.map { try JSONDecoder().decode(Self.self, from: $0) }
    }
}

extension LocalStoreTransaction {
    public func hasWatchCommandReceipt(_ id: CommandID) throws -> Bool {
        try syncMetadata(WatchCommandReceipt.key(id)) != nil
    }

    public func saveWatchCommandReceipt(_ id: CommandID, outcome: CommandOutcome? = nil) throws {
        let receipt = WatchCommandReceipt(outcome: outcome)
        try setSyncMetadata(JSONEncoder().encode(receipt), for: WatchCommandReceipt.key(id))
        try checkpoint(.watchReceiptWritten)
    }

    /// The command's ops and recorded outcome, as seen in this transaction.
    public func commandRecord(_ id: CommandID) throws -> CommandRecord {
        let receipt = try WatchCommandReceipt.decode(syncMetadata(WatchCommandReceipt.key(id)))
        return CommandRecord(
            ops: try pendingOps(.command(id), limit: nil),
            outcome: try receipt?.outcome ?? CommandOutcomeLog.read(self).outcome(of: id))
    }

    /// A later edit superseded an untransmittable text. Do not mark the earlier
    /// command as confirmed or cancel any other fields still waiting to sync.
    package func cancelIfEmpty(_ commands: Set<CommandID>) throws {
        let empty = try commands.filter { try pendingOps(.command($0), limit: 1).isEmpty }
        try recordOutcomes(empty.map { ($0, .cancelled) })
    }

    /// Records outcomes in one read and write of the log.
    func recordOutcomes(_ outcomes: [(CommandID, CommandOutcome)]) throws {
        guard !outcomes.isEmpty else { return }
        var log = try CommandOutcomeLog.read(self)
        for (command, outcome) in outcomes {
            log.record(outcome, for: command)
            if let receipt = try WatchCommandReceipt.decode(syncMetadata(WatchCommandReceipt.key(command))) {
                if case .rejected? = receipt.outcome, outcome == .confirmed { continue }
                try saveWatchCommandReceipt(command, outcome: outcome)
            }
        }
        try log.write(self)
    }
}
