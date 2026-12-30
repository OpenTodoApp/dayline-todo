import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import Synchronization

/// What one intake did (``ExtensionCommandIntake/takeIn()``).
public struct ExtensionIntakeReport: Hashable, Sendable {
    /// Commands stored in the account's database now (to be sent with the next sync).
    public var stored: [CommandID] = []
    /// Completions whose task was stored but not every subtask of its plan (issue #37,
    /// audit 4): the command stays queued, and a later intake stores only what the plan
    /// still has to store.
    public var partiallyStored: [CommandID] = []
    /// Commands taken in before (a repeated intake after a crash): removed, nothing written.
    public var alreadyTakenIn: [CommandID] = []
    /// Commands that can never be applied (another account's, an unknown or repeating task,
    /// an empty title): removed, nothing written.
    public var dropped: [CommandID] = []
    /// Old shares that need a shorter title or note. They remain queued for editing. Also a
    /// sealed share whose text an encrypted account can't send; it stays sealed.
    public var needsEditing: [CommandID] = []
    /// Shares saved to a workspace the account no longer has (issue #60). They remain queued
    /// until the user picks another Inbox of the account; none is picked for them.
    public var needsDestination: [CommandID] = []
    /// New tasks for a workspace that the server of an account that is not open could not confirm
    /// now (issue #60). They remain queued for the next intake, and hold nothing else back.
    public var unconfirmed: [CommandID] = []
    /// Sealed shares (issue #81) that the account's key does not open: sealed to an earlier key,
    /// or damaged. They stay where they are, and sign-out counts and removes them.
    public var unopened: [CommandID] = []
    /// `true` when the intake stopped at a command it could not store (the database or the
    /// ledger could not be written, or the ledger could not be read); that command and the
    /// ones after it stay queued for the next intake.
    public var stoppedEarly = false

    public init() {}

    /// Something was written: the app should sync.
    public var hasChanges: Bool { !stored.isEmpty || !partiallyStored.isEmpty }
}

