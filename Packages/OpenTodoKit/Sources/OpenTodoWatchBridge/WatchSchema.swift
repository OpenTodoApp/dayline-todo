import Foundation
import OpenTodoModel

/// The version of the Watch message schema.
///
/// iPhone and Watch apps ship separately (TestFlight, App Store review, a Watch that
/// updates later), so each side must recognise a peer that speaks another schema
/// instead of misreading it.
///
/// Rules:
/// - Every message carries the sender's version in its ``WatchEnvelope``, readable
///   without decoding the body.
/// - A receiver uses a message only if the version is ``version``. Anything else is
///   reported as ``WatchInbound/incompatible(peerVersion:)`` and not used: no command is
///   performed, no ack is sent, no snapshot replaces the current one. Commands stay
///   queued on the Watch ("Saved on Watch") until both apps are updated.
/// - Additive changes (a new optional field) keep the version: unknown keys are
///   ignored and missing optional fields decode as `nil`. So does a new message kind
///   that works when the peer ignores it: an unknown kind is ``WatchInbound/malformed``
///   there, which changes nothing (``WatchEnvelope/Kind/snapshotRequest``). Anything else (a renamed or
///   removed field, a new required field, a new enum case an older peer would reject,
///   a changed meaning) bumps it.
public enum WatchSchema {
    /// The schema this build speaks.
    public static let version = 2

    static let maximumBodyBytes = 512 * 1_024
    /// The most bytes of a snapshot body the iPhone sends (issue #405): well below what
    /// the receiver accepts (``maximumBodyBytes``), and enough for a full snapshot of
    /// titles at ``maximumTitleBytes``. ``WatchEnvelope/snapshot(_:)`` cuts a snapshot down
    /// to it.
    static let maximumSnapshotBodyBytes = 60 * 1_024
    static let maximumCommandBodyBytes = 60 * 1_024
    static let maximumCommandCount = 8
    static let maximumIdentifierBytes = 128
    static let maximumTitleBytes = 768

    static func permitsTitle(_ title: String) -> Bool {
        title.utf8.count <= maximumTitleBytes
    }
}

