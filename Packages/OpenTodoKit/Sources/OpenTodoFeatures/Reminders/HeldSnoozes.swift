import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// The pending snoozes of accounts that are not open (issue #60). A snooze exists only as a
/// notification on this device, and opening another account removes the notifications of the
/// one before, so without this a switch away and back would lose it.
///
/// **Lifetime:** until the account is open again and its reminders can be scheduled, also
/// across a restart of the app (``HeldSnoozeFiles``; in memory only without them). Entries are
/// dropped when their time has passed, when the account signs out or becomes restricted, and
/// when reminders are turned off.
///
/// **Content:** IDs and times. The title, project, due date and buttons are read again from
/// the account's own data when the snooze comes back.
struct HeldSnoozes {
    private var entries: [AccountID: [ReminderID: HeldSnooze]] = [:]
    private var files: HeldSnoozeFiles?
    /// The accounts whose file was read. From then on ``entries`` is what counts.
    private var loaded: Set<AccountID> = []
    /// Everything was dropped before ``files`` was known (reminders turned off while the
    /// account was still opening).
    private var clearsFiles = false

    /// Keeps the snoozes in `files` from now on.
    mutating func use(_ files: HeldSnoozeFiles) {
        self.files = files
        guard clearsFiles else { return }
        clearsFiles = false
        files.removeAll()
    }

    /// Reads what earlier launches held of `accounts`, once per account.
    mutating func load(_ accounts: Set<AccountID>) {
        guard let files else { return }
        for account in accounts where loaded.insert(account).inserted {
            for snooze in files.load(account) where entries[account]?[snooze.reminderID] == nil {
                entries[account, default: [:]][snooze.reminderID] = snooze
            }
        }
    }

    /// Adds the snoozes that name `account`. A newer snooze of a reminder replaces its older one.
    mutating func hold(_ snoozes: [SnoozedReminderRequest], of account: AccountID) {
        let own = snoozes.filter { $0.reminder.accountID == account }
        guard !own.isEmpty else { return }
        for snooze in own {
            entries[account, default: [:]][snooze.reminder.reminderID] = HeldSnooze(
                reminderID: snooze.reminder.reminderID, taskID: snooze.taskID,
                remindedAt: snooze.reminder.fireAtMilliseconds,
                until: Int64((snooze.fireAt.timeIntervalSince1970 * 1_000).rounded()))
        }
        save(account)
    }

    /// Drops the snoozes of every other account, their files included.
    mutating func keepOnly(_ accounts: Set<AccountID>) {
        entries = entries.filter { accounts.contains($0.key) }
        files?.removeAll(except: accounts)
    }

    mutating func drop(_ account: AccountID?) {
        guard let account else { return }
        entries[account] = nil
        save(account)
    }

    mutating func dropExpired(at now: Date) {
        for (account, held) in entries {
            let ahead = held.filter { $0.value.untilDate > now }
            guard ahead.count != held.count else { continue }
            entries[account] = ahead
            save(account)
        }
    }

    mutating func dropAll() {
        entries = [:]
        clearsFiles = files == nil
        files?.removeAll()
    }

    private func save(_ account: AccountID) {
        let held = entries[account, default: [:]].values.sorted { $0.reminderID < $1.reminderID }
        files?.save(held, of: account)
    }

    /// The snoozes of `account` to schedule again: still ahead of `now`, and about a reminder
    /// that `snapshot` still has for the same task and firing time and that still fires
    /// (``ReminderSelection/fires(_:task:projects:)``). A completed task, a dismissed or moved
    /// reminder and an occurrence that is over are left out.
    func returning(
        to account: AccountID?, in snapshot: ReminderSnapshot, now: Date, showsTitles: Bool,
        moves: ReminderMovePolicy?
    ) -> [SnoozedReminderRequest] {
        guard let account, let held = entries[account] else { return [] }
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return snapshot.reminders.compactMap { reminder in
            guard let entry = held[reminder.id], entry.taskID == reminder.taskID, entry.untilDate > now,
                let due = ReminderSelection.dueReminder(
                    reminder, task: tasks[reminder.taskID], projects: projects, moves: moves)
            else { return nil }
            let request = ReminderNotificationRequest(due, showsTitles: showsTitles, account: account)
            guard request.fireAtMilliseconds == entry.remindedAt else { return nil }
            return SnoozedReminderRequest(reminder: request, fireAt: entry.untilDate)
        }
    }
}

extension ReminderCoordinator {
    /// The accounts of `session` whose snoozes may wait for their return: signed in on this
    /// device and not encrypted. At a sign-out the session takes the account off its list
    /// before it closes the repository, so that account is not among them.
    /// - Parameter disclosesOpenAccount: `false` while the privacy policy withholds or redacts
    ///   the open account's content.
    public static func snoozeHolders(in session: AccountSession?, disclosesOpenAccount: Bool) -> Set<AccountID> {
        guard let session else { return [] }
        var holders = Set(session.enrolledAccounts.filter { $0.account.encryptionEnabled != true }.map(\.id))
        if !disclosesOpenAccount || session.contentExposure == .restricted, let open = session.account?.id {
            holders.remove(open)
        }
        return holders
    }
}
