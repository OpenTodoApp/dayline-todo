import Foundation
import OpenTodoModel

// The live messages of an encrypted account (issue #81, docs/watch-lists.md, "Encrypted
// accounts"). An ordinary account's Today is handed to the system (application context) and kept
// in a file on the Watch. Nothing of an encrypted account may be, so its tasks travel another way:
//
// | Direction      | Mechanism                         | Message                  |
// |----------------|-----------------------------------|--------------------------|
// | iPhone → Watch | updateApplicationContext          | TodaySnapshot, withheld and `isProtected`: no content |
// | Watch → iPhone | sendMessage with a reply handler  | ProtectedWatchRequest    |
// | iPhone → Watch | the reply to it                   | ProtectedWatchReply      |
// | iPhone → Watch | sendMessage                       | ProtectedWatchNotice: no content |
//
// They are kept out of ``WatchInbound`` on purpose: what the Watch and the iPhone store, queue
// and send again is decided from that type, and none of it may ever see one of these.

/// The Watch asks for an encrypted account's tasks, with a change it makes, if any. Sent only
/// while the iPhone is reachable, and never again by itself: an answer that comes too late, or
/// for something the Watch no longer shows, is dropped.
public struct ProtectedWatchRequest: Hashable, Sendable, Codable, Identifiable {
    /// Random, for this one question.
    public var id: String
    /// The account the Watch asks about (``TodaySnapshot/accountKey``).
    public var accountKey: String
    /// The unlocked period the Watch shows the tasks of
    /// (``ProtectedWatchReply/Content/sessionID``). A change is only taken in during that one.
    public var sessionID: String?
    /// The change to make before the tasks are read.
    public var command: WatchCommand?

    public init(id: String, accountKey: String, sessionID: String? = nil, command: WatchCommand? = nil) {
        self.id = id
        self.accountKey = accountKey
        self.sessionID = sessionID
        self.command = command
    }

    var fitsWireLimits: Bool {
        [id, accountKey, sessionID ?? ""].allSatisfy { $0.utf8.count <= WatchSchema.maximumIdentifierBytes }
            && command?.fitsWireLimits != false
    }
}

/// The iPhone's answer to a ``ProtectedWatchRequest``: the tasks, or why not.
public struct ProtectedWatchReply: Hashable, Sendable, Codable {
    /// The tasks, for a moment.
    public struct Content: Hashable, Sendable, Codable {
        /// Names one unlocked period of the account on the iPhone; random, and never used again
        /// after the account was locked, closed or replaced.
        public var sessionID: String
        /// How many seconds after asking the Watch may still show this. The Watch never takes
        /// more than ``ProtectedWatchStore/maximumLifetime``.
        public var validFor: TimeInterval
        /// Today and the lists next to it. Nothing of the days ahead.
        public var snapshot: TodaySnapshot

        public init(sessionID: String, validFor: TimeInterval, snapshot: TodaySnapshot) {
            self.sessionID = sessionID
            self.validFor = validFor
            self.snapshot = snapshot
        }
    }

    /// Why there are no tasks. One this build does not know reads as ``unavailable``.
    public enum Refusal: String, Hashable, Sendable, Codable {
        /// The iPhone app has just started and still checks the account.
        case checking
        /// The account is locked on the iPhone, or its sync is paused or blocked.
        case locked
        /// The iPhone has another account open, or none.
        case otherAccount
        /// The unlocked period the Watch showed is over. Ask again without a change.
        case ended
        /// The tasks could not be read.
        case unavailable
    }

    /// What became of the change of the request. One this build does not know reads as
    /// ``notStored``.
    public enum Outcome: String, Hashable, Sendable, Codable {
        /// The iPhone has stored it, now or earlier.
        case stored
        /// It cannot be made from the Watch, however often it is sent: a repeating task, one in
        /// a shared project, a task that is gone.
        case refused
        /// Not stored; it may be sent again under the same ID.
        case notStored
    }

    /// ``ProtectedWatchRequest/id``.
    public var requestID: String
    /// The account the answer is about, as asked.
    public var accountKey: String
    public var content: Content?
    public var refusal: Refusal?
    /// `nil` without a change in the request.
    public var outcome: Outcome?

    public init(_ request: ProtectedWatchRequest, content: Content, outcome: Outcome? = nil) {
        requestID = request.id
        accountKey = request.accountKey
        self.content = content
        self.outcome = outcome
    }

