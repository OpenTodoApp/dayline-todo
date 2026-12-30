import OpenTodoCredentials
import OpenTodoModel

/// The accounts signed in on this device, for the reminders of those that are not open (issue
/// #60). `AppReminders` fills it from the ``AccountSession``. A ``ReminderCoordinator`` without
/// it schedules only the open account's (tests).
public struct ConnectedReminderAccounts: Sendable {
    /// Who is signed in at one moment.
    public struct Known: Hashable, Sendable {
        /// Every account that stays connected, the open one included. The reminder notifications
        /// of any other are removed.
        public var accounts: Set<AccountID>
        /// Those of them that are encrypted and not unlocked (issue #81). What names a task is
        /// removed, what names nothing stays, and nothing new is scheduled.
        public var locked: Set<AccountID>

        public init(accounts: Set<AccountID>, locked: Set<AccountID> = []) {
            self.accounts = accounts
            self.locked = locked
        }
    }

    /// Asked again for every plan and removal, so a sign-out counts at once. `nil` while the
    /// account list cannot be read. That says nothing about who signed out, so nobody's
    /// notifications go because of it.
    public var known: @MainActor @Sendable () -> Known?
    /// Where the reminders of the accounts that are not open can be read now. An account that is
    /// missing keeps what is scheduled. The answer can take as long as opening their databases
    /// does, so no plan and no removal waits for it.
    public var sources: @MainActor @Sendable () async -> [AccountID: any ReminderSource]

    public init(
        known: @escaping @MainActor @Sendable () -> Known?,
        sources: @escaping @MainActor @Sendable () async -> [AccountID: any ReminderSource]
    ) {
        self.known = known
        self.sources = sources
    }
}

/// Whose reminder notifications stay when the others are removed (issue #60).
struct ReminderRetention: Hashable, Sendable {
    /// The connected accounts; `nil` while the account list cannot be read, which keeps
    /// everybody's.
    var accounts: Set<AccountID>? = []
    /// Of these accounts only what holds nothing of a task stays (issue #81).
    var contentFree: Set<AccountID> = []
    /// The account that opens: its first plan schedules its notifications again.
    var opening: AccountID?

    static let nothing = ReminderRetention()

    /// A notification that names no account never stays: nothing could act on it.
    func keeps(_ request: ReminderNotificationRequest) -> Bool {
        guard let owner = request.accountID else { return false }
        if contentFree.contains(owner) { return request.isContentFree(of: owner) }
        return owner != opening && accounts?.contains(owner) ?? true
    }

    /// Whether nothing of `owner` goes, whatever it says.
    func keepsAll(of owner: AccountID) -> Bool {
        owner != opening && !contentFree.contains(owner) && accounts?.contains(owner) ?? true
    }

    /// Whether `owner` is a connected account that is not open and not encrypted: its reminders
    /// are planned from its data, and Show Task Titles alone decides about its titles. `false`
    /// as long as that is not known.
    func plans(_ owner: AccountID?, besides open: AccountID?) -> Bool {
        guard let owner, owner != open, let accounts else { return false }
        return accounts.contains(owner) && !contentFree.contains(owner)
    }
}