/// The app's side of the extensions' queue (WP-51; docs/architecture.md, "Widgets and
/// extensions"): takes in the commands that the widget (a completion, or the reopen of one,
/// audit G-3) and the Share extension (a new task) queued in the App Group folder and
/// performs them on the account's repository, so they are stored, synced and undone like
/// any other change. An extension never sends anything. The widget's commands and the shares
/// are kept in two folders (audit R7); the intake reads both as one queue, in order, and moves
/// an earlier build's widget completions out of the shares' folder
/// (``SharedContainer/moveLegacyCompletions()``).
///
/// **Exactly once.** Each queued command becomes a ``Command`` with the queued command's ID
/// (for a completion, the task's own command; its subtasks' commands get IDs of their own).
/// The order per command is: perform, record its ID in the account's ledger (on disk, in
/// the account's data folder), remove the file. So:
/// - a command taken in before is recognised by the ledger and only its file is removed;
/// - should the app stop between performing and recording, the repository recognises the
///   repeated command ID while its ops are queued, a created task by its task ID (generated
///   in the extension), also once the user deleted it, a completion by the task being
///   completed already, and a reopen (audit G-3) by the task being open already;
/// - a command that could not be stored stays queued, and so do the ones after it, so the
///   commands are applied in the order they were made;
/// - the ledger lists only commands taken in completely, and the file goes only after the
///   ledger on disk lists it (audit 1): the sign-out question finds every save in one of them.
///
/// **A completion with subtasks** (audit 4) is more than one write. Before the first one,
/// its plan is written to the ledger (``ExtensionCompletionPlan``): the task's completion
/// under the queued command's ID, then those of the subtasks open then, each with an ID of
/// its own. Without the plan on disk nothing is written. Until every completion of the plan
/// is stored, the command stays queued, and every later intake, also after a restart, goes
/// on with that plan: a completion the repository knows by its ID was stored before (and
/// may have been undone since), so it is never written twice; a subtask added since is not
/// in the plan, one completed, deleted or moved away since is left as it is, and so is
/// every subtask once the task was reopened, or once the account keeps open subtasks
/// (``Repository/keepsOpenSubtasks()``, as set now).
///
/// **Only the open account.** A command of another account is never taken in. It is removed
/// only once that account signed out on this device (``SharedContainer/isRetired(_:)``):
/// until then the account may be enrolled and open again later, and its saves wait for it
/// (issue #60).
/// An intake whose account signed out stops (audit 1): one still running after a sign-out or
/// an account switch never takes the next account's saves away. The app runs no intake while
/// signed out; sign-out removes the account's commands.
///
/// **An account switch.** The account stays enrolled, so nothing is retired: the app closes
/// the intake instead (``close()``). It finishes a write already handed to the repository
/// (and notes it in the ledger), starts no other, and leaves the rest queued. The next
/// intake is made `after` it and waits for that, so an account opened again never has two
/// intakes with ledgers of their own.
///
/// **A share saved to a picked Inbox** (issue #60, ``ExtensionCommand/destination``) goes to that
/// workspace of its account and nowhere else. The workspace is looked up again here. When it is
/// gone the share stays queued, holds nothing else back, and is offered for review with the
/// account's other workspaces (``shareForReview``, ``workspacesForReview``). The server takes a
/// task for a deleted workspace, and it then shows in the default Inbox. So for any workspace but
/// the default one, which can't be deleted, `checkWorkspaces` first asks the server, once in a pass.
///
/// **An account that is not open** can have an intake too, made with `whileClosed`
/// (``ShareCapture``). It takes in only shares saved to a picked Inbox of that account, and asks
/// before each one whether the account may still be written to. Everything else in the queue
/// waits for the account's return, as before. A workspace its server did not confirm waits too
/// (``ExtensionIntakeReport/unconfirmed``). In the open account the share is then stored like a task
/// typed in its window: the user sees it there while offline.
///
/// A task from Siri or Shortcuts can be in the queue as such a share, with its due date
/// (``AccountSession/store(_:in:for:mayWrite:)``).
///
/// **An encrypted account** (issue #81) has an intake only while it is verified and unlocked,
/// made with a ``SealedShareReader``. It takes in that account's sealed shares and nothing else:
/// the plain queue stays as it is. A share is opened in memory, stored in the account's
/// encrypted database, noted in the ledger by its ID and then removed, in the same order as
/// above; its text goes nowhere else, not into ``shareForReview`` either. The session is asked
/// again before each one. What an extension saved as plain text before the app learned of the
/// encryption is listed in ``earlierSaves`` and otherwise left alone: a share is stored only when
/// the user asks for that very one (``addEarlierShare(_:with:destination:)``), a widget's change
/// never, and both go when the user says so (``discardEarlierSaves(_:)``).
public actor ExtensionCommandIntake {
    private let container: SharedContainer
    private let accountID: String
    private let repository: any Repository
    private let ledgerFile: URL?
    /// Opens an encrypted account's sealed shares; `nil` for the plain queue of any other.
    private let sealedShares: SealedShareReader?
    private var ledger: ExtensionCommandLedger
    /// `false` while the ledger file is there but could not be read (data protection, an I/O
    /// error): nothing is taken in then, and the file, which may hold plans and the IDs taken
    /// in, is never replaced.
    private var hasReadLedger: Bool
    private let now: @Sendable () -> Date
    /// Set by ``close()``, from outside the actor, so it counts at once.
    nonisolated private let closed = Mutex(false)
    /// The intakes before this one, until the first pass waited for them.
    private var previous: [ExtensionCommandIntake]
    /// For an account that is not open: whether a share may still be stored for it.
    private let whileClosed: (@MainActor @Sendable () -> Bool)?
    /// Whether an earlier share that was taken in before may go, or the user is at it.
    private let letGo: (@MainActor @Sendable (ExtensionCommand) -> Bool)?
    /// Asks the server for its workspaces; `false` when it did not answer.
    private let checkWorkspaces: (@MainActor @Sendable () async -> Bool)?
    /// What ``checkWorkspaces`` said in this pass, or for the earlier share being saved; `nil`
    /// before it was asked.
    private var workspacesAreCurrent: Bool?
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    /// The earlier shares being stored for the user now (``addEarlierShare(_:with:destination:)``).
    private var adding: Set<CommandID> = []
    private var isRunning = false
    private var runAgain = false
    /// The calls that came while an intake ran: they wait for its extra pass and get its report.
    private var followers: [CheckedContinuation<ExtensionIntakeReport, Never>] = []

    /// - Parameters:
    ///   - container: the shared folder.
    ///   - accountID: the open account's ID (``SharedAccount/id``).
    ///   - repository: the open account's repository.
    ///   - ledgerFile: where the IDs taken in are kept (``AccountDataFolder/extensionCommandLedger``);
    ///     `nil` keeps them in memory (tests).
    ///   - sealedShares: for an unlocked encrypted account (issue #81), what opens its shares:
    ///     the intake then takes in these only. `nil` takes in the plain queue.
    ///   - previous: the intake the app closed before this one, of any account. The first
    ///     pass waits until it is done, then reads the ledger file again.
    ///   - other: the latest one for an account that was not open (``ShareCapture``), which the
    ///     first pass waits for too: it may be this account's.
    ///   - whileClosed: for an account that is not open: whether it still may be written to. The
    ///     intake then takes in only shares saved to a picked Inbox of `accountID`.
    ///   - letGo: with `sealedShares`, asked before one of ``earlierSaves`` is removed because it was
    ///     taken in before (``ShareReview/letGo(of:)``). `nil` removes it.
    ///   - checkWorkspaces: brings the account's workspaces in `repository` up to date, within a
    ///     limited time (``AccountSession/hasCurrentWorkspaces(_:)``). Asked before a share is
    ///     stored in one that is not the default. `nil` when there is nothing to ask.
    public init(
        container: SharedContainer, accountID: String, repository: any Repository, ledgerFile: URL?,
        sealedShares: SealedShareReader? = nil, after previous: ExtensionCommandIntake? = nil,
        and other: ExtensionCommandIntake? = nil, whileClosed: (@MainActor @Sendable () -> Bool)? = nil,
        letGo: (@MainActor @Sendable (ExtensionCommand) -> Bool)? = nil,
        checkWorkspaces: (@MainActor @Sendable () async -> Bool)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.container = container
        self.accountID = accountID
        self.repository = repository
        self.ledgerFile = ledgerFile
        self.sealedShares = sealedShares
        self.previous = [previous, other].compactMap(\.self)
        self.whileClosed = whileClosed
        self.letGo = letGo
        self.checkWorkspaces = checkWorkspaces
        self.now = now
        var ledger = ExtensionCommandLedger()
        var hasReadLedger = true
        switch ledgerFile.map(ExtensionCommandLedger.read(from:)) {
        case let .loaded(stored)?: ledger = stored
        case .unreadable?: hasReadLedger = false
        // A damaged file can never be read: it is replaced, as before.
        case .missing?, .damaged?, nil: break
        }
        ledger.prune(now: now())
        self.ledger = ledger
        self.hasReadLedger = hasReadLedger
    }

    /// Takes in every queued command, oldest first, and returns once they are stored (or the
    /// intake stopped at one it could not store).
    ///
    /// A call while an intake runs is folded into one more pass of the running intake, and
    /// returns with it, with the report of both (audit VC-2): the background flush, for
    /// example, syncs right after this returns, so it must not return before the commands
    /// queued meanwhile are stored.
    @discardableResult
    public func takeIn() async -> ExtensionIntakeReport {
        if isRunning {
            runAgain = true
            return await withCheckedContinuation { followers.append($0) }
        }
        isRunning = true
        await waitForPrevious()
        var report = ExtensionIntakeReport()
        repeat {
            runAgain = false
            await pass(into: &report)
        } while runAgain && !report.stoppedEarly
        // No suspension from the last check of `runAgain` to here: a later call starts a
        // new intake.
        isRunning = false
        let waiting = followers
        followers.removeAll()
        for follower in waiting { follower.resume(returning: report) }
        resumeIdleWaiters()
        return report
    }

    /// The account is no longer the open one (a switch) or accepts no writes now: from here
    /// on nothing more is written, and what is not taken in yet stays queued. A write the
    /// repository already has finishes and is noted. Never opened again; the account's
    /// return gets a new intake.
    nonisolated public func close() {
        closed.withLock { $0 = true }
    }

    nonisolated private var isClosed: Bool { closed.withLock { $0 } }

    /// Whether this intake may still write: open, and its account not signed out.
    private var mayWrite: Bool { !isClosed && !container.isRetired(accountID) }

    /// Returns once no pass runs and no share is being added, also none of the intakes before
    /// this one.
    func waitUntilIdle() async {
        while isRunning || !adding.isEmpty {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
        for intake in previous { await intake.waitUntilIdle() }
    }

    private func resumeIdleWaiters() {
        guard !isRunning, adding.isEmpty else { return }
        let idle = idleWaiters
        idleWaiters.removeAll()
        for waiter in idle { waiter.resume() }
    }

    /// Before the first pass: the previous intake may be of the same account (switched away
    /// and back) and still noting its last write, so the ledger is read after it.
    private func waitForPrevious() async {
        guard !previous.isEmpty else { return }
        for intake in previous { await intake.waitUntilIdle() }
        previous = []
        if ledgerFile != nil { hasReadLedger = false }
    }

    /// The IDs of every command taken in, oldest first (tests, diagnostics).
    public var takenInCommandIDs: [CommandID] { ledger.entries.map(\.id) }

    /// Only the oldest draft is presented. A successful edit starts another pass.
    /// Keep the text out of the report, which is also used for diagnostics.
    public private(set) var shareForReview: ExtensionCommand?
    /// The Inboxes to pick from when the workspace of ``shareForReview`` is gone: the account's
    /// workspaces, empty on a server that has none now. `nil` when the share needs no new one.
    public private(set) var workspacesForReview: [Workspace]?

    /// - Parameter destination: the Inbox the user picked instead of one that is gone; it has to
    ///   be one of ``workspacesForReview``.
    public func reviseShare(
        _ original: ExtensionCommand, with draft: SharedTaskDraft, destination: ExtensionCommand.Destination? = nil
    ) throws -> Bool {
        guard !isClosed, shareForReview == original, Self.isOffered(destination, among: workspacesForReview),
            try container.reviseShare(original, for: accountID, with: draft, destination: destination)
        else { return false }
        shareForReview = nil
        workspacesForReview = nil
        return true
    }

    /// Whether `destination` answers what the share under review needs.
    private static func isOffered(
        _ destination: ExtensionCommand.Destination?, among workspaces: [Workspace]?
    ) -> Bool {
        guard let workspaces else { return destination == nil }
        guard let destination else { return false }
        guard let workspace = destination.workspaceID else { return workspaces.isEmpty }
        return workspaces.contains { $0.id == workspace }
    }

    /// A call came while an intake ran: the running intake takes one more pass (tests).
    var hasFollowUpPass: Bool { runAgain }

    private func pass(into report: inout ExtensionIntakeReport) async {
        shareForReview = nil
        workspacesForReview = nil
        workspacesAreCurrent = nil
        report.needsEditing.removeAll()
        report.needsDestination.removeAll()
        report.unconfirmed.removeAll()
        report.unopened.removeAll()
        guard !isClosed, readLedgerIfNeeded() else {
            earlierSaves = nil
            report.stoppedEarly = true
            return
        }
        if let sealedShares {
            await passSealed(with: sealedShares, into: &report)
            earlierSaves = await lookForEarlierSaves(with: sealedShares, into: &report)
            return
        }
        // An earlier build's widget completions leave the shares' folder, so the widget never
        // has to open a share again (audit R7). Once done, this reads one small file; a move
        // that could not finish is tried again by the next pass. Nothing is taken in twice:
        // both folders are one queue.
        if whileClosed == nil { container.moveLegacyCompletions() }
        for command in container.queuedCommands() {
            // Signed out (or switched) while this intake ran: nothing more, not even another
            // account's command is touched (audit 1).
            guard !container.isRetired(accountID) else { return }
            guard !isClosed else {
                report.stoppedEarly = true
                return
            }
            guard command.accountID == accountID else {
                // An enrolled account's command waits for its return (issue #60).
                if whileClosed == nil, container.removeCommandOfSignedOutAccount(command) {
                    report.dropped.append(command.id)
                }
                continue
            }
            // A widget's change, or a share saved before there was a choice: only once it is open.
            guard whileClosed == nil || command.isBoundShare else { continue }
            if ledger.contains(command.id) {
                // Only once the ledger on disk knows it (a write that failed before): the
                // sign-out question finds every save in the queue or in that file (audit 1).
                if persistLedger() { container.removeCommand(ifMatching: command) }
                report.alreadyTakenIn.append(command.id)
                continue
            }
            let outcome = await perform(command)
            guard !container.isRetired(accountID) else { return }
            if isClosed, outcome != .stored, outcome != .partiallyStored {
                // Closed meanwhile: only a write that happened counts. Whatever else was
                // found may come from a repository that is closing.
                report.stoppedEarly = true
                return
            }
            switch outcome {
            case .needsEditing:
                // Never discard an older share as refused or block unrelated saves.
                if shareForReview == nil { shareForReview = command }
                report.needsEditing.append(command.id)
            case let .needsDestination(workspaces):
                if shareForReview == nil {
                    shareForReview = command
                    workspacesForReview = workspaces
                }
                report.needsDestination.append(command.id)
            case .unconfirmed:
                report.unconfirmed.append(command.id)
            case .stored:
                // No suspension from here to the removal: the ledger is on disk before the
                // file goes, and the file stays when it could not be written.
                ledger.record(command.id, at: now())
                if persistLedger() { container.removeCommand(ifMatching: command) }
                report.stored.append(command.id)
            case .nothingToDo:
                ledger.record(command.id, at: now())
                if persistLedger() { container.removeCommand(ifMatching: command) }
                report.alreadyTakenIn.append(command.id)
            case .refused:
                if ledger.forgetPlan(command.id) { persistLedger() }
                container.removeCommand(ifMatching: command)
                report.dropped.append(command.id)
            case .partiallyStored:
                // The task's own completion is stored, in order with the commands after it;
                // the file stays for what its plan still has to store.
                report.partiallyStored.append(command.id)
            case .notStored:
                report.stoppedEarly = true
                return
            }
        }
        if whileClosed == nil { forgetPlansOfRemovedCommands() }
    }

    /// The sealed shares of the unlocked account, oldest first (issue #81). As ``pass(into:)``
    /// does it: perform, record in the ledger on disk, remove the file.
    private func passSealed(with reader: SealedShareReader, into report: inout ExtensionIntakeReport) async {
        guard reader.accountID == accountID else { return }
        var waiting: [SealedShare] = []
        for share in container.sealedShares(for: accountID) {
            guard ledger.contains(share.id) else {
                waiting.append(share)
                continue
            }
            // Taken in before the app stopped, or delivered twice: known by its ID alone.
            if persistLedger() { container.removeSealedShare(ifMatching: share) }
            report.alreadyTakenIn.append(share.id)
        }
        guard !waiting.isEmpty else { return }
        // The key is read for this pass and dropped with it.
        guard mayWrite, let open = await reader.opener(repository) else {
            report.stoppedEarly = true
            return
        }
        var opened: [(share: SealedShare, command: ExtensionCommand)] = []
        for share in waiting {
            if let command = open(share) {
                opened.append((share: share, command: command))
            } else {
                report.unopened.append(share.id)
            }
        }
        opened.sort { ($0.command.issuedAt, $0.command.id) < ($1.command.issuedAt, $1.command.id) }
        for (share, command) in opened {
            guard !container.isRetired(accountID) else { return }
            // Locked, or another account opened, while this pass ran: nothing more is stored.
            guard await reader.isUnlocked(repository), !isClosed else {
                report.stoppedEarly = true
                return
            }
            let outcome = await perform(command)
            guard !container.isRetired(accountID) else { return }
            if isClosed, outcome != .stored {
                report.stoppedEarly = true
                return
            }
            switch outcome {
            case .stored, .nothingToDo:
                // No suspension from here to the removal, as for the plain queue.
                ledger.record(command.id, at: now())
                if persistLedger() { container.removeSealedShare(ifMatching: share) }
                if outcome == .stored {
                    report.stored.append(command.id)
                } else {
                    report.alreadyTakenIn.append(command.id)
                }
            // A sealed share names no workspace.
            case .needsEditing, .needsDestination:
                report.needsEditing.append(command.id)
            case .refused:
                container.removeSealedShare(ifMatching: share)
                report.dropped.append(command.id)
            case .notStored, .partiallyStored, .unconfirmed:
                report.stoppedEarly = true
                return
            }
        }
    }

    // MARK: - Saved before the encryption

    /// What waits for the user's decision on an unlocked encrypted account (issue #81), as the last
    /// pass found it. `nil` when it could not tell, for example because the account was locked
    /// meanwhile, and for every other account.
    public private(set) var earlierSaves: EarlierSaves?

    /// Lists the account's own plain text entries and stores none of them. One that was taken in
    /// before is known by its ID or its task, as in the plain queue, and only its file goes. It stays
    /// listed while the user is at it (``mayGo(_:)``).
    private func lookForEarlierSaves(
        with reader: SealedShareReader, into report: inout ExtensionIntakeReport
    ) async -> EarlierSaves? {
        guard reader.accountID == accountID, await reader.isUnlocked(repository), mayWrite,
            let waiting = container.waitingCommands(for: accountID)
        else { return nil }
        var saves = EarlierSaves()
        do {
            for command in waiting {
                if try await wasTakenIn(command), await mayGo(command) {
                    guard mayWrite else { return nil }
                    settle(command)
                    report.alreadyTakenIn.append(command.id)
                    continue
                }
                switch command.action {
                case .create:
                    saves.shares.append(command)
                case let .complete(id), let .reopen(id):
                    let task = try await repository.currentTask(id)
                    saves.widgetChanges.append(EarlierWidgetChange(command: command, task: EarlierWidgetChange.TaskNow(task)))
                }
            }
        } catch {
            return nil
        }
        // Only by the list on this device: the entry may wait for weeks. The server is asked when
        // the user saves it (``addEarlierShare(_:with:destination:)``).
        if let picked = saves.shares.first?.destination?.workspaceID,
            case let .gone(workspaces) = await placement(in: picked)
        {
            saves.workspaces = workspaces
        }
        // Locked, or another account opened, during the reads: none of it is shown.
        guard await reader.isUnlocked(repository), mayWrite else { return nil }
        // Added by the user during the reads.
        if let first = saves.shares.first, ledger.contains(first.id) { saves.workspaces = nil }
        saves.shares.removeAll { ledger.contains($0.id) }
        return saves
    }

    /// Whether an earlier intake performed `command` as a whole, also when it could not note that.
    private func wasTakenIn(_ command: ExtensionCommand) async throws -> Bool {
        if ledger.contains(command.id) { return true }
        if case .create = command.action {
            if try await repository.currentTask(command.taskID) != nil { return true }
        } else if ledger.plan(command.id) != nil || ledger.isUnfinished(command.id) {
            // Some of its subtasks are still open.
            return false
        }
        switch try await repository.commandSyncStateSnapshot(command.id) {
        case .pending, .sent, .confirmed, .failed, .cancelled: return true
        case .unknown, .rejected: return false
        }
    }

    /// Whether an entry that was taken in before can be removed unseen. What the user changed in it
    /// would vanish with it: ``addEarlierShare(_:with:destination:)`` tells them first.
    private func mayGo(_ command: ExtensionCommand) async -> Bool {
        // Their own save was stored and noted. Only the file could not be removed yet.
        if ledger.contains(command.id) { return true }
        if let letGo, mayWrite, !(await letGo(command)) { return false }
        return !adding.contains(command.id)
    }

    /// Notes `command` as taken in, then removes its file, as after every other one.
    private func settle(_ command: ExtensionCommand) {
        ledger.record(command.id, at: now())
        if persistLedger() { container.removeCommand(ifMatching: command) }
    }

    /// The user looked at `original`, the first of ``earlierSaves``, and wants it as a task.
    ///
    /// `draft` goes from memory into the account's encrypted database, never back into the shared
    /// folder. The account, its lock and the file are checked again right before the write, and the
    /// task keeps the ID the share sheet gave it, so it can't be made twice. Whatever fails leaves
    /// the entry as it is. An account that never synced on this device can't tell whether the
    /// server has the task, so nothing is stored for it yet. The server is asked for the workspace
    /// each time (`checkWorkspaces`). When that is gone the entry stays, and the next pass offers
    /// the Inboxes there are.
    ///
    /// The share may have been taken in before without a note of it, which shows only now. Its task
    /// is then neither changed nor restored, and the entry goes only when the user loses nothing.
    /// - Parameter destination: the Inbox the user picked instead of one that is gone; one of
    ///   ``EarlierSaves/workspaces``.
    public func addEarlierShare(
        _ original: ExtensionCommand, with draft: SharedTaskDraft, destination: ExtensionCommand.Destination? = nil
    ) async -> EarlierShareResult {
        guard let sealedShares, let earlierSaves, earlierSaves.shares.first == original,
            Self.isOffered(destination, among: earlierSaves.workspaces), readLedgerIfNeeded(),
            case let .create(taskID, title, notes) = original.action, draft.taskDraft.canSave,
            adding.insert(original.id).inserted
        else { return .kept }
        defer {
            adding.remove(original.id)
            resumeIdleWaiters()
        }
        // Asked again before the write; a locked or closed account's database is not even read.
        guard await sealedShares.isUnlocked(repository), mayWrite,
            await currentValue(of: repository.status())?.lastSyncedAt != nil
        else { return .kept }
        workspacesAreCurrent = nil
        let task = draft.taskDraft
        var command = original
        command.action = .create(taskID: taskID, title: task.trimmedTitle, notes: task.notes)
        if let destination { command.destination = destination }
        let isStored: Bool
        switch await perform(command, queuedAs: original) {
        case .stored: isStored = true
        case .nothingToDo: isStored = false
        // Also a refusal: only the user throws the text away.
        case .needsEditing, .needsDestination, .unconfirmed, .partiallyStored, .refused, .notStored: return .kept
        }
        // The write alone doesn't tell: the repository answers a command it holds already as if it
        // had stored it now.
        let found: TaskItem?
        do {
            guard await sealedShares.isUnlocked(repository), mayWrite else { throw CancellationError() }
            found = try await repository.currentTask(taskID)
            guard await sealedShares.isUnlocked(repository), mayWrite else { throw CancellationError() }
        } catch {
            // Locked or closed meanwhile, or unreadable: only a write that happened counts.
            guard isStored else { return .kept }
            settle(original)
            return .added
        }
        guard let found, !found.isDeleted else { return .deletedSince }
        let entered = Self.text(draft.title, draft.notes)
        let isEdited = entered != Self.text(title, notes) || destination != nil
        let isThere = entered == Self.text(found.title, found.notes) && (isStored || destination == nil)
        guard !isEdited || isThere else { return .changesNotSaved }
        settle(original)
        return isStored ? .added : .alreadyAdded
    }

    /// A shared title and its notes as a task has them, to compare.
    private static func text(_ title: String, _ notes: String?) -> [String] {
        let task = SharedTaskDraft(title: title, notes: notes).taskDraft
        return [task.trimmedTitle, task.notes ?? ""]
    }

    /// The user confirmed that `commands`, all of them from ``earlierSaves``, are to be deleted.
    /// Nothing is changed in the account.
    /// - Returns: `false` when one of them still waits.
    public func discardEarlierSaves(_ commands: [ExtensionCommand]) async -> Bool {
        guard let sealedShares, let offered = earlierSaves?.commands, commands.allSatisfy(offered.contains),
            readLedgerIfNeeded(), await sealedShares.isUnlocked(repository), mayWrite
        else { return false }
        // No suspension from here on.
        var areGone = true
        for command in commands {
            let isGone = !adding.contains(command.id) && (try? container.discardCommand(command)) == true
            areGone = areGone && isGone
        }
        forgetPlansOfRemovedCommands()
        return areGone
    }

    // MARK: - One command

    /// The most bytes a shared title or note may take: an encrypted account's grow when they are
    /// sent, and one that is too large would hold back all its other changes.
    private var maximumTextBytes: Int {
        sealedShares == nil ? SyncValueSize.maximumBytes : SyncValueSize.maximumBytesBeforeEncryption
    }

    /// Reads the ledger file again when it could not be read before.
    /// - Returns: `false` while it still cannot be read.
    private func readLedgerIfNeeded() -> Bool {
        guard !hasReadLedger, let ledgerFile else { return true }
        switch ExtensionCommandLedger.read(from: ledgerFile) {
        case .unreadable: return false
        case let .loaded(stored): ledger = stored
        case .missing, .damaged: ledger = ExtensionCommandLedger()
        }
        ledger.prune(now: now())
        hasReadLedger = true
        return true
    }

    /// Forgets the plans of commands no longer queued (a widget withdrew a completion that was
    /// partly stored, audit G-3); only when the queue could be read.
    private func forgetPlansOfRemovedCommands() {
        guard ledger.hasPlans, let queued = container.queuedCommandIDs(for: accountID) else { return }
        if ledger.keepPlans(of: queued) { persistLedger() }
    }

    private enum Outcome: Equatable {
        case stored
        case needsEditing
        /// The workspace the share was saved to is gone; the account has these.
        case needsDestination([Workspace])
        /// The account is not open, and its server did not say whether the workspace is still there.
        case unconfirmed
        /// The task's completion was stored, but not every subtask's of its plan; a later
        /// intake goes on with the plan.
        case partiallyStored
        /// The change is there already (an earlier intake that stopped before the ledger
        /// was written).
        case nothingToDo
        /// It can never be applied.
        case refused
        /// It could not be stored now; try again later.
        case notStored
    }

    /// - Parameter original: `command` as it waits in the plain queue, when the user may have edited
    ///   it: a new task is then stored only while that is still there.
    private func perform(_ command: ExtensionCommand, queuedAs original: ExtensionCommand? = nil) async -> Outcome {
        switch command.action {
        case .complete:
            return await complete(command.shown, commandID: command.id, at: command.issuedAt)
        case .reopen:
            return await reopen(
                command.shown, commandID: command.id, tappedAt: command.issuedAt, after: command.follows)
        case let .create(taskID, title, notes):
            let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
            let draft = TaskDraft(
                title: title, notes: trimmedNotes?.isEmpty == false ? trimmedNotes : nil, due: command.due)
            guard taskID.isWellFormed else { return .refused }
            do {
                // Created by an earlier intake (the ID was generated in the extension).
                if try await repository.currentTask(taskID) != nil { return .nothingToDo }
                // Created then and out of sight since: deleted by the user, or purged. Outcomes
                // are kept for a while only; the repository itself refuses to create a task that
                // it still holds as deleted (`taskAlreadyExists`).
                switch try await repository.commandSyncStateSnapshot(command.id) {
                case .pending, .sent, .confirmed, .failed, .cancelled: return .nothingToDo
                // Refused by the server: the share may be all that is left of its text.
                case .unknown, .rejected: break
                }
                if command.source == .share, !draft.fieldsTooLongToSync(maximumBytes: maximumTextBytes).isEmpty {
                    return .needsEditing
                }
                guard draft.canSave else { return .refused }
                var task = TaskItem(draft: draft, id: taskID, createdAt: command.issuedAt)
                switch await placement(in: command.destination) {
                case let .inbox(workspace): task.workspaceID = workspace
                case let .gone(workspaces): return .needsDestination(workspaces)
                case .unconfirmed: return .unconfirmed
                case .unknown: return .notStored
                }
                // The checks above can suspend across a lock or account switch.
                if let sealedShares, !(await sealedShares.isUnlocked(repository)) { return .notStored }
                if let whileClosed, !(await whileClosed()) { return .notStored }
                guard mayWrite, original.map(container.isQueued) != false else { return .notStored }
                try await repository.perform(.create(id: command.id, task: task))
                return .stored
            } catch CommandError.taskAlreadyExists(_) {
                return .nothingToDo
            } catch CommandError.unsupported(_, _) where sealedShares != nil {
                // A text the encrypted transport refuses: kept, never thrown away unseen.
                return .needsEditing
            } catch is CommandError {
                return .refused
            } catch {
                return .notStored
            }
        }
    }

    private enum Placement {
        /// The new task's workspace, as ``WorkspaceScope/workspaceIDForNewItems`` has it: `nil` for
        /// the default one.
        case inbox(WorkspaceID?)
        case gone([Workspace])
        case unconfirmed
        case unknown
    }

    /// Where a share goes in its account now. A workspace that is gone never becomes the
    /// default one: the user picked it by name.
    private func placement(in destination: ExtensionCommand.Destination?) async -> Placement {
        guard let picked = destination?.workspaceID else { return .inbox(nil) }
        let known = await placement(in: picked)
        guard case .inbox(_?) = known, let checkWorkspaces else { return known }
        let isCurrent: Bool
        if let workspacesAreCurrent {
            isCurrent = workspacesAreCurrent
        } else {
            isCurrent = await checkWorkspaces()
            workspacesAreCurrent = isCurrent
        }
        if !isCurrent, whileClosed != nil { return .unconfirmed }
        return await placement(in: picked)
    }

    /// By the list of workspaces on this device.
    private func placement(in picked: WorkspaceID) async -> Placement {
        guard let workspaces = await currentValue(of: repository.workspaces()) else { return .unknown }
        let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: picked)
        guard scope.workspaces.contains(where: { $0.id == picked }) else { return .gone(scope.workspaces) }
        return .inbox(scope.workspaceIDForNewItems)
    }

    /// Completes the task as a list does (with its open subtasks unless the account keeps
    /// them, ``SubtreeCompletion``); the task's own command carries `commandID`.
    ///
    /// More than one write goes by a plan on disk (audit 4): written before the first change,
    /// or nothing changes. A command with a plan (an earlier intake stored part of it, or
    /// stopped) goes on with that plan (``carryOut(_:for:resuming:)``).
    ///
    /// The command can have waited while the server was restored. When its ID now stands for
    /// another task than the widget's row did, it is refused, whatever became of that task
    /// (``Repository/isAnother(_:)``, issue #81). Every write asks that again.
    private func complete(_ shown: ShownTask, commandID: CommandID, at date: Date) async -> Outcome {
        let stored: TaskItem?
        // A task that cannot be read now is not gone: the command stays queued.
        do {
            stored = try await repository.currentTask(shown.id)
            if try await repository.isAnother(shown) { return .refused }
        } catch {
            return .notStored
        }
        if let plan = ledger.plan(commandID), plan.taskID == shown.id {
            return await carryOut(plan, for: shown, resuming: true)
        }
        guard let task = stored, !task.isDeleted else { return .refused }
        if let failed = ledger.legacyUnfinished(commandID) {
            return await resumeLegacy(task, for: shown, commandID: commandID, at: date, failed: failed)
        }
        if task.isCompleted { return .nothingToDo }
        // The widget queues task completions. A series needs an occurrence action.
        guard !task.isRecurring, task.canChangeCompletion else { return .refused }
        guard
            let commands = try? await SubtreeCompletion.commands(completing: task, at: date, repository: repository),
            !commands.isEmpty
        else { return .notStored }
        let own = Command.complete(task, at: date, id: commandID)
        guard commands.count > 1 else {
            // One write: stored whole or not at all.
            switch await write(own, for: shown) {
            case .stored: return .stored
            case .superseded: return .nothingToDo
            case .refused: return .refused
            case .failed: return .notStored
            }
        }
        return await start(ExtensionCompletionPlan(completions: [own] + commands.dropFirst()), for: shown)
    }

    /// A completion an earlier build stored with the subtasks still to do (issue #37,
    /// ``ExtensionCommandLedger/legacyUnfinished(_:)``): planned now, with the task's own
    /// completion stored, and carried out like any plan.
    private func resumeLegacy(
        _ task: TaskItem, for shown: ShownTask, commandID: CommandID, at date: Date, failed: Set<TaskID>
    ) async -> Outcome {
        // Reopened (Undo) before the retry: nothing more.
        guard task.isCompleted else { return .nothingToDo }
        guard let subtree = try? await repository.subtree(of: task.id) else { return .notStored }
        let subtasks = SubtreeCompletion.commands(
            completing: task, at: date, subtree: subtree.filter { failed.contains($0.id) }, keepsOpenSubtasks: false
        ).dropFirst()
        var plan = ExtensionCompletionPlan(completions: [.complete(task, at: date, id: commandID)] + subtasks)
        plan.settle(commandID)
        return await start(plan, for: shown, resuming: true)
    }

    /// Writes `plan` to the ledger, then carries it out; nothing is changed when the ledger
    /// cannot be written.
    private func start(
        _ plan: ExtensionCompletionPlan, for shown: ShownTask, resuming: Bool = false
    ) async -> Outcome {
        var plan = plan
        do {
            plan.revisions = try await repository.completionRevisions(of: plan.completions.map(\.taskID))
        } catch {
            return .notStored
        }
        let before = ledger
        ledger.setPlan(plan)
        guard persistLedger() else {
            ledger = before
            return .notStored
        }
        return await carryOut(plan, for: shown, resuming: resuming)
    }

    /// Stores what `plan` still has to store, in its order: the task's own completion, then
    /// the subtasks'.
    ///
    /// - Parameter resuming: the plan was made before (a former intake, also before a
    ///   restart, or a legacy one). Each completion is then looked at first: one the
    ///   repository knows by its ID was stored before and is never written again (it may
    ///   have been undone since); a subtask completed, deleted or moved away since is left as
    ///   it is; once the task is open again, or the account keeps open subtasks now, no
    ///   subtask is completed.
    /// - Returns: ``Outcome/stored`` or ``Outcome/nothingToDo`` once the plan is done (the
    ///   caller then records the command, which forgets the plan); ``Outcome/partiallyStored``
    ///   when a subtask could not be stored now (its progress is in the ledger).
    private func carryOut(_ plan: ExtensionCompletionPlan, for shown: ShownTask, resuming: Bool) async -> Outcome {
        var plan = plan
        var wrote = false
        guard let own = plan.completions.first else { return .nothingToDo }
        if !plan.isSettled(own.id) {
            if resuming {
                guard let known = await knows(own.id) else { return .notStored }
                if known {
                    plan.settle(own.id)
                } else {
                    let current: TaskItem?
                    do { current = try await repository.currentTask(own.taskID) } catch { return .notStored }
                    guard let current, !current.isDeleted else { return .refused }
                    // Completed elsewhere before any of the plan was stored: as without a plan.
                    if current.isCompleted { return .nothingToDo }
                }
            }
            if !plan.isSettled(own.id) {
                switch await write(own, for: shown, expected: plan.revisions?[own.taskID]) {
                case .superseded: return .nothingToDo
                case .stored: wrote = true
                case .refused: return .refused
                case .failed: return .notStored
                }
                plan.settle(own.id)
            }
        }
        var remaining = plan.completions.dropFirst().filter { !plan.isSettled($0.id) }
        var subtree: [TaskID: TaskItem] = [:]
        if resuming, !remaining.isEmpty {
            let current: TaskItem?
            let tree: [TaskItem]
            do {
                current = try await repository.currentTask(own.taskID)
                tree = try await repository.subtree(of: own.taskID)
            } catch {
                // Cannot be read now: tried again by a later intake.
                return wrote ? keep(plan) : .notStored
            }
            if let current, current.isCompleted, !current.isDeleted,
                await !repository.currentKeepsOpenSubtasks()
            {
                subtree = Dictionary(tree.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            } else {
                // Reopened (Undo) or deleted since its completion was stored, or the account
                // keeps open subtasks now: no subtask more.
                remaining = []
            }
        }
        // A subtask this client refuses (read-only, a series) stays open, as in the lists;
        // one that could not be stored now is tried again by a later intake.
        var failed = false
        for completion in remaining {
            if resuming {
                guard let known = await knows(completion.id) else {
                    failed = true
                    continue
                }
                guard !known, let subtask = subtree[completion.taskID], !subtask.isCompleted, !subtask.isDeleted
                else {
                    plan.settle(completion.id)
                    continue
                }
            }
            let result = await write(completion, for: shown, expected: plan.revisions?[completion.taskID])
            guard !Task.isCancelled, !container.isRetired(accountID) else { return .notStored }
            switch result {
            case .stored:
                wrote = true
                plan.settle(completion.id)
            case .refused, .superseded: plan.settle(completion.id)
            case .failed: failed = true
            }
        }
        if failed { return keep(plan) }
        return wrote ? .stored : .nothingToDo
    }

    /// Keeps `plan`, with what is stored so far, for a later intake. Should the ledger not
    /// take it, a later intake finds what was stored through the repository.
    private func keep(_ plan: ExtensionCompletionPlan) -> Outcome {
        ledger.setPlan(plan)
        persistLedger()
        return .partiallyStored
    }

    /// Whether the repository knows the command `id`: it was stored, also by an earlier run,
    /// and maybe undone since. `nil` when that cannot be read now.
    private func knows(_ id: CommandID) async -> Bool? {
        do { return try await repository.commandSyncStateSnapshot(id) != .unknown } catch { return nil }
    }

    private enum Write {
        case stored
        case superseded
        /// Refused by this client for good (``CommandError``).
        case refused
        /// Could not be stored now.
        case failed
    }

    private func write(
        _ command: Command, for shown: ShownTask, expected: CompletionRevision? = nil
    ) async -> Write {
        guard !Task.isCancelled, mayWrite else { return .failed }
        do {
            return try await repository.perform(command, for: shown, ifUnchangedSince: expected)
                ? .stored : .superseded
        } catch is CommandError {
            return .refused
        } catch {
            return .failed
        }
    }

    /// Reopens a task completed in the widget (audit G-3), also when an earlier intake took
    /// that completion in: only the task, as unchecking it in a list does
    /// (``SubtreeCompletion``). The command carries the queued command's ID.
    ///
    /// Nothing to do when the task is open (the completion was withdrawn before the app took
    /// it in, or the task was reopened elsewhere), and when it was completed again after the
    /// tap (`tappedAt`): that later completion is not the one the user took back. The very one that the
    /// reopen names (`completion`) is, also when the clock was set back before the tap. A repeated
    /// delivery is recognised by the ledger, or else by the task being open already. Refused for
    /// another task than the widget's row showed, as in ``complete(_:commandID:at:)``.
    private func reopen(
        _ shown: ShownTask, commandID: CommandID, tappedAt: Date, after completion: ExtensionCommand.Reference?
    ) async -> Outcome {
        let stored: TaskItem?
        do {
            stored = try await repository.currentTask(shown.id)
            if try await repository.isAnother(shown) { return .refused }
        } catch {
            return .notStored
        }
        guard let task = stored, !task.isDeleted else { return .refused }
        // The widget completes no series, so it reopens none either.
        guard !task.isRecurring else { return .refused }
        guard let completedAt = task.completedAt,
            completedAt <= tappedAt || completion?.completed(at: completedAt) == true,
            let command = Command.uncomplete(task, id: commandID)
        else { return .nothingToDo }
        switch await write(command, for: shown) {
        case .stored, .superseded: return .stored
        case .refused: return .refused
        case .failed: return .notStored
        }
    }

    /// - Returns: `false` when the ledger file could not be written; also while it could not
    ///   be read, and once the account signed out (audit 1): its data goes, and nothing may
    ///   bring its folder back.
    @discardableResult
    private func persistLedger() -> Bool {
        ledger.prune(now: now())
        guard let ledgerFile else { return true }
        guard hasReadLedger, !container.isRetired(accountID) else { return false }
        return ledger.save(to: ledgerFile)
    }
}

extension EarlierWidgetChange.TaskNow {
    fileprivate init(_ task: TaskItem?) {
        guard let task, !task.isDeleted else {
            self = .missing
            return
        }
        self = task.isCompleted ? .completed(title: task.title) : .open(title: task.title)
    }
}

extension ExtensionCommand {
    /// A new task saved to an Inbox that was picked in the share sheet (issue #60).
    var isBoundShare: Bool {
        guard source == .share, destination != nil, case .create = action else { return false }
        return true
    }
}

/// The IDs of the extension commands the app took in for one account, kept for 14 days in
/// the account's data folder (``AccountDataFolder/extensionCommandLedger``), so a command is
/// never performed twice, also after a restart; and the plans of the completions not taken
/// in completely yet (audit 4).
///
/// ``entries`` lists only commands taken in completely: the sign-out question counts the
/// others in the queue (``ExtensionSaves``, audit 1). A ledger without plans is written as an
/// earlier build wrote it.
struct ExtensionCommandLedger: Hashable, Sendable, Codable {
    struct Entry: Hashable, Sendable, Codable {
        var id: CommandID
        var takenInAt: Date
    }

    private(set) var entries: [Entry] = []
    /// Written by builds before the plans (issue #37): completions whose task was stored but
    /// not these subtasks. Read only, so that such a ledger still loads and its completions
    /// are finished (``legacyUnfinished(_:)``).
    private(set) var unfinished: [CommandID: Set<TaskID>]?
    /// The completions with subtasks not taken in completely yet, one plan per queued command;
    /// `nil` when there is none, so the file stays as earlier builds wrote it.
    private(set) var plans: [ExtensionCompletionPlan]?

    func contains(_ id: CommandID) -> Bool {
        entries.contains { $0.id == id }
    }

    /// Whether an earlier build left `id` unfinished (``unfinished``).
    func isUnfinished(_ id: CommandID) -> Bool {
        unfinished?[id] != nil
    }

    /// The subtasks an earlier build could not complete for `id` (``unfinished``); `nil` when
    /// it left nothing unfinished.
    func legacyUnfinished(_ id: CommandID) -> Set<TaskID>? {
        unfinished?[id]
    }

    var hasPlans: Bool { !(plans?.isEmpty ?? true) || !(unfinished?.isEmpty ?? true) }

    func plan(_ id: CommandID) -> ExtensionCompletionPlan? {
        plans?.first { $0.id == id }
    }

    /// Adds `plan`, or replaces the one of its command; an earlier build's note goes.
    mutating func setPlan(_ plan: ExtensionCompletionPlan) {
        guard let id = plan.id else { return }
        forgetLegacy(id)
        var plans = (self.plans ?? []).filter { $0.id != id }
        plans.append(plan)
        self.plans = plans
    }

    /// Forgets the plan of `id` and an earlier build's note.
    /// - Returns: `true` when there was one.
    @discardableResult
    mutating func forgetPlan(_ id: CommandID) -> Bool {
        let had = plan(id) != nil || isUnfinished(id)
        forgetLegacy(id)
        plans?.removeAll { $0.id == id }
        if plans?.isEmpty == true { plans = nil }
        return had
    }

    /// Keeps the plans (and an earlier build's notes) of `queued` only.
    /// - Returns: `true` when one was forgotten.
    mutating func keepPlans(of queued: Set<CommandID>) -> Bool {
        let gone = (plans ?? []).compactMap(\.id).filter { !queued.contains($0) }
            + (unfinished.map { Array($0.keys) } ?? []).filter { !queued.contains($0) }
        for id in gone { forgetPlan(id) }
        return !gone.isEmpty
    }

    private mutating func forgetLegacy(_ id: CommandID) {
        unfinished?.removeValue(forKey: id)
        if unfinished?.isEmpty == true { unfinished = nil }
    }

    /// Notes `id` as taken in completely; its plan goes.
    mutating func record(_ id: CommandID, at date: Date) {
        forgetPlan(id)
        guard !contains(id) else { return }
        entries.append(Entry(id: id, takenInAt: date))
    }

    /// Forgets entries older than `maximumAge`, and the oldest beyond `maximumCount`. Plans
    /// stay as long as their command is queued.
    mutating func prune(now: Date, maximumAge: TimeInterval = 14 * 24 * 3_600, maximumCount: Int = 1_000) {
        entries.removeAll { now.timeIntervalSince($0.takenInAt) > maximumAge }
        if entries.count > maximumCount {
            entries.removeFirst(entries.count - maximumCount)
        }
    }

    /// What reading the ledger file found.
    enum ReadResult {
        case loaded(ExtensionCommandLedger)
        /// No file: nothing was taken in yet.
        case missing
        /// The file is there but could not be read now.
        case unreadable
        /// The file does not decode.
        case damaged
    }

    static func read(from file: URL) -> ReadResult {
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        guard let ledger = try? JSONDecoder().decode(ExtensionCommandLedger.self, from: data) else { return .damaged }
        return .loaded(ledger)
    }

    /// The ledger in `file`; `nil` when there is none or it cannot be read.
    static func load(from file: URL) -> ExtensionCommandLedger? {
        guard case let .loaded(ledger) = read(from: file) else { return nil }
        return ledger
    }

    /// - Returns: `false` when the file could not be written.
    @discardableResult
    func save(to file: URL) -> Bool {
        guard let data = try? JSONEncoder().encode(self) else { return false }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: file, options: .atomic)) != nil
    }
}