    public init(_ request: ProtectedWatchRequest, refusal: Refusal, outcome: Outcome? = nil) {
        requestID = request.id
        accountKey = request.accountKey
        self.refusal = refusal
        self.outcome = outcome ?? (request.command == nil ? nil : .notStored)
    }

    private enum CodingKeys: String, CodingKey {
        case requestID, accountKey, content, refusal, outcome
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try container.decode(String.self, forKey: .requestID)
        accountKey = try container.decode(String.self, forKey: .accountKey)
        content = try container.decodeIfPresent(Content.self, forKey: .content)
        refusal = try container.decodeIfPresent(String.self, forKey: .refusal)
            .map { Refusal(rawValue: $0) ?? .unavailable }
        outcome = try container.decodeIfPresent(String.self, forKey: .outcome)
            .map { Outcome(rawValue: $0) ?? .notStored }
        // Never both, never neither.
        if refusal != nil { content = nil } else if content == nil { refusal = .unavailable }
    }
}

/// The iPhone tells a Watch app in front that the account's state changed. Carries no content,
/// and no reason.
public struct ProtectedWatchNotice: Hashable, Sendable, Codable {
    public enum Event: String, Hashable, Sendable, Codable {
        /// Locked, closed, or another account: the Watch drops what it shows at once.
        case ended
        /// Unlocked: the Watch may ask.
        case available
    }

    public var accountKey: String
    public var event: Event

    public init(accountKey: String, event: Event) {
        self.accountKey = accountKey
        self.event = event
    }
}

/// One live message of an encrypted account. Travels as a ``WatchEnvelope`` of a kind an app
/// from before issue #81 does not know and ignores (``WatchSchema``).
public enum ProtectedWatchMessage: Hashable, Sendable {
    case request(ProtectedWatchRequest)
    case reply(ProtectedWatchReply)
    case notice(ProtectedWatchNotice)

    fileprivate enum Kind: String {
        case request = "protectedRequest"
        case reply = "protectedReply"
        case notice = "protectedNotice"
    }
}

extension WatchEnvelope {
    /// A live message, within what `sendMessage` carries. Of a reply that is too large, rows are
    /// left out as from an ordinary snapshot (``snapshot(_:)``).
    ///
    /// Only for an immediate message or the reply to one: never for the application context or
    /// `transferUserInfo`, which the system keeps on disk.
    public static func protected(_ message: ProtectedWatchMessage) throws -> WatchEnvelope {
        switch message {
        case let .request(request):
            guard request.fitsWireLimits else {
                throw EncodingError.invalidValue(
                    request.id, .init(codingPath: [], debugDescription: "Watch request limits"))
            }
            return WatchEnvelope(
                rawKind: ProtectedWatchMessage.Kind.request.rawValue, body: try WatchMessageCoder.encode(request))
        case let .reply(reply):
            var body = try WatchMessageCoder.encode(reply)
            if let content = reply.content {
                body = try content.snapshot.withTitlesWithinWireLimit().bodyWithinWireLimit { snapshot in
                    var reply = reply
                    reply.content?.snapshot = snapshot
                    return try WatchMessageCoder.encode(reply)
                }
            }
            return WatchEnvelope(rawKind: ProtectedWatchMessage.Kind.reply.rawValue, body: body)
        case let .notice(notice):
            return WatchEnvelope(
                rawKind: ProtectedWatchMessage.Kind.notice.rawValue, body: try WatchMessageCoder.encode(notice))
        }
    }

    /// The live message this is; `nil` for every other one, for another schema version and for a
    /// body that cannot be read.
    public var protectedMessage: ProtectedWatchMessage? {
        guard schemaVersion == WatchSchema.version, body.count <= WatchSchema.maximumBodyBytes else { return nil }
        switch ProtectedWatchMessage.Kind(rawValue: kind) {
        case .request:
            let request = try? WatchMessageCoder.decode(ProtectedWatchRequest.self, from: body)
            return request.flatMap { $0.fitsWireLimits ? .request($0) : nil }
        case .reply:
            return (try? WatchMessageCoder.decode(ProtectedWatchReply.self, from: body)).map { .reply($0) }
        case .notice:
            return (try? WatchMessageCoder.decode(ProtectedWatchNotice.self, from: body)).map { .notice($0) }
        case nil:
            return nil
        }
    }
}
