import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// The pending snoozes of accounts that are not open (issue #60). A snooze exists only as a
/// notification on this device, and opening another account removes the notifications of the
/// one before, so without this a switch away and back would lose it.
///
/// **Lifetime:** in memory only, until the account is open again and its reminders can be
/// scheduled, at most until the app ends. Nothing is written to disk. Entries are dropped
/// when the account signs out or becomes restricted, and when reminders are turned off.
///
/// **Content:** IDs and times. The title, project, due date and buttons are read again from
/// the account's own data when the snooze comes back.
struct HeldSnoozes {
    private struct Entry {
        var taskID: TaskID
        /// The `fire_at` the reminder had when it was snoozed, in Unix milliseconds.
        var remindedAt: Int64
        var until: Date
    }

    private var entries: [AccountID: [ReminderID: Entry]] = [:]

    /// Adds the snoozes that name `account`. A newer snooze of a reminder replaces its older one.
    mutating func hold(_ snoozes: [SnoozedReminderRequest], of account: AccountID) {
        for snooze in snoozes where snooze.reminder.accountID == account {
            entries[account, default: [:]][snooze.reminder.reminderID] = Entry(
                taskID: snooze.taskID, remindedAt: snooze.reminder.fireAtMilliseconds, until: snooze.fireAt)
        }
    }

    mutating func keepOnly(_ accounts: Set<AccountID>) {
        entries = entries.filter { accounts.contains($0.key) }
    }

    mutating func drop(_ account: AccountID?) {
        if let account { entries[account] = nil }
    }

    mutating func dropAll() {
        entries = [:]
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
            guard let entry = held[reminder.id], entry.taskID == reminder.taskID, entry.until > now,
                let due = ReminderSelection.dueReminder(
                    reminder, task: tasks[reminder.taskID], projects: projects, moves: moves)
            else { return nil }
            let request = ReminderNotificationRequest(due, showsTitles: showsTitles, account: account)
            guard request.fireAtMilliseconds == entry.remindedAt else { return nil }
            return SnoozedReminderRequest(reminder: request, fireAt: entry.until)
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
