#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

// Encrypted accounts only (issue #81). Shared projects are never encrypted (upstream
// docs/e2ee.md v1.15.0), so a shared op of an encrypted account leaves the device in
// plaintext. The resolver can say that an entity now lies in a shared project, but not that
// the user meant the content for that audience when they wrote it. This file records that
// intent per op at edit time and checks it again, with fresh memberships, on every attempt.
// Only an encrypted session can use the current run's applied membership snapshot.

package protocol MembershipAwareTransport: SyncTransport {
    var intentAccount: SharedIntentAccount { get }
    var sessionID: UUID { get async }
    func exchange(_ request: SyncRequest, observation: MembershipObservation?, session: UUID) async throws
        -> SyncResponse
}

/// The account a sharing intent belongs to: the local account, its server and the server
/// user that account's own sign-in proved. Never the foreground selection.
package struct SharedIntentAccount: Codable, Hashable, Sendable {
    package var accountID: String
    package var server: URL
    package var user: String

    package init(accountID: String, server: URL, user: String) {
        self.accountID = accountID
        self.server = server
        self.user = user
    }

    var isComplete: Bool { !accountID.isEmpty && !user.isEmpty }
}

/// The user's explicit confirmation that content of their personal scope (the Inbox or a
/// project that is not shared) may be disclosed, in plaintext, to the members of one shared
/// project. Create it only from a confirmation the user gave for exactly this project, never
/// from a default, a setting or an earlier answer for another change.
package struct DisclosureConsent: Codable, Hashable, Sendable {
    /// The server user who confirmed.
    package var user: String
    /// The shared project the content is disclosed to.
    package var projectID: String
    /// The personal entity the content comes from (the original of a copy), when known.
    package var source: ScopeEntity?
    /// When the user confirmed, Unix milliseconds.
    package var grantedAt: Int64

    package init(user: String, projectID: String, source: ScopeEntity?, grantedAt: Date) {
        self.user = user
        self.projectID = projectID
        self.source = source
        self.grantedAt = JSONCoding.milliseconds(grantedAt)
    }
}

/// Where the content of a shared op comes from, as the edit that produced it knew it.
package enum SharingOrigin: Codable, Hashable, Sendable {
    /// Written directly in the shared project: a new entity created there, or an edit of
    /// one the store already places there. Refused at record time when the same command
    /// also touches personal content (a copy and tombstone, for example). Only the user's own
    /// reminders may move with a shared task's date.
    case shared
    /// Content of the personal scope, copied or moved into the shared project, disclosed
    /// with the user's explicit consent.
    case disclosedPersonal(DisclosureConsent)
    /// The tombstone (`deleted_at` set to a time) of a task of the shared project that the
    /// user moved out to a personal destination, as upstream does it: a personal copy plus
    /// the original's deletion. Accepted only at edit time, only for task tombstones, and
    /// only when no op of the same command goes to another shared project or stays
    /// unresolved. The tombstone carries no content; the copy stays personal (sealed).
    /// Also the tombstones of a move between two shared projects, in a command of their own
    /// that is queued only after the server accepted every copy in the other project.
    case removedFromShared
}