/// How a widget's completion of a task with subtasks is taken in (audit 4): planned when the
/// intake first takes it in, written to the ledger before the first change, and carried out
/// by that and every later intake until every completion is stored or settled.
struct ExtensionCompletionPlan: Hashable, Sendable, Codable {
    /// The completions to store, in order: the task's own first, under the queued command's
    /// ID, then those of its subtasks that were open (and that this client may complete) when
    /// it was planned, each with an ID of its own. A subtask added later is not in it. Each
    /// command is exact: its task, time and, for a series, occurrence
    /// (``Command/missesOccurrence(of:)``).
    private(set) var completions: [Command]
    /// A later completion and reopen leaves the same open row but a different revision.
    /// Older plans have only command IDs and occurrence checks.
    var revisions: [TaskID: CompletionRevision]?
    /// The completions stored, or settled otherwise: found stored, refused by this client, or
    /// no longer to do.
    private(set) var settled: Set<CommandID> = []

    init(completions: [Command]) {
        self.completions = completions
    }

    /// The queued command's ID (the task's own completion).
    var id: CommandID? { completions.first?.id }

    /// The task the widget completed.
    var taskID: TaskID? { completions.first?.taskID }

    func isSettled(_ id: CommandID) -> Bool { settled.contains(id) }

    mutating func settle(_ id: CommandID) { settled.insert(id) }
}
