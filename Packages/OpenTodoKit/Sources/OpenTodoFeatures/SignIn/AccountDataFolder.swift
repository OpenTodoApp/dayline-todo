import Foundation
import OpenTodoRepository

/// The folder that holds one account's local data: `<data directory>/<account ID>/`
/// (``AccountManager/dataFolder(for:)``). Sign-out deletes the whole folder, so whatever
/// is kept here goes with the account (issue #123): the SQLite store with the outbox, the
/// Quick Add draft, the Mac's Quick Entry draft, unsaved task edits, the iPhone's ledger of Watch commands and
/// the cached profile pictures (issue #397).
public struct AccountDataFolder: Hashable, Sendable {
    /// The folder itself.
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// The account's SQLite store (``LiveRepository``).
    public var database: URL {
        url.appendingPathComponent("store.sqlite", isDirectory: false)
    }

    /// The account's cached profile pictures (issue #397): its own and those of the people
    /// it shares projects with, where ``LiveRepository`` keeps them for ``database``.
    public var avatars: URL {
        LiveRepository.avatarFolder(forDatabaseAt: database)
    }

    /// The account's Quick Add draft (``AccountQuickAddDraftStore``).
    public var quickAddDraft: URL {
        url.appendingPathComponent("QuickAdd", isDirectory: true)
            .appendingPathComponent("draft.json", isDirectory: false)
    }

    /// The account's draft of the Mac's Quick Entry panel (``AccountSession/quickEntryDraftStore``),
    /// apart from the windows' draft so the two never overwrite each other.
    public var quickEntryDraft: URL {
        url.appendingPathComponent("QuickAdd", isDirectory: true)
            .appendingPathComponent("quick-entry-draft.json", isDirectory: false)
    }

    /// The account's unsaved title, notes, subtask and comment text (``TaskEditDraftStore``).
    public var taskEditDrafts: URL {
        url.appendingPathComponent("TaskEdits", isDirectory: true)
            .appendingPathComponent("drafts.json", isDirectory: false)
    }

    /// The iPhone's ledger of the Watch commands it took in for this account
    /// (`PhoneWatchBridge`'s storage).
    public var watchCommandLedger: URL {
        url.appendingPathComponent("WatchBridge", isDirectory: true)
            .appendingPathComponent("phone-ledger.json", isDirectory: false)
    }

    /// The projects an encrypted account shows on the Watch, by ID only
    /// (``ProtectedWatchProjects``, issue #81).
    public var watchProjects: URL {
        url.appendingPathComponent("WatchBridge", isDirectory: true)
            .appendingPathComponent("projects.json", isDirectory: false)
    }

    /// The ledger of the commands the app took in from its extensions' queue for this
    /// account (``ExtensionCommandIntake``, WP-51).
    public var extensionCommandLedger: URL {
        url.appendingPathComponent("Extensions", isDirectory: true)
            .appendingPathComponent("intake-ledger.json", isDirectory: false)
    }

    /// Marks the folder of a sign-in that could not be stored because the account list was
    /// unreadable (``AccountManager/store(_:)``, issue #387): who signed in, so the launch
    /// that reads the list again does not delete the folder as left over, and the same
    /// user's next sign-in gets its data and unsent changes back. Holds no secret.
    public var unsavedSignIn: URL {
        url.appendingPathComponent("unsaved-sign-in.json", isDirectory: false)
    }

    /// Hands a file the app kept outside any account (before issue #123, the Quick Add
    /// draft and the Watch command ledger) to the account that is open now: moved to
    /// `destination` in its folder unless the account has its own copy already. Without a
    /// destination (signed out), or when the account has its own, the file is deleted, so
    /// nothing of a signed-out account stays behind.
    public static func adoptUnscopedFile(at file: URL, as destination: URL?) {
        let files = FileManager.default
        guard files.fileExists(atPath: file.path) else { return }
        if let destination, !files.fileExists(atPath: destination.path) {
            try? files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? files.moveItem(at: file, to: destination)) != nil { return }
        }
        try? files.removeItem(at: file)
    }
}

/// The files the app kept outside any account before issue #123. They go to the account that
/// opens first in a launch, encrypted or not, so that no later account can take them over.
/// An encrypted account does not offer the drafts (``AccountDrafts``): they stay unread in
/// its folder, and its sign-out deletes them (issue #81).
@MainActor
public final class UnscopedAccountFiles {
    let quickAddDraft: URL
    let quickEntryDraft: URL
    let watchCommandLedger: URL?
    private var isHandedOver = false

    public init(quickAddDraft: URL, quickEntryDraft: URL, watchCommandLedger: URL? = nil) {
        self.quickAddDraft = quickAddDraft
        self.quickEntryDraft = quickEntryDraft
        self.watchCommandLedger = watchCommandLedger
    }

    /// Moves the files to the account open in `session`, or deletes them while signed out.
    /// Once per launch. Call it when it is known which of the two it is
    /// (``AccountSession/isAccountDataPending``), and before anything reads the account's own.
    /// - Parameter isSeparateStore: the session's accounts are not the app's ordinary ones
    ///   (the Debug opt-in for encrypted sessions). The files are not theirs and stay.
    public func handOver(to session: AccountSession, isSeparateStore: Bool = false) {
        guard !isSeparateStore, !isHandedOver else { return }
        isHandedOver = true
        let folder = session.dataFolder
        AccountDataFolder.adoptUnscopedFile(at: quickAddDraft, as: folder?.quickAddDraft)
        // The Mac's Quick Entry draft followed the account only later (issue #123).
        AccountDataFolder.adoptUnscopedFile(at: quickEntryDraft, as: folder?.quickEntryDraft)
        if let watchCommandLedger {
            AccountDataFolder.adoptUnscopedFile(at: watchCommandLedger, as: folder?.watchCommandLedger)
        }
    }
}