/// The recorded intent that one exact outbox op of one account goes to one shared project.
package struct SharedIntent: Codable, Hashable, Sendable {
    package let opID: String
    package let entity: ScopeEntity
    package let field: String
    /// SHA-256 of the op's raw JSON value, hex. The value itself is never copied here.
    package let valueDigest: String
    package let ts: Int64
    package let device: String
    package let projectID: String
    /// The project owner the cached `memberships` named at edit time.
    package let ownerID: String
    package let origin: SharingOrigin
    /// Unix milliseconds.
    package let recordedAt: Int64
    /// Set on an interrupted move invalidated by an edit, a server restore, or when a fresh check
    /// dropped the project, changed the owner or gave
    /// this account a role that may not write this op, after this intent was recorded. A
    /// revoked intent never authorizes again, even after a new invitation or role: the edit
    /// has to be confirmed anew.
    package internal(set) var revokedAt: Int64?

    /// Whether `op` is exactly the op this intent was recorded for.
    package func matches(_ op: PendingOp) -> Bool {
        op.id.rawValue == opID && op.entity.kind.rawValue == entity.kind && op.entity.id == entity.id
            && op.field == field && op.ts == ts && op.device == device
            && Self.digest(op.value) == valueDigest
    }

    /// Lowercase hex, as `String(format: "%02x")` per byte wrote it, without formatting
    /// 32 strings per op on every attempt.
    static func digest(_ value: Data) -> String {
        let hash = CryptoKit.SHA256.hash(data: value)
        var hex: [UInt8] = []
        hex.reserveCapacity(CryptoKit.SHA256.byteCount * 2)
        for byte in hash {
            hex.append(hexDigits[Int(byte >> 4)])
            hex.append(hexDigits[Int(byte & 0x0F)])
        }
        return String(decoding: hex, as: UTF8.self)
    }

    private static let hexDigits = Array("0123456789abcdef".utf8)

    fileprivate func sameRecord(as other: SharedIntent) -> Bool {
        opID == other.opID && entity == other.entity && field == other.field && valueDigest == other.valueDigest
            && ts == other.ts && device == other.device && projectID == other.projectID
            && ownerID == other.ownerID && origin == other.origin
    }
}

/// The `memberships` of one exchange answer, as the session that received it observed them.
///
/// Build it from an answer this session received for this account (``SyncResponse/memberships``
/// not `nil`), never from the store: the cached team directory alone must never authorize
/// plaintext.
package struct MembershipObservation: Sendable, Hashable {
    package struct Entry: Sendable, Hashable {
        package var role: String?
        package var ownerID: String?
    }

    /// The server user the answer was for.
    package let user: String
    /// Unix milliseconds.
    package let observedAt: Int64
    /// By project ID; `nil` when an entry had no ID or a project was listed twice.
    package let projects: [String: Entry]?

    package init(user: String, memberships: [SyncResponse.Membership], observedAt: Date) {
        self.user = user
        self.observedAt = JSONCoding.milliseconds(observedAt)
        var projects: [String: Entry]? = [:]
        for entry in memberships {
            guard let id = entry.projectId, !id.isEmpty, projects?[id] == nil else {
                projects = nil
                break
            }
            projects?[id] = Entry(
                role: entry.role.flatMap { $0.isEmpty ? nil : $0 },
                ownerID: entry.ownerId.flatMap { $0.isEmpty ? nil : $0 })
        }
        self.projects = projects
    }
}

