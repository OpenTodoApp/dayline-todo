import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// One pending snooze of an account that is not open: IDs, times and the button, nothing a person
/// wrote.
struct HeldSnooze: Hashable, Sendable, Codable {
    var reminderID: ReminderID
    var taskID: TaskID
    /// The `fire_at` the reminder had when it was snoozed, in Unix milliseconds.
    var remindedAt: Int64
    /// When the snooze fires, in Unix milliseconds.
    var until: Int64
    /// The button that snoozed it (issue #44). `nil`, and not in the file, for a snooze of a build
    /// that did not record it.
    var choice: ReminderSnoozeChoice?

    var untilDate: Date { Date(timeIntervalSince1970: Double(until) / 1_000) }
}

/// Where ``HeldSnoozes`` outlive the app (issue #60): one small JSON file per account in its
/// ``AccountDataFolder``, next to the database that holds the same reminders. It is protected
/// like that database, stays out of backups with the folder and is deleted with it at
/// sign-out. The folder says whose it is; the file does not name the account.
///
/// A missing or damaged file reads as no snoozes. The account folder itself is never created,
/// so a late write cannot bring a signed-out account's folder back.
public struct HeldSnoozeFiles: Sendable {
    /// The folder that holds one folder per account.
    let directory: URL

    init(directory: URL) {
        self.directory = directory
    }

    /// The files beside the open account's. `nil` without a session or a data folder (fixture
    /// data), while no account is open, and while the account list cannot be read: it then
    /// says nothing about who signed out, and no file may be deleted because of it.
    @MainActor
    public init?(session: AccountSession?) {
        guard let session, session.integrationAccounts != nil, let folder = session.dataFolder else { return nil }
        self.init(directory: folder.url.deletingLastPathComponent())
    }

    func url(for account: AccountID) -> URL {
        AccountDataFolder(url: directory.appendingPathComponent(account.rawValue, isDirectory: true)).heldSnoozes
    }

    func load(_ account: AccountID) -> [HeldSnooze] {
        guard let data = try? Data(contentsOf: url(for: account)),
            let stored = try? JSONDecoder().decode(Stored.self, from: data), stored.version == Self.version
        else { return [] }
        return stored.snoozes
    }

    /// Replaces what is kept of `account`; without snoozes there is no file.
    func save(_ snoozes: [HeldSnooze], of account: AccountID) {
        let file = url(for: account)
        guard !snoozes.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        guard let data = try? JSONEncoder().encode(Stored(version: Self.version, snoozes: snoozes)) else { return }
        // Fails when the folder exists already or the account folder is gone; the write then
        // works or fails with it.
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
        #if os(iOS) || os(watchOS)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        #else
        try? data.write(to: file, options: .atomic)
        #endif
    }

    /// Deletes the files of all accounts but `accounts`, also of those that were not open
    /// since the app started.
    func removeAll(except accounts: Set<AccountID> = []) {
        let disk = FileManager.default
        let folders = (try? disk.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for account in folders.map({ AccountID(rawValue: $0.lastPathComponent) }) where !accounts.contains(account) {
            try? disk.removeItem(at: url(for: account))
        }
    }

    private static let version = 1

    private struct Stored: Codable {
        var version: Int
        var snoozes: [HeldSnooze]
    }
}

extension AccountDataFolder {
    /// The account's snoozes that wait for its return (``HeldSnoozeFiles``): IDs, times and the
    /// buttons used.
    public var heldSnoozes: URL {
        url.appendingPathComponent("Notifications", isDirectory: true)
            .appendingPathComponent("held-snoozes.json", isDirectory: false)
    }
}
