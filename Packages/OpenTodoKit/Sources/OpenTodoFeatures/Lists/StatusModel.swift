import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The repository's sync status, shared by every screen: the banner above lists,
/// "offline" hints in Search, and the "unavailable" state of empty lists.
@Observable
@MainActor
public final class StatusModel {
    /// The latest status, `nil` until the first one has arrived.
    public private(set) var status: RepositoryStatus?
    /// How many tasks with changes that were not sent yet were deleted because the server
    /// purged them or their shared project left the account
    /// (``Repository/purgedUnsentChanges()``, issue #299): above 0, the lists show a
    /// one-time notice until ``dismissPurgeNotice()``.
    public private(set) var purgedUnsentTasks = 0
    /// The warning that shared projects were removed from this device because a server
    /// restore ended the account's access to them (``Repository/restoreAccessNotice()``,
    /// issue #81): the lists show it until ``dismissRestoreAccessNotice(_:)``, also after a
    /// relaunch, or until the projects are back.
    public private(set) var restoreAccessNotice: RestoreAccessNotice?
    /// The notice that a move between two shared projects was stopped, so the task may be in
    /// both (``Repository/stoppedMoveNotice()``, issue #81): the lists show it until
    /// ``dismissStoppedMoveNotice(_:)``, also after a relaunch.
    public private(set) var stoppedMoveNotice: StoppedMoveNotice?
    /// The changes to projects, sections and labels that the server refused, with what the
    /// user entered (``Repository/refusedStructureChanges()``, issue #26): the lists show a
    /// notice for each until ``dismissRefusedStructureChange(_:)`` or a correction.
    public private(set) var refusedStructureChanges: [RefusedStructureChange] = []
    /// Whether the lists show everything the local copy holds (``Repository/localDataHealth()``).
    private var localData = LocalDataHealth.healthy
    /// How many unreadable tasks the user was told about and dismissed.
    private var dismissedUnreadableTasks = 0
    /// The window's structure model: the user's current rights, and entering a refused
    /// change again (``StructureModel/correct(_:name:enteredFor:)``).
    @ObservationIgnored public weak var structure: StructureModel?

    @ObservationIgnored private let repository: any Repository

    public init(repository: any Repository) {
        self.repository = repository
    }

    /// The banner to show above lists, if any. Errors that need a sign-in are left to the
    /// sign-in gate's own banner (``StatusBanner/leavingSignInToGate``, issue #123).
    public var banner: StatusBanner? { StatusBanner(status)?.leavingSignInToGate }

    /// `true` while the server can't be reached.
    public var isOffline: Bool { status?.isOffline ?? false }

    /// The one-time notice of tasks deleted with unsent changes, if any (issue #299).
    public var purgeNotice: PurgeNotice? { PurgeNotice(taskCount: purgedUnsentTasks) }

    /// What the lists cannot show of the local copy, if anything.
    public var localDataNotice: LocalDataNotice? {
        if localData.isReadFailing { return .readFailed }
        guard localData.unreadableTaskCount > dismissedUnreadableTasks else { return nil }
        return .unreadable(taskCount: localData.unreadableTaskCount)
    }

    /// The notice's action: reads the local copy again now, or dismisses the notice of
    /// damaged tasks until more of them are found.
    public func act(on notice: LocalDataNotice) {
        switch notice {
        case .readFailed: repository.retryLocalReads()
        case let .unreadable(taskCount): dismissedUnreadableTasks = max(dismissedUnreadableTasks, taskCount)
        }
    }

    /// Observes the repository's status and its notices until the calling task is
    /// cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeStatus() }
            group.addTask { await self.observePurges() }
            group.addTask { await self.observeRestoreAccess() }
            group.addTask { await self.observeStoppedMoves() }
            group.addTask { await self.observeRefusals() }
            group.addTask { await self.observeLocalData() }
        }
    }

    /// Discards what the user entered for a refused change: its notice goes, the lists
    /// keep the server's version.
    public func dismissRefusedStructureChange(_ change: RefusedStructureChange) async {
        refusedStructureChanges.removeAll { $0.id == change.id }
        await repository.dismissRefusedStructureChange(change.id)
    }

    /// Dismisses the purge notice: it shows again only after the next such purge.
    public func dismissPurgeNotice() async {
        purgedUnsentTasks = 0
        await repository.dismissPurgedUnsentChanges()
    }

    /// Dismisses the warning about shared projects lost in a server restore, in every window.
    public func dismissRestoreAccessNotice(_ notice: RestoreAccessNotice) async {
        if restoreAccessNotice == notice { restoreAccessNotice = nil }
        await repository.dismissRestoreAccessNotice(notice.id)
    }

    /// Dismisses the notice about a stopped move between shared projects, in every window.
    public func dismissStoppedMoveNotice(_ notice: StoppedMoveNotice) async {
        if stoppedMoveNotice == notice { stoppedMoveNotice = nil }
        await repository.dismissStoppedMoveNotice(notice.id)
    }

    private func observeStatus() async {
        for await status in repository.status() {
            self.status = status
        }
    }

    private func observePurges() async {
        for await count in repository.purgedUnsentChanges() where count != purgedUnsentTasks {
            purgedUnsentTasks = count
        }
    }

    private func observeRestoreAccess() async {
        for await notice in repository.restoreAccessNotice() where notice != restoreAccessNotice {
            restoreAccessNotice = notice
        }
    }

    private func observeStoppedMoves() async {
        for await notice in repository.stoppedMoveNotice() where notice != stoppedMoveNotice {
            stoppedMoveNotice = notice
        }
    }

    private func observeRefusals() async {
        for await changes in repository.refusedStructureChanges() where changes != refusedStructureChanges {
            refusedStructureChanges = changes
        }
    }

    private func observeLocalData() async {
        for await health in repository.localDataHealth() where health != localData {
            localData = health
        }
    }

    /// Retries every change that failed to sync (the banner's and rows' Retry).
    public func retryFailedChanges() async {
        await repository.retryFailed()
    }
}

/// The notice that the lists do not show everything the local copy holds.
public enum LocalDataNotice: Hashable, Sendable {
    /// The local copy cannot be read: the lists keep what they last showed. Offers Retry.
    case readFailed
    /// Tasks whose stored values are damaged are left out of the lists; the rest is shown.
    case unreadable(taskCount: Int)
}

/// The one-time notice that tasks with changes not sent yet were deleted on the server
/// (issue #299): the server purged them, or their shared project left the account. The
/// changes are gone; the notice says so once and is dismissed by the user.
public struct PurgeNotice: Hashable, Sendable {
    /// How many such tasks, at least 1.
    public var taskCount: Int

    /// `nil` for no task.
    public init?(taskCount: Int) {
        guard taskCount > 0 else { return nil }
        self.taskCount = taskCount
    }
}