/// One Watch message on the wire: the schema version, what kind of message it is, and
/// the JSON body (``WatchMessageCoder``).
///
/// WatchConnectivity carries property-list dictionaries; ``dictionary`` and
/// ``init(dictionary:)`` convert. Decode the dictionary right where WatchConnectivity
/// hands it over: the envelope is `Sendable`, the dictionary is not.
public struct WatchEnvelope: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, CaseIterable {
        /// A ``TodaySnapshot`` (iPhone → Watch).
        case snapshot
        /// A ``WatchCommandBatch`` (Watch → iPhone).
        case commands
        /// An ``Ack`` (iPhone → Watch).
        case ack
        /// A ``WatchSnapshotRequest`` (Watch → iPhone).
        case snapshotRequest
    }

    /// The sender's ``WatchSchema/version``.
    public var schemaVersion: Int
    /// The raw kind, kept as text so that a kind from a newer peer can still be told apart.
    public var kind: String
    /// The message as JSON.
    public var body: Data
    /// The command IDs the message is about (commands and acks), so the sender can find
    /// its own queued transfers without decoding them.
    public var commandIDs: [CommandID]

    public init(schemaVersion: Int = WatchSchema.version, kind: Kind, body: Data, commandIDs: [CommandID] = []) {
        self.schemaVersion = schemaVersion
        self.kind = kind.rawValue
        self.body = body
        self.commandIDs = commandIDs
    }

    /// A message that is not one of ``Kind``: the live ones of an encrypted account
    /// (``protected(_:)``), which ``decode()`` never reads.
    init(rawKind: String, body: Data) {
        schemaVersion = WatchSchema.version
        kind = rawKind
        self.body = body
        commandIDs = []
    }

    /// A snapshot within the sender's byte budget (``WatchSchema/maximumSnapshotBodyBytes``,
    /// issue #405), so the Watch never gets one it would reject as too large. Titles longer
    /// than ``WatchSchema/maximumTitleBytes`` are shortened; if the body is still too
    /// large, rows are left out: first those of the lists next to Today (which have a budget of
    /// their own, ``WatchLists/maximumBytes``), then those of the days ahead, from the last day back
    /// (``TodaySnapshot/coveredThrough`` then says how far it still reaches), then from the end of the open ones (they then count as "more on
    /// iPhone": ``TodaySnapshot/totalCount`` stays), then the oldest completed ones. The
    /// total count, the applied command IDs, the account and the day start are never cut.
    public static func snapshot(_ snapshot: TodaySnapshot) throws -> WatchEnvelope {
        WatchEnvelope(kind: .snapshot, body: try snapshot.withTitlesWithinWireLimit().bodyWithinWireLimit())
    }

    public static func commands(_ commands: [WatchCommand]) throws -> WatchEnvelope {
        guard commands.count <= WatchSchema.maximumCommandCount, commands.allSatisfy(\.fitsWireLimits) else {
            throw EncodingError.invalidValue(commands.count, .init(codingPath: [], debugDescription: "Watch command limits"))
        }
        let body = try WatchMessageCoder.encode(WatchCommandBatch(commands))
        guard body.count <= WatchSchema.maximumCommandBodyBytes else {
            throw EncodingError.invalidValue(body.count, .init(codingPath: [], debugDescription: "Watch body limit"))
        }
        return WatchEnvelope(kind: .commands, body: body, commandIDs: commands.map(\.id))
    }

    public static func ack(_ ack: Ack) throws -> WatchEnvelope {
        WatchEnvelope(kind: .ack, body: try WatchMessageCoder.encode(ack), commandIDs: [ack.id])
    }

    public static func snapshotRequest(_ request: WatchSnapshotRequest) throws -> WatchEnvelope {
        WatchEnvelope(kind: .snapshotRequest, body: try WatchMessageCoder.encode(request))
    }

    /// The known kind, or `nil` for a kind this build does not know.
    public var knownKind: Kind? { Kind(rawValue: kind) }

    // MARK: Property-list form

    /// Dictionary keys. Short, because application context and user info count bytes.
    enum Key {
        static let schemaVersion = "otv"
        static let kind = "otk"
        static let body = "otb"
        static let commandIDs = "oti"
    }

    /// The property-list dictionary for WatchConnectivity (only `Int`, `String`,
    /// `Data` and `[String]` values).
    public var dictionary: [String: Any] {
        [
            Key.schemaVersion: schemaVersion,
            Key.kind: kind,
            Key.body: body,
            Key.commandIDs: commandIDs.map(\.rawValue),
        ]
    }

    /// Reads a dictionary from WatchConnectivity; `nil` when it is not a Watch message
    /// of this app at all (no version, kind or body).
    public init?(dictionary: [String: Any]) {
        guard let version = Self.integer(dictionary[Key.schemaVersion]),
            let kind = dictionary[Key.kind] as? String,
            let body = dictionary[Key.body] as? Data, body.count <= WatchSchema.maximumBodyBytes,
            kind.utf8.count <= WatchSchema.maximumIdentifierBytes
        else { return nil }
        if version == WatchSchema.version, kind == Kind.commands.rawValue,
            body.count > WatchSchema.maximumCommandBodyBytes
        { return nil }
        let ids = (dictionary[Key.commandIDs] as? [String]) ?? []
        // Metadata from older versions is only used to recognize transfers, never to apply commands.
        guard version != WatchSchema.version || ids.count <= WatchSchema.maximumCommandCount else { return nil }
        self.schemaVersion = version
        self.kind = kind
        self.body = body
        self.commandIDs = ids.prefix(WatchSchema.maximumCommandCount)
            .filter { $0.utf8.count <= WatchSchema.maximumIdentifierBytes }.map(CommandID.init(rawValue:))
    }

    /// `Int` from a property-list value, which may arrive as another integer type or
    /// an `NSNumber`.
    private static func integer(_ value: Any?) -> Int? {
        switch value {
        case let value as Int: value
        case let value as Int64: Int(exactly: value)
        case let value as NSNumber: value.intValue
        default: nil
        }
    }

    // MARK: Decoding

    /// What this envelope means to a receiver of this build.
    public func decode() -> WatchInbound {
        guard schemaVersion == WatchSchema.version else { return .incompatible(peerVersion: schemaVersion) }
        let bodyLimit = knownKind == .commands ? WatchSchema.maximumCommandBodyBytes : WatchSchema.maximumBodyBytes
        guard body.count <= bodyLimit else { return .malformed }
        do {
            switch knownKind {
            case .snapshot: return .snapshot(try WatchMessageCoder.decode(TodaySnapshot.self, from: body))
            case .commands: return .commands(try WatchMessageCoder.decode(WatchCommandBatch.self, from: body).commands)
            case .ack: return .ack(try WatchMessageCoder.decode(Ack.self, from: body))
            case .snapshotRequest:
                return .snapshotRequest(try WatchMessageCoder.decode(WatchSnapshotRequest.self, from: body))
            case nil: return .malformed
            }
        } catch {
            return .malformed
        }
    }

    /// Decodes a WatchConnectivity dictionary in one step.
    public static func decode(_ dictionary: [String: Any]) -> WatchInbound {
        WatchEnvelope(dictionary: dictionary)?.decode() ?? .malformed
    }
}

extension TodaySnapshot {
    /// The snapshot with every title within ``WatchSchema/maximumTitleBytes`` of UTF-8: a
    /// longer one is cut between characters and ends with "…".
    func withTitlesWithinWireLimit() -> TodaySnapshot {
        var result = self
        for index in result.items.indices {
            result.items[index].title = result.items[index].title.shortened(toBytes: WatchSchema.maximumTitleBytes)
        }
        result.lists = lists?.withinWireLimit()
        result.ahead = ahead?.map { day in
            var day = day
            for index in day.items.indices {
                day.items[index].title = day.items[index].title.shortened(toBytes: WatchSchema.maximumTitleBytes)
            }
            return day
        }
        return result
    }