/// Whether every op of one request may leave the device in its resolved scope.
package struct SharedScopeAuthorization: Sendable, Equatable {
    /// Why a shared op (or an op with a recorded intent) was refused. Never holds values.
    package enum Refusal: String, Sendable, Hashable, CaseIterable {
        /// The resolver did not give every op of the request a scope.
        case scopeUnresolved
        /// No intent was recorded for this op, or the ledger cannot be read.
        case intentMissing
        /// The intent recorded under this op ID was for different content (a reused or
        /// duplicate ID, a changed value, clock or device) or the op is no longer queued.
        case intentMismatch
        /// The intents were recorded for another account, server or user.
        case accountChanged
        /// No observation, one for another user or with malformed entries, one older than
        /// the intent, from the future or older than the allowed age.
        case membershipsStale
        /// The observation and the store's applied memberships differ.
        case membershipsDisagree
        /// The project is no longer listed, or the intent was revoked.
        case projectRevoked
        /// The project's owner differs from the one at edit time, or is unknown.
        case ownerChanged
        /// No role, or a read-only role for anything but a comment.
        case roleInsufficient
        /// The entity leads to no shared project, several, or not the intended one.
        case ambiguousProject
        /// Personal content without a valid consent for this account and project.
        case consentMissing
        /// The op resolves personal although an intent was recorded for sharing it: its
        /// scope changed since the edit.
        case scopeChanged
    }

    package let resolution: ScopeResolution
    /// By op ID; empty when every op may go in its resolved scope.
    package let refusals: [String: Refusal]
    private let ops: [String: SyncOp]

    init(ops: [SyncOp], resolution: ScopeResolution, refusals: [String: Refusal]) {
        self.ops = Dictionary(ops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.resolution = resolution
        self.refusals = refusals
    }

    /// `true` only when every op resolved and every shared op carries a valid intent.
    package var isAuthorized: Bool { resolution.isResolved && refusals.isEmpty }

    /// Every reason an op of the request was refused.
    package var refused: Set<Refusal> { Set(refusals.values) }

    package func refusal(for op: SyncOp) -> Refusal? {
        guard ops[op.id] == op else { return .intentMismatch }
        return refusals[op.id]
    }

    /// The scope ``EncryptedExchange/sending(_:scope:)`` takes for `op`: `.unresolved` for
    /// every op unless the whole request is authorized.
    package func exchangeScope(for op: SyncOp) -> EncryptedExchange.Scope {
        guard isAuthorized, ops[op.id] == op else { return .unresolved }
        switch resolution.decision(for: op) {
        case .personal: return .personal
        case .shared: return .shared
        case .blocked: return .unresolved
        }
    }
}

/// The durable record of sharing intents of one account's outbox (`sync_meta`,
/// `encrypted_shared_intents`), and the checks that use it (issue #81).
///
/// **Recording.** ``record(_:in:origin:account:at:tx:)`` runs in the write transaction that
/// queues an edit, after its ops were inserted. ``SharingOrigin/shared`` is accepted only
/// there (an op never attempted, queued within ``editTimeWindow``); later, only consent can
/// record an intent. It binds each op by ID, entity, field, clock,
/// device and value digest to the account and one shared project, the owner the cached
/// memberships named and the origin of its content. It refuses ops that do not resolve into
/// exactly that project, and, for ``SharingOrigin/shared``, a command that also touches
/// personal content: such content needs ``SharingOrigin/disclosedPersonal(_:)``.
///
/// **Authorizing.** ``authorize(_:resolution:pending:account:observation:now:maximumAge:in:)`` runs on
/// every attempt, in the transaction that verified the request. A shared op goes in plaintext
/// only when its intent still matches the queued op and the account, the entity leads to the
/// intended project alone, consent covers personal content, and an observation of fresh
/// memberships, received after the edit and agreeing with the store, still lists the project
/// with the same owner and a role that may write it. An op with an intent that now resolves
/// personal is refused too: its scope changed while it waited.
///
/// **Reconciling.** ``reconcile(account:observation:restoredAt:in:)`` drops intents of ops no longer
/// queued and revokes, for good, intents whose project an observation no longer lists, lists
/// with another owner, or with a role that may no longer write the op. A server restore
/// permanently revokes every remaining intent, even for an unchanged membership.
package enum SharedIntentLedger {
    /// The `sync_meta` key.
    package static let key = "encrypted_shared_intents"
    /// How old an observation may be when a request is authorized.
    package static let maximumObservationAge: TimeInterval = 300
    /// How long after queuing an op ``SharingOrigin/shared`` may still be recorded for it.
    package static let editTimeWindow: TimeInterval = 60

    package enum Failure: Error, Equatable {
        /// The store does not record the account's server user, or the account is incomplete.
        case accountNotProven
        /// The ledger holds intents of another account; reconcile it first.
        case accountChanged
        /// The stored ledger does not decode; reconcile it first (which drops it).
        case ledgerUnreadable
        /// An op ID listed twice, or queued twice.
        case duplicateOp
        /// No queued, sendable op with this ID.
        case opNotQueued
        /// The op does not resolve into exactly the given shared project.
        case notShared
        /// ``SharingOrigin/shared`` for a command that also touches personal or unresolved
        /// content.
        case personalSource
        /// ``SharingOrigin/shared`` for an op that was already handed to the network or was
        /// queued longer than ``editTimeWindow`` ago: whatever the user meant when writing it
        /// is no longer known, so only a ``DisclosureConsent`` can record it.
        case editTimePassed
        /// The consent is for another user or project, or its time is invalid.
        case consentInvalid
        /// The cached memberships do not list the project with an owner.
        case membershipsUnknown
        /// An intent for different content or another project was recorded under this ID.
        case conflictingIntent
        /// ``SharingOrigin/removedFromShared`` for an op that is not a task tombstone.
        case notTombstone
    }

    struct Stored: Codable, Equatable {
        var version = 1
        var account: SharedIntentAccount
        var intents: [String: SharedIntent]
    }

    private enum Contents {
        case none
        case unreadable
        case stored(Stored)
    }

    private static func contents(_ tx: any LocalStoreTransaction) throws -> Contents {
        guard let data = try tx.syncMetadata(key) else { return .none }
        guard let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == 1 else {
            return .unreadable
        }
        return .stored(stored)
    }

    private static func write(_ stored: Stored?, _ tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(stored.map { JSONCoding.encode($0) }, for: key)
    }

    /// Stop a move after an unanswered deletion when another edit made the approval stale.
    /// Never change an unrelated intent, recreate missing evidence or restore a revoked grant.
    static func withdrawApproval(for ops: [PendingOp], at now: Date, in tx: any LocalStoreTransaction) throws {
        guard case .stored(var stored) = try contents(tx) else { return }
        let revokedAt = JSONCoding.milliseconds(now)
        for op in ops {
            let id = op.id.rawValue
            guard let intent = stored.intents[id], intent.matches(op), intent.revokedAt == nil else { continue }
            // A clock correction must not leave the revocation dated before the grant.
            // Review still waits for a membership observation at or after this time.
            stored.intents[id]?.revokedAt = max(revokedAt, intent.recordedAt)
        }
        try write(stored, tx)
    }

    /// The recorded intents for `account`; empty when there are none, the ledger does not
    /// decode or belongs to another account.
    package static func intents(for account: SharedIntentAccount, in tx: any LocalStoreTransaction) throws
        -> [SharedIntent]
    {
        guard case .stored(let stored) = try contents(tx), stored.account == account else { return [] }
        return stored.intents.values.sorted { $0.opID < $1.opID }
    }

    // MARK: - Recording

    /// Records that the queued ops `opIDs` go to the shared project `projectID`.
    ///
    /// Call it in the write transaction that inserted the ops, after all ops of the command
    /// are queued, and only for content the user wrote for, or confirmed for, that project.
    /// Recording the same intent again changes nothing; all or none of `opIDs` are recorded.
    /// For a shared task, only its owner's automatic reminder may be created
    /// alongside the due date. No reminder op receives a sharing intent.
    package static func record(
        _ opIDs: [OpID], in projectID: String, origin: SharingOrigin, account: SharedIntentAccount, at date: Date,
        tx: any LocalStoreTransaction, defaultReminder: ReminderID? = nil
    ) throws {
        guard !opIDs.isEmpty else { return }
        let pending = try tx.pendingOps(.all, limit: nil)
        let evidence = try StoreScopeEvidence(tx, pending: pending)
        guard account.isComplete, try evidence.storeAccountUserID() == account.user else {
            throw Failure.accountNotProven
        }
        var stored: Stored
        switch try contents(tx) {
        case .none: stored = Stored(account: account, intents: [:])
        case .unreadable: throw Failure.ledgerUnreadable
        case .stored(let existing):
            guard existing.account == account || existing.intents.isEmpty else { throw Failure.accountChanged }
            stored = existing
            stored.account = account
        }
        guard Set(opIDs).count == opIDs.count else { throw Failure.duplicateOp }
        // Every op of the outbox, not only `opIDs`: any ID queued twice refuses the recording.
        var queued = [OpID: PendingOp](minimumCapacity: pending.count)
        for op in pending {
            guard queued.updateValue(op, forKey: op.id) == nil else { throw Failure.duplicateOp }
        }
        let deviceID = try tx.syncCheckpoint().deviceID
        let ops = try opIDs.map { id -> PendingOp in
            guard let op = queued[id], !op.status.isRejected else { throw Failure.opNotQueued }
            return op
        }
        let wire = try ops.map { op -> SyncOp in
            guard let wire = OutboxBatchPlanner.wireOp(op, deviceID: deviceID) else { throw Failure.opNotQueued }
            return wire
        }
        // The other ops of the same commands: a copy's tombstone, a bulk edit's other tasks.
        let recorded = Set(opIDs)
        let commands = Set(ops.compactMap(\.commandID))
        let siblings = pending.filter { op in
            op.commandID.map(commands.contains) == true && !recorded.contains(op.id)
        }.compactMap { OutboxBatchPlanner.wireOp($0, deviceID: deviceID) }
        let resolution = try EncryptedScopeResolver.resolve(wire + siblings, owner: account.user, evidence: evidence)
        for op in wire {
            guard resolution.decision(for: op) == .shared,
                resolution.sharedProjects(for: ScopeEntity(op)) == [projectID]
            else { throw Failure.notShared }
        }
        let recordedAt = JSONCoding.milliseconds(date)
        switch origin {
        case .shared:
            for op in ops {
                let age = date.timeIntervalSince(op.createdAt)
                guard op.attempts == 0, age >= -editTimeWindow, age <= editTimeWindow else {
                    throw Failure.editTimePassed
                }
            }
            for op in siblings {
                switch resolution.decision(for: op) {
                case .shared where resolution.sharedProjects(for: ScopeEntity(op)) == [projectID]: continue
                // Sharing the date never shares the user's reminder. Even its
                // private side effects must belong to that same task.
                case .personal where op.entity == "reminder":
                    let entity = ScopeEntity(op)
                    let links =
                        try [evidence.confirmedValue(of: entity, field: "task_id")].compactMap { $0 }
                        + evidence.queuedValues(of: entity, field: "task_id")
                    let rescheduling = ["fire_at", "delivered_at", "dismissed_at"].contains(op.field)
                    let automatic =
                        op.entityId == defaultReminder?.rawValue
                        && ["task_id", "kind", "offset_minutes", "created_at", "deleted_at"].contains(op.field)
                    guard rescheduling || automatic, !links.isEmpty,
                        op.field != "kind" || op.value == .string("relative"),
                        wire.contains(where: { task in
                            task.entity == "task" && (task.field == "due" || (rescheduling && task.field == "deadline"))
                                && links.allSatisfy { $0 == .string(task.entityId) }
                        })
                    else { throw Failure.personalSource }
                default: throw Failure.personalSource
                }
            }
        case .disclosedPersonal(let consent):
            guard consent.user == account.user, consent.projectID == projectID, consent.grantedAt > 0,
                consent.grantedAt <= recordedAt,
                consent.source.map({ source in !wire.contains { ScopeEntity($0) == source } }) ?? true
            else { throw Failure.consentInvalid }
        case .removedFromShared:
            for op in ops {
                guard op.entity.kind == .task, op.field == "deleted_at", isTombstone(op.value) else {
                    throw Failure.notTombstone
                }
                let age = date.timeIntervalSince(op.createdAt)
                guard op.attempts == 0, age >= -editTimeWindow, age <= editTimeWindow else {
                    throw Failure.editTimePassed
                }
            }
            // The personal copies may sit beside the tombstones; nothing may reach another
            // shared project or stay unresolved.
            for op in siblings {
                switch resolution.decision(for: op) {
                case .personal: continue
                case .shared where resolution.sharedProjects(for: ScopeEntity(op)) == [projectID]: continue
                default: throw Failure.notShared
                }
            }
        }
        guard
            let membership = try TeamDirectory.read(tx).first(where: { $0.projectID.rawValue == projectID }),
            let owner = membership.ownerID?.rawValue, !owner.isEmpty
        else { throw Failure.membershipsUnknown }

        for op in ops {
            let intent = SharedIntent(
                opID: op.id.rawValue, entity: ScopeEntity(kind: op.entity.kind.rawValue, id: op.entity.id),
                field: op.field, valueDigest: SharedIntent.digest(op.value), ts: op.ts, device: op.device,
                projectID: projectID, ownerID: owner, origin: origin, recordedAt: recordedAt, revokedAt: nil)
            if let existing = stored.intents[intent.opID] {
                // Never replace an intent (or its revocation) with another one.
                guard existing.sameRecord(as: intent) else { throw Failure.conflictingIntent }
                continue
            }
            stored.intents[intent.opID] = intent
        }
        try write(stored, tx)
    }

    /// A `deleted_at` value that sets a time: a positive number of milliseconds.
    static func isTombstone(_ value: Data) -> Bool {
        guard let millis = try? JSONDecoder().decode(Double.self, from: value) else { return false }
        return millis.isFinite && millis > 0
    }

    // MARK: - Authorizing

    /// Checks every op of a verified request against the recorded intents and `observation`.
    ///
    /// - Parameters:
    ///   - resolution: the resolution of exactly `ops`, from the same transaction.
    ///   - pending: the outbox of the same transaction.
    package static func authorize(
        _ ops: [SyncOp], resolution: ScopeResolution, pending: [PendingOp], account: SharedIntentAccount,
        observation: MembershipObservation?, now: Date, maximumAge: TimeInterval = maximumObservationAge,
        in tx: any LocalStoreTransaction
    ) throws -> SharedScopeAuthorization {
        guard resolution.isResolved else {
            let refusals = Dictionary(
                ops.map { ($0.id, SharedScopeAuthorization.Refusal.scopeUnresolved) },
                uniquingKeysWith: { first, _ in first })
            return SharedScopeAuthorization(ops: ops, resolution: resolution, refusals: refusals)
        }
        let contents = try contents(tx)
        let requested = Set(ops.lazy.map(\.id))
        let queued = uniquelyQueued(pending) { requested.contains($0) }
        let membership = try MembershipCheck(
            observation: observation, account: account, now: now, maximumAge: maximumAge, tx: tx)

        var refusals: [String: SharedScopeAuthorization.Refusal] = [:]
        for op in ops {
            let decision = resolution.decision(for: op)
            let intent: SharedIntent?
            let sameAccount: Bool
            switch contents {
            case .none:
                (intent, sameAccount) = (nil, true)
            case .unreadable:
                if decision == .shared { refusals[op.id] = .intentMissing }
                continue
            case .stored(let stored):
                (intent, sameAccount) = (stored.intents[op.id], stored.account == account && account.isComplete)
            }
            switch decision {
            case .personal:
                // Meant for sharing when written: sealing it now would change its audience
                // without the user, and the edit has to be decided anew.
                if intent != nil { refusals[op.id] = .scopeChanged }
            case .shared:
                guard let intent else {
                    refusals[op.id] = .intentMissing
                    continue
                }
                guard sameAccount else {
                    refusals[op.id] = .accountChanged
                    continue
                }
                if let refusal = check(
                    intent, op: op, queued: queued[op.id], reached: resolution.sharedProjects(for: ScopeEntity(op)),
                    account: account, membership: membership)
                {
                    refusals[op.id] = refusal
                }
            case .blocked:
                refusals[op.id] = .scopeUnresolved
            }
        }
        return SharedScopeAuthorization(ops: ops, resolution: resolution, refusals: refusals)
    }

    /// The ops of `pending` whose IDs are needed, by ID, without any ID queued twice: such an
    /// ID names no op. Only the needed IDs are indexed, not every op of a large outbox, but
    /// all of `pending` is read, so a second row is found wherever it is.
    static func uniquelyQueued(_ pending: [PendingOp], _ isNeeded: (String) -> Bool) -> [String: PendingOp] {
        var queued: [String: PendingOp] = [:]
        var duplicated: Set<String> = []
        for op in pending where isNeeded(op.id.rawValue) {
            if queued.updateValue(op, forKey: op.id.rawValue) != nil { duplicated.insert(op.id.rawValue) }
        }
        for id in duplicated { queued[id] = nil }
        return queued
    }

    private static func check(
        _ intent: SharedIntent, op: SyncOp, queued: PendingOp?, reached: Set<String>, account: SharedIntentAccount,
        membership: MembershipCheck
    ) -> SharedScopeAuthorization.Refusal? {
        guard let queued, intent.matches(queued), intent.entity == ScopeEntity(op) else { return .intentMismatch }
        guard intent.revokedAt == nil else { return .projectRevoked }
        guard reached == [intent.projectID] else { return .ambiguousProject }
        if case .disclosedPersonal(let consent) = intent.origin {
            guard consent.user == account.user, consent.projectID == intent.projectID, consent.grantedAt > 0,
                consent.grantedAt <= intent.recordedAt
            else { return .consentMissing }
        }
        if case .removedFromShared = intent.origin {
            // Only ever a task tombstone: the digest binds the value recorded at edit time.
            guard intent.entity.kind == EntityKind.task.rawValue, intent.field == "deleted_at",
                isTombstone(queued.value)
            else { return .intentMismatch }
        }
        return membership.refusal(for: intent)
    }

    /// The observation, checked once per request against the account and the store.
    struct MembershipCheck {
        private enum State {
            case unusable(SharedScopeAuthorization.Refusal)
            case fresh(observedAt: Int64, projects: [String: MembershipObservation.Entry])
        }

        private let state: State

        init(
            observation: MembershipObservation?, account: SharedIntentAccount, now: Date, maximumAge: TimeInterval,
            tx: any LocalStoreTransaction
        ) throws {
            let nowMs = JSONCoding.milliseconds(now)
            guard let observation, observation.user == account.user, let projects = observation.projects,
                observation.observedAt > 0, observation.observedAt <= nowMs,
                Double(nowMs - observation.observedAt) <= maximumAge * 1_000
            else {
                state = .unusable(.membershipsStale)
                return
            }
            // The store must have applied the same answer: otherwise the resolver placed the
            // entities with other memberships than the ones checked here.
            let listed = try SyncMetadata.read(tx).sharedProjects
            let directory = try TeamDirectory.read(tx)
            let applied = Dictionary(
                directory.map {
                    (
                        $0.projectID.rawValue,
                        MembershipObservation.Entry(role: $0.role?.rawValue, ownerID: $0.ownerID?.rawValue)
                    )
                }, uniquingKeysWith: { first, _ in first })
            guard listed == Set(projects.keys), applied.count == directory.count, applied == projects else {
                state = .unusable(.membershipsDisagree)
                return
            }
            state = .fresh(observedAt: observation.observedAt, projects: projects)
        }

        /// A local discard still requires an observation that agrees with the store.
        var appliedProjects: [String: MembershipObservation.Entry]? {
            guard case .fresh(_, let projects) = state else { return nil }
            return projects
        }

        func refusal(for intent: SharedIntent) -> SharedScopeAuthorization.Refusal? {
            switch state {
            case .unusable(let refusal):
                return refusal
            case .fresh(let observedAt, let projects):
                // Revocations between the edit and this attempt must be visible.
                guard observedAt >= intent.recordedAt else { return .membershipsStale }
                guard let entry = projects[intent.projectID] else { return .projectRevoked }
                guard let owner = entry.ownerID, owner == intent.ownerID else { return .ownerChanged }
                guard let role = entry.role.map({ ProjectRole($0) }) else { return .roleInsufficient }
                return SharedIntentLedger.mayWrite(role, intent) ? nil : .roleInsufficient
            }
        }
    }

    /// The roles whose permissions this client knows; any other role (or none) never writes.
    static let knownRoles: Set<ProjectRole> = [.owner, .admin, .editor, .viewer]

    /// Whether `role` may send the op of `intent` to its project: the same rule on every
    /// attempt and when an observation revokes an intent.
    private static func mayWrite(_ role: ProjectRole, _ intent: SharedIntent) -> Bool {
        switch role {
        case .owner: return true
        case .admin: return !(intent.entity.kind == "project" && intent.field == "deleted_at")
        case .editor: return intent.entity.kind != "project"
        case .viewer: return intent.entity.kind == "comment"
        default: return false
        }
    }

    // MARK: - Reconciling

    package struct Reconciliation: Sendable, Equatable {
        /// Intents removed: their op is no longer queued or differs, or another account's.
        package var dropped = 0
        /// Intents revoked by a membership change or server restore.
        package var revoked = 0
        /// The ledger did not decode and was removed.
        package var reset = false
    }

    /// Drops intents of ops no longer queued (acknowledged, undone or replaced) and of other
    /// accounts, and revokes intents whose project `observation` no longer lists, lists
    /// with another owner, or lists with a known role that may not write the intent's op
    /// (the rule ``authorize(_:resolution:pending:account:observation:now:maximumAge:in:)``
    /// applies). Only an observation of this account's user, with well-formed entries and
    /// made no earlier than the intent was recorded, can prove a change of permissions.
    /// On a server restore every matching approval expires unconditionally. Keep the
    /// revoked record so edits cannot change audience and an eligible text can still
    /// be reviewed after a fresh membership check. Never renew a revoked approval.
    @discardableResult
    package static func reconcile(
        account: SharedIntentAccount, observation: MembershipObservation?, restoredAt: Date? = nil,
        in tx: any LocalStoreTransaction
    ) throws -> Reconciliation {
        var result = Reconciliation()
        var stored: Stored
        switch try contents(tx) {
        case .none:
            return result
        case .unreadable:
            try write(nil, tx)
            result.reset = true
            return result
        case .stored(let existing):
            stored = existing
        }
        guard stored.account == account, account.isComplete else {
            result.dropped = stored.intents.count
            try write(nil, tx)
            return result
        }
        let recorded = stored.intents
        let queued = uniquelyQueued(try tx.pendingOps(.all, limit: nil)) { recorded.keys.contains($0) }
        for (id, intent) in recorded {
            guard let op = queued[id], intent.matches(op) else {
                stored.intents[id] = nil
                result.dropped += 1
                continue
            }
            guard intent.revokedAt == nil else { continue }
            if let restoredAt {
                stored.intents[id]?.revokedAt = max(JSONCoding.milliseconds(restoredAt), intent.recordedAt)
                result.revoked += 1
                continue
            }
            guard let observation, observation.user == account.user,
                let projects = observation.projects, observation.observedAt >= intent.recordedAt
            else { continue }
            let entry = projects[intent.projectID]
            // A known role that may no longer write this op revokes it too, so that a later
            // regrant never re-authorizes the edit silently. No role or an unknown one is
            // refused on every attempt but revokes nothing: it shows no definite downgrade.
            let role = entry?.role.map { ProjectRole($0) }
            let lostWrite = role.map { knownRoles.contains($0) && !mayWrite($0, intent) } ?? false
            if entry == nil || entry?.ownerID != intent.ownerID || lostWrite {
                stored.intents[id]?.revokedAt = observation.observedAt
                result.revoked += 1
            }
        }
        // Each count is a changed intent, and nothing else changes one.
        if result.dropped > 0 || result.revoked > 0 { try write(stored.intents.isEmpty ? nil : stored, tx) }
        return result
    }
}
#endif
