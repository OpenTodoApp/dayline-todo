import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel

/// What the account's extensions saved (a Share item, a widget's completion) that is not in
/// the account's database yet, as the sign-out and account-switch questions count it (audit 1).
///
/// A save counts once. It is either still in the shared queue, or it was taken in: recorded
/// in the intake's ledger (``ExtensionCommandIntake``) and then in the account's outbox, which
/// the question counts on its own. What was taken in before the question began
/// (``takenInBefore``) is the outbox's; what was taken in after it is counted here
/// (``takenInSince``), because the outbox was counted without it.
public struct PendingExtensionSaves: Hashable, Sendable {
    /// The account (``SharedAccount/id``).
    public var accountID: String
    /// Saves still queued and not taken in; `nil` when the queue could not be read. That is
    /// unknown, never "none".
    public var waiting: Set<CommandID>?
    /// Saves taken in after the question began.
    public var takenInSince: Set<CommandID>
    /// The ledger when the question began, before the outbox was counted.
    var takenInBefore: Set<CommandID>

    init(
        accountID: String, waiting: Set<CommandID>?, takenInSince: Set<CommandID> = [],
        takenInBefore: Set<CommandID> = []
    ) {
        self.accountID = accountID
        self.waiting = waiting
        self.takenInSince = takenInSince
        self.takenInBefore = takenInBefore
    }

    /// `true` when the queue could not be read.
    public var isUnknown: Bool { waiting == nil }
    /// The app couldn't prevent further writes. Keep the account open and ask the user
    /// to start a new sign-out attempt once storage is available.
    public fileprivate(set) var retirementFailed = false

    /// How many saves a sign-out would lose, each once.
    public var count: Int { counted.count }

    private var counted: Set<CommandID> { (waiting ?? []).union(takenInSince) }

    /// Whether a question that showed `self` warned about everything in `now`. A question
    /// that said the saves are unknown warned about whatever is there.
    func covers(_ now: PendingExtensionSaves) -> Bool {
        guard now.accountID == accountID, !retirementFailed else { return false }
        if isUnknown { return true }
        guard !now.isUnknown else { return false }
        return now.counted.isSubset(of: counted)
    }
}

/// The signed-in account's side of the shared queue at sign-out (audit 1): counts what its
/// extensions saved and the app has not taken in yet, and retires the account in the shared
/// folder once the user confirmed a question that warned about all of it.
///
/// **The rules** (for the widgets' and the Share extension's later work too):
/// - *Accepted* is a save that ``SharedContainer/enqueue(_:)`` wrote; it is refused once the
///   account is retired, and the extension then keeps what the user typed.
/// - *Taken in* is a save in the intake's ledger file. The intake writes the ledger before it
///   removes the save from the queue, so every accepted save is in one of the two.
/// - *Who may write:* an account ID is used for one sign-in only and never again, so it is
///   the account's generation. Once retired, nothing is queued or published for it, in any
///   process (``SharedContainer/isRetired(_:)``).
/// - *Deleted* are an account's saves only when it is retired, and that only after the user
///   confirmed a question that counted them (``confirm(_:)``), or that said they are unknown.
///   Another account's saves are never deleted by this one's sign-out, nor taken in by it.
public struct ExtensionSaves: Sendable {
    public let container: SharedContainer
    /// The signed-in account (``SharedAccount/id``).
    public let accountID: String
    /// Its intake's ledger (``AccountDataFolder/extensionCommandLedger``); `nil`: nothing was
    /// taken in.
    public let ledgerFile: URL?
    /// Where ``confirm(_:)`` puts the user's confirmation on record before it retires the
    /// account; `nil`: nowhere (tests).
    var confirmationRecord: ConfirmationRecord?

    /// The account list's record of a confirmed sign-out (``AccountList/confirmedSignOuts``).
    /// Retiring an account can't be undone, so a launch after an interruption has to know
    /// that the user confirmed it.
    struct ConfirmationRecord: Sendable {
        /// - Returns: whether it was written.
        var write: @Sendable () -> Bool
        /// The account was not retired after all.
        var withdraw: @Sendable () -> Void
    }

    public init(container: SharedContainer, accountID: String, ledgerFile: URL?) {
        self.container = container
        self.accountID = accountID
        self.ledgerFile = ledgerFile
    }

    /// The IDs taken in so far: the baseline of a question, read before the outbox is
    /// counted. A ledger that cannot be read counts as empty, which can only count a save
    /// twice, never miss one.
    public func takenIn() -> Set<CommandID> {
        guard let ledgerFile, let ledger = ExtensionCommandLedger.load(from: ledgerFile) else { return [] }
        return Set(ledger.entries.map(\.id))
    }

    /// What is waiting now, for a question whose outbox count began after `baseline`
    /// (``takenIn()``).
    public func pending(since baseline: Set<CommandID>) -> PendingExtensionSaves {
        Self.pending(
            accountID: accountID, waiting: container.queuedCommandIDs(for: accountID), ledger: takenIn(),
            since: baseline)
    }

    /// Whether a save that is not sealed is waiting, or the queue cannot say: what an account
    /// without encryption has to take in before another one opens. An encrypted account's saves wait
    /// for its return (issue #81).
    var mayHaveUnsealed: Bool {
        // The queue first, as below.
        guard let waiting = container.unsealedCommandIDs(for: accountID) else { return true }
        return !waiting.isSubset(of: takenIn())
    }

    /// The queue first, the ledger after it: a save the intake removed from the queue in
    /// between is in the ledger by then.
    private static func pending(
        accountID: String, waiting: Set<CommandID>?, ledger: Set<CommandID>, since baseline: Set<CommandID>
    ) -> PendingExtensionSaves {
        PendingExtensionSaves(
            accountID: accountID, waiting: waiting?.subtracting(ledger), takenInSince: ledger.subtracting(baseline),
            takenInBefore: baseline)
    }

    /// What confirming a question leads to.
    public enum Confirmation: Hashable, Sendable {
        /// The sign-out goes on: the account is retired in the shared folder and what it
        /// had waiting is gone, or the question said it is unknown.
        case goOn
        /// Something is waiting that the question did not count (saved or taken in while it
        /// showed), or the queue can no longer be read: ask again with this, nothing changed.
        case askAgain(PendingExtensionSaves)
    }

    /// The user confirmed a question that counted `warned` (`nil`: it counted no saves).
    /// Looks again under the queue's lock and retires the account only when the question
    /// warned about everything waiting now; in the same step, so nothing can be saved for
    /// it in between.
    ///
    /// The confirmation goes on record first (``confirmationRecord``). When it can't be
    /// written, the account is not retired and stays signed in, like when the retirement
    /// itself fails.
    public func confirm(_ warned: PendingExtensionSaves?) -> Confirmation {
        let warned = warned ?? PendingExtensionSaves(accountID: accountID, waiting: [], takenInBefore: takenIn())
        var now = warned
        do {
            var isOnRecord = true
            let retired = try container.retire(accountID) { waiting in
                now = Self.pending(
                    accountID: accountID, waiting: waiting, ledger: takenIn(), since: warned.takenInBefore)
                guard warned.covers(now) else { return false }
                isOnRecord = confirmationRecord?.write() ?? true
                return isOnRecord
            }
            if !isOnRecord { now.retirementFailed = true }
            return retired ? .goOn : .askAgain(now)
        } catch {
            confirmationRecord?.withdraw()
            // Permission to discard existing saves cannot cover a save made after sign-out.
            now.retirementFailed = true
            return .askAgain(now)
        }
    }
}