    /// The encoded snapshot within `limit` bytes, with the fewest rows left out
    /// (``dropOneItemForWire()``, in its order) that make it fit.
    ///
    /// How many that is, is found by leaving out 1, 2, 4, … more until it fits and then halving the
    /// last stretch, not by encoding the snapshot again after each row: a full one (226 steps) is
    /// encoded at most 16 times, and never more than once more than row by row.
    ///
    /// This finds the first step that fits because every step makes the JSON shorter. A step only
    /// removes values, except that ``coveredThrough`` moves back with a row of the days ahead: a
    /// row takes at least 56 bytes and its comma, one day at most 52 bytes more than another. So
    /// only the first encoding can fail on a value.
    ///
    /// - Throws: what `encode` throws, or `EncodingError.invalidValue` with the size that is left
    ///   when the snapshot is too large even without rows.
    func bodyWithinWireLimit(
        _ limit: Int = WatchSchema.maximumSnapshotBodyBytes,
        encode: (TodaySnapshot) throws -> Data = { try WatchMessageCoder.encode($0) }
    ) throws -> Data {
        var tooLarge = self
        var body = try encode(self)
        guard body.count > limit else { return body }

        // Doubling. `tooLarge` never fits; `body` is its encoding until one that fits is found.
        var step = 1
        var untested = 0
        repeat {
            var candidate = tooLarge
            let dropped = candidate.dropItemsForWire(step)
            guard dropped > 0 else {
                throw EncodingError.invalidValue(
                    body.count, .init(codingPath: [], debugDescription: "Watch body limit"))
            }
            body = try encode(candidate)
            if body.count <= limit {
                untested = dropped - 1
            } else {
                tooLarge = candidate
                step *= 2
            }
        } while body.count > limit

        // Halving. It is not known yet whether `tooLarge` fits with 1...`untested` rows less. With
        // one more than that it does: `body`.
        while untested > 0 {
            let count = (untested + 1) / 2
            var candidate = tooLarge
            candidate.dropItemsForWire(count)
            let candidateBody = try encode(candidate)
            if candidateBody.count <= limit {
                body = candidateBody
                untested = count - 1
            } else {
                tooLarge = candidate
                untested -= count
            }
        }
        return body
    }

    /// Leaves out up to `count` rows, one after the other (``dropOneItemForWire()``). Returns how
    /// many there were.
    @discardableResult
    private mutating func dropItemsForWire(_ count: Int) -> Int {
        var dropped = 0
        while dropped < count, dropOneItemForWire() { dropped += 1 }
        return dropped
    }

    /// Leaves one row out to make the encoded snapshot smaller: one of the lists next to Today
    /// (and the lists themselves once they hold no row), else the last one of the days
    /// ahead, else the last open one, which then counts as hidden, or without open rows the
    /// first (oldest) completed one. Returns `false` when there is no row left.
    mutating func dropOneItemForWire() -> Bool {
        if lists != nil {
            if lists?.dropOneRow() == false { lists = nil }
            return true
        }
        if dropLastAheadItem() { return true }
        if let index = items.lastIndex(where: { !$0.isCompleted }) {
            items.remove(at: index)
            return true
        }
        guard !items.isEmpty else { return false }
        items.removeFirst()
        return true
    }
}

/// A received Watch message, as this build understands it.
public enum WatchInbound: Hashable, Sendable {
    case snapshot(TodaySnapshot)
    case commands([WatchCommand])
    case ack(Ack)
    case snapshotRequest(WatchSnapshotRequest)
    /// The peer speaks another schema version; nothing in the message was used.
    /// Show "Update OpenTodo on your iPhone/Watch" and keep queued commands.
    case incompatible(peerVersion: Int)
    /// Not a Watch message of this app, or its body did not decode. Ignored.
    case malformed
}

/// Whether the peer app speaks this build's schema, as far as its messages tell.
public enum WatchPeerCompatibility: Hashable, Sendable {
    /// No message from the peer yet.
    case unknown
    /// The last message from the peer used ``WatchSchema/version``.
    case compatible
    /// The last message from the peer used another schema version. The peer with the
    /// lower version needs an update.
    case incompatible(peerVersion: Int)

    /// The compatibility after receiving `inbound`; malformed messages change nothing.
    public func updated(by inbound: WatchInbound) -> WatchPeerCompatibility {
        switch inbound {
        case .snapshot, .commands, .ack, .snapshotRequest: .compatible
        case let .incompatible(version): .incompatible(peerVersion: version)
        case .malformed: self
        }
    }

    /// `true` when this app is the one to update (the peer is newer).
    public var thisAppNeedsUpdate: Bool {
        if case let .incompatible(version) = self { return version > WatchSchema.version }
        return false
    }
}
