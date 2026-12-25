import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository
import OpenTodoSync

/// The behaviour behind Settings on iPhone and Mac (WP-42): Sync Now, Copy Diagnostics,
/// the unsent-change count Sign Out warns about, the account's "Complete subtasks with
/// parent" switch (issue #148) and its list of apps whose links may open (issue #120). The rows themselves are
/// ``SettingsPage`` and ``UnavailableSetting``; the sync status is the shared
/// ``StatusModel``.
@Observable
@MainActor
public final class SettingsModel {
    public let platform: SettingsPlatform
    /// `true` while Sync Now runs.
    public private(set) var isSyncing = false

    /// "Complete subtasks with parent" (issue #148): on unless the account keeps open
    /// subtasks when their parent is completed (``Repository/keepsOpenSubtasks()``). On,
    /// the default, until ``followCompleteSubtasks()`` has read the account's choice.
    public private(set) var completesSubtasksWithParent = true

    /// The apps whose links may open (issue #120), on the Privacy page.
    public let appLinks: AppLinksModel

    @ObservationIgnored private let repository: any Repository
    /// Writes of the switch (``setCompletesSubtasksWithParent(_:)``) still running.
    @ObservationIgnored private var switchWritesInFlight = 0
    /// Counts up when a write of the switch starts and when it ends. A value that
    /// ``followCompleteSubtasks()`` receives on a subscription made before the latest
    /// count was read before or during that write, so it may be older than the switch.
    @ObservationIgnored private var switchWriteGeneration = 0

    public init(repository: any Repository, platform: SettingsPlatform) {
        self.repository = repository
        self.platform = platform
        appLinks = AppLinksModel(repository: repository)
    }

    /// The account's live repository, `nil` on fixture data. A window's repository filters
    /// by workspace (issue #196); Sync Now runs on the account's own.
    private var live: LiveRepository? { repository.unscoped as? LiveRepository }

    /// Whether Sync Now can run: only a live account syncs. On fixture data the row is
    /// hidden, because there is nothing to sync with.
    public var canSyncNow: Bool { live != nil }

    /// The encrypted account transport and fixture data have no parsing route.
    public var offersServerRecognition: Bool { repository.supportsServerQuickAddParsing }

    /// Syncs now through the account's sync engine: a full run (send the outbox and pull
    /// every change), the same as pull to refresh and ⌘R, and waits for it. Failures show
    /// in the sync status, as for every other run; nothing local is lost. Does nothing
    /// while a Sync Now runs or on fixture data.
    public func syncNow() async {
        guard let live, !isSyncing else { return }
        isSyncing = true
        defer { isSyncing = false }
        await live.refresh()
    }

    /// Follows the account's choice for ``completesSubtasksWithParent`` (changed here, in
    /// the web app or on another device) until the calling task is cancelled.
    ///
    /// A value is read when the repository changes and arrives a moment later, so one read
    /// before the switch was written can arrive after it and would turn the switch back
    /// until the next value. So values are ignored while a write of the switch runs, and a
    /// value that arrives on a subscription made before a write started or ended is dropped
    /// with its subscription; a new subscription reads the value as it is after the write.
    public func followCompleteSubtasks() async {
        while !Task.isCancelled {
            let generation = switchWriteGeneration
            var outdated = false
            for await keeps in repository.keepsOpenSubtasks() {
                guard generation == switchWriteGeneration else {
                    outdated = true
                    break
                }
                guard switchWritesInFlight == 0 else { continue }
                completesSubtasksWithParent = !keeps
            }
            guard outdated else { return }
        }
    }

    /// Turns "Complete subtasks with parent" on or off: the switch shows the new state at
    /// once, and the account's choice is written (``Repository/setKeepsOpenSubtasks(_:)``),
    /// which applies offline too and reaches the other devices through sync. When it cannot
    /// be stored, the switch goes back.
    /// - Returns: The write, for tests to wait on.
    @discardableResult
    public func setCompletesSubtasksWithParent(_ on: Bool) -> Task<Void, Never> {
        let previous = completesSubtasksWithParent
        completesSubtasksWithParent = on
        switchWritesInFlight += 1
        switchWriteGeneration += 1
        let repository = repository
        return Task {
            defer {
                switchWritesInFlight -= 1
                switchWriteGeneration += 1
            }
            do {
                try await repository.setKeepsOpenSubtasks(!on)
            } catch {
                if completesSubtasksWithParent == on { completesSubtasksWithParent = previous }
            }
        }
    }

    /// The changes Sign Out would lose, read fresh from the store (the status stream's
    /// count can be a moment old): pending, failed and refused ones
    /// (``LiveRepository/unsentChangeCount()``, issue #154). Falls back to `status`.
    public func unsentChangeCount(status: RepositoryStatus?) async -> Int {
        if let live, let count = try? await live.unsentChangeCount() {
            return count
        }
        return status?.pendingChangeCount ?? 0
    }

    /// The text of Copy Diagnostics (``SettingsDiagnostics``).
    public func diagnostics(
        app: SettingsDiagnostics.AppInfo,
        account: SignedInAccount?,
        accountStatus: SignInAgainReason?,
        status: RepositoryStatus?,
        liveUpdatesConnected: Bool? = nil,
        signIn: SettingsDiagnostics.SignIn? = nil,
        now: Date = Date()
    ) async -> String {
        var syncDiagnostics: [SyncDiagnostic] = []
        var rejected: [RejectedChange] = []
        if let live {
            syncDiagnostics = await live.diagnostics().map { diagnostic in
                switch diagnostic {
                case let .sync(sync): sync
                }
            }
            rejected = (try? await live.rejectedChanges()) ?? []
        }
        return SettingsDiagnostics(
            app: app, account: account, accountStatus: accountStatus, status: status,
            syncDiagnostics: syncDiagnostics, rejectedChanges: rejected, isLive: live != nil,
            liveUpdatesConnected: liveUpdatesConnected, signIn: signIn, quickAddParseFailures: await live?.quickAddParseFailures ?? [:],
            generatedAt: now
        ).text
    }
}
