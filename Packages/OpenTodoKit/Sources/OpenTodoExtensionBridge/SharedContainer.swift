import Foundation
import OpenTodoModel
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The folder the app and its extensions share: `OpenTodo/Extensions/` inside the App Group
/// container (``appGroup(_:)``), or any folder in tests.
///
/// - `today.json`: the latest ``SharedTodayState``. Only the app writes it; a state of a
///   retired account reads as signed out (``readState()``, audit 6).
/// - `shares/<command id>.json`: one ``ExtensionCommand`` per file, a task saved from the
///   share sheet, or with Siri for an account that is not open. An extension adds a file; only
///   the app removes it, after the command is stored in the account's database. An edit to a
///   share from an older app replaces its original file under the queue lock only if it still
///   matches the draft shown to the user.
/// - `widget-changes/<command id>.json`: the same for a completion or a reopen made in the Today
///   widget (audit R7). Kept apart from the shares and their notes, so the widget reads what it
///   checked off without opening a share (``queuedCompletions()``). Both folders are one queue
///   for the app and for sign-out.
/// - `queue/` and `completions/`: where 1.0 keeps these two, still read as part of the queue but
///   never written to. After a return to 1.0 a sign-in there deletes what every other account has
///   waiting in them (issue #61). 1.0 knows neither of the folders above. What it left in its own
///   moves there (``secureWaitingCommands(of:)``).
/// - `share-inbox.json` and `sealed/<command id>.json`: the public key of an encrypted account
///   and the shares sealed to it, which only the app can open (issue #81, `SealedShare.swift`).
///   They wait for their account across restarts and locks, and sign-out counts and removes
///   them like the queue.
/// - `widget-lists.json`: the lists a widget can show instead of Today (issue #128,
///   `SharedContainer+WidgetLists.swift`). Only while `today.json` shows the same account's tasks.
/// - `share-destinations.json`: the Inboxes the share sheet offers while several accounts are
///   enrolled (``ShareChoices``, issue #60). Only the app writes it; a retired account's are
///   never offered.
/// - `queue-layout.json`: written once the completions an earlier build kept in `queue/` are
///   in `completions/` (``moveLegacyCompletions()``); until then the widget also looks for
///   them in `queue/`.
/// - `open-request.json`: the latest ``SharedOpenRequest``.
/// - `retired-accounts.json`: the accounts signed out on this device (``retire(_:if:)``).
///   An account ID is generated at sign-in and never reused, so it is the account's one
///   generation: once retired, nothing is queued and no Today state is written for it again,
///   and what is still stored for it is not shown.
/// - `withheld-accounts.json`: the accounts whose server said that they are encrypted now
///   (`SharedContainer+WithheldAccounts.swift`). They show no list until a new sign-in says that
///   they are not, whatever `today.json` holds meanwhile.
/// - `queue.lock`: the queue's lock between the app and its extensions (``withQueueLock(waiting:_:)``).
///
/// None of it is part of the device's backups (``keepOutOfBackups(_:)``), and all of it is
/// encrypted until the device is unlocked once after a restart (``protectExistingFiles(_:)``).
///
/// Every write is atomic (written next to the target, then moved over it), so a reader in
/// another process sees the old file or the new one, never half of one. A file that does
/// not decode is treated as missing; a queued command that does not decode is removed
/// (it can never be applied) unless it is of another schema version, which a newer app may
/// still understand.
public struct SharedContainer: Hashable, Sendable {
    /// The folder itself.
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    #if os(iOS) || os(macOS) || os(watchOS)
    /// The folder in the App Group container `identifier` (the build setting
    /// `OPENTODO_APP_GROUP`, read from the Info.plist key `OpenTodoAppGroup`); `nil` when
    /// the identifier is empty or the process has no such group (an unsigned build).
    public static func appGroup(_ identifier: String) -> SharedContainer? {
        let identifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !identifier.isEmpty,
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier)
        else { return nil }
        return SharedContainer(
            url: base.appendingPathComponent("OpenTodo", isDirectory: true)
                .appendingPathComponent("Extensions", isDirectory: true))
    }
    #endif

    /// Keeps the folder out of the device's backups (security review S07, "start clean"):
    /// the widgets' Today state, the queue and the open request are the account's local
    /// data like its database. The folder is created first and marked as a whole, because
    /// every write puts a new file in place, which would drop a mark on the file itself.
    /// The app calls it at every launch; a failure changes nothing else.
    /// - Parameter exclude: marks a folder (the app: `URLResourceValues.isExcludedFromBackup`).
    public func keepOutOfBackups(_ exclude: (URL) throws -> Void) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? exclude(url)
    }

    // MARK: - File protection

    /// How every file is written. On iPhone, iPad and Watch with
    /// `completeUntilFirstUserAuthentication`, like the account's database: task titles are
    /// encrypted until the first unlock after a restart. The stricter `.complete` would
    /// leave the widgets without data whenever the device is locked, and a background sync
    /// could not update them. The Mac relies on FileVault.
    static let writingOptions: Data.WritingOptions = {
        #if os(iOS) || os(watchOS)
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        .atomic
        #endif
    }()

    /// Gives the folder and what an earlier build left in it the protection new files are
    /// written with (``writingOptions``). The app calls it at every launch; an item that
    /// fails is tried again at the next one and changes nothing for the others.
    /// - Parameter protect: sets the protection of one file or folder.
    public func protectExistingFiles(_ protect: (URL) throws -> Void = SharedContainer.protectOnDisk) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? protect(url)
        let contents = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        while let item = contents?.nextObject() as? URL { try? protect(item) }
    }

    /// `completeUntilFirstUserAuthentication` for one file or folder; nothing on the Mac.
    public static func protectOnDisk(_ item: URL) throws {
        #if os(iOS) || os(watchOS)
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: item.path)
        #endif
    }

    var stateFile: URL { url.appendingPathComponent("today.json", isDirectory: false) }
    var sharesFolder: URL { url.appendingPathComponent("shares", isDirectory: true) }
    var widgetChangesFolder: URL { url.appendingPathComponent("widget-changes", isDirectory: true) }
    /// The folders of 1.0, which it may clear (issue #61): nothing new goes in here.
    var queueFolder: URL { url.appendingPathComponent("queue", isDirectory: true) }
    var completionsFolder: URL { url.appendingPathComponent("completions", isDirectory: true) }
    var layoutFile: URL { url.appendingPathComponent("queue-layout.json", isDirectory: false) }
    var openRequestFile: URL { url.appendingPathComponent("open-request.json", isDirectory: false) }

    private var earlierFolders: [URL] { [queueFolder, completionsFolder] }

    /// Every folder of the queue, in the order every reader lists them. A command only ever moves to
    /// a later one (``moveLegacyCompletions()``, ``secureWaitingCommands(of:)``), so one that moves
    /// meanwhile is found in one of them.
    private var queueFolders: [URL] { earlierFolders + [sharesFolder, widgetChangesFolder] }

    /// Every folder with something waiting for an account, the sealed shares last.
    private var waitingFolders: [URL] { queueFolders + [sealedFolder] }

    // MARK: - Today (app → extensions)

    /// The latest Today state, as the extensions may show it; `nil` when the app has not
    /// written one yet, or it is of another schema version or damaged, and also while it
    /// cannot be read (``stateRead()`` tells that apart).
    ///
    /// Bound to the account's generation (audit 6): a state that names an account that signed
    /// out on this device (``isRetired(_:)``, also while that cannot be verified) reads as
    /// ``SharedTodayState/signedOut``. Its titles are never shown again, also when the
    /// signed-out state could not be written over them: the app writes it again later, and the
    /// next account's list replaces it.
    public func readState() -> SharedTodayState? {
        guard case let .state(state) = stateRead() else { return nil }
        return state
    }

    /// What reading the Today state found (audit R7).
    public enum StateRead: Hashable, Sendable {
        /// The state as the extensions may show it (``readState()``).
        case state(SharedTodayState)
        /// Nothing the extensions can show: none written yet, another schema version, or a
        /// damaged file. The app writes a new one, and reloads the widgets then.
        case missing
        /// There is a state, but it cannot be read now: before the first unlock after a
        /// restart (data protection), or an I/O error. Not the same as none: look again later.
        case unavailable
    }

    /// The Today state, telling a state that cannot be read now from none (audit R7).
    public func stateRead() -> StateRead {
        stateRead(unverified: { .state($0) })
    }

    /// ``stateRead()`` for a timeline. While the records of signed-out and withheld accounts can't be
    /// read, nobody can say whose list this is, and nothing of it is shown either way. But a timeline
    /// that says "signed out" or "withheld" is only made again when the app writes a new state, and
    /// the app has none to write: so this is ``StateRead/unavailable``, which is looked at again.
    func stateReadForTimeline() -> StateRead {
        stateRead(unverified: { _ in .unavailable })
    }

    /// - Parameter unverified: the answer while a record can't be read now, from the state that shows
    ///   nothing of the account.
    private func stateRead(unverified: (SharedTodayState) -> StateRead) -> StateRead {
        let data: Data
        do {
            data = try Data(contentsOf: stateFile)
        } catch {
            return Self.isMissing(error) ? .missing : .unavailable
        }
        guard Self.version(of: data) == ExtensionSchema.version,
            let stored = try? ExtensionCoder.decode(SharedTodayState.self, from: data)
        else { return .missing }
        if let owner = stored.ownerID {
            switch retirement(of: owner) {
            case .notRetired: break
            case .retired, .unknown: return .state(.signedOut)
            case .unreadable: return unverified(.signedOut)
            }
        }
        if let account = stored.account {
            switch withheldRecord(names: account.id) {
            case false?: break
            // Its list could not be replaced when the encryption was reported.
            case true?: return .state(.withheld)
            case nil: return unverified(.withheld)
            }
        }
        return .state(stored)
    }

    /// The state file as written, whichever account it names (``storeState(_:)`` compares with
    /// it, so a state that only reads as signed out is still replaced).
    func storedState() -> SharedTodayState? {
        guard let data = try? Data(contentsOf: stateFile), Self.version(of: data) == ExtensionSchema.version else {
            return nil
        }
        return try? ExtensionCoder.decode(SharedTodayState.self, from: data)
    }

    /// Writes `state` unless the stored one already shows the same content. A state for an
    /// account that signed out on this device (``retire(_:if:)``) is refused with
    /// ``SharedContainerError/accountSignedOut``: a publisher that is still stopping never
    /// names the account to the extensions again. So is, with
    /// ``SharedContainerError/contentWithheld``, the list of an account that the stored state
    /// withholds by name (``withhold(_:untilSignIn:)``): an account that was seen encrypted stays
    /// encrypted. An account withheld until its next sign-in is refused whatever is stored.
    /// - Returns: `true` when the file changed (the widgets should reload).
    /// - Throws: when nothing was written: the file still holds what it held.
    @discardableResult
    public func writeState(_ state: SharedTodayState, calendar: Calendar = .current) throws -> Bool {
        try withQueueLock {
            if let owner = state.ownerID, isRetired(owner) { throw SharedContainerError.accountSignedOut }
            if let account = state.account,
                storedState()?.withheldAccount?.id == account.id || isWithheldUntilSignIn(account.id)
            {
                throw SharedContainerError.contentWithheld
            }
            return try storeState(state, calendar: calendar)
        }
    }

    /// `account` is known to be encrypted from now on (issue #81): its Today list leaves the folder
    /// at once, and so do its destinations in the share sheet. A share sheet that is open already
    /// saves nothing more for it as plain text. The state then withholds the account by name, so
    /// a publisher of its list that has not stopped yet is refused (``writeState(_:)``).
    ///
    /// Another account's state and destinations stay, and so does everything that waits.
    /// - Parameter untilSignIn: keeps the account's list out also once the state names another
    ///   account or nobody, and when there was none yet, until ``readmit(_:)``: its server said that
    ///   it is encrypted, while the app still has it open as an ordinary account.
    /// - Returns: `true` when the state changed (the widgets should reload).
    @discardableResult
    public func withhold(_ account: String, untilSignIn: Bool = false) throws -> Bool {
        // Nothing to lock or to create a folder for.
        guard untilSignIn || FileManager.default.fileExists(atPath: url.path) else { return false }
        return try withQueueLock {
            // First: whatever fails after it, nothing of the account is shown or written.
            let recorded = Result {
                guard untilSignIn else { return }
                try recordWithheld(account)
            }
            let changed = try removeContent(of: account)
            try recorded.get()
            return changed
        }
    }

    /// The Today list, the destinations and the lists of `account`, whose state withholds it by name
    /// then. For a caller that holds the queue's lock.
    /// - Returns: `true` when the state changed.
    func removeContent(of account: String) throws -> Bool {
        let isShown = storedState()?.account?.id == account
        let changed = isShown ? try storeState(.withholding(SharedWithheldAccount(id: account))) : false
        try removeShareChoices(of: account, signedOut: false)
        try removeWidgetLists(of: account)
        return changed
    }

    /// Takes the account's list out of the folder (``SharedTodayState/withheld``, issue #81),
    /// but keeps a number that is already there for `account`: the app has just started, or
    /// syncs in the background, and does not know yet whether it may count (as the app icon's
    /// badge keeps its number meanwhile). Another account's number goes, like any list.
    /// - Returns: `true` when the file changed.
    @discardableResult
    public func withholdKeepingCount(of account: String) throws -> Bool {
        try withQueueLock {
            if let stored = storedState(), stored.isWithheld, stored.withheldAccount?.id == account,
                !isRetired(account)
            {
                try removeWidgetLists()
                return false
            }
            try removeShareInbox(exceptFor: account)
            return try storeState(.withheld)
        }
    }

    /// ``writeState(_:)`` for a caller that holds the queue's lock and has checked whose it is.
    ///
    /// The address for sealed shares (``shareInbox()``) goes first when `state` shows an account's
    /// tasks, nobody or another withheld account: it must not come back into use when a later
    /// state is withheld without a name. If it can't be removed, the old state stays. The same goes
    /// for the lists a widget can show (issue #128), unless `state` goes on showing their account, and
    /// for what interrupted writes left of them (``removeInterruptedWrites()``).
    @discardableResult
    func storeState(_ state: SharedTodayState, calendar: Calendar = .current) throws -> Bool {
        if !state.isWithheld {
            try removeShareInbox(exceptFor: nil)
        } else if let account = state.withheldAccount {
            try removeShareInbox(exceptFor: account.id)
            // Its Inbox takes no plain text any more, and its names go with its list (issue #81).
            try removeShareChoices(of: account.id, signedOut: false)
        }
        let stored = storedState()
        if state.account == nil || stored?.account != state.account {
            removeInterruptedWrites()
            try removeWidgetLists()
        }
        if let stored, stored.hasSameContent(as: state, calendar: calendar) { return false }
        try write(ExtensionCoder.encode(state), to: stateFile)
        return true
    }

    // MARK: - Queue (extensions → app)

    /// Adds `command` to the queue: a completion or reopen to `widget-changes/`, a share to
    /// `shares/` (audit R7). Adding the same command again replaces its file.
    ///
    /// Under the queue's lock, so it lands either before a sign-out looks at the queue for the
    /// last time or not at all: once the command's account signed out on this device
    /// (``retire(_:if:)``), it is refused with ``SharedContainerError/accountSignedOut`` and
    /// nothing is written. The extension then keeps what the user typed (audit 1).
    /// - Parameter refusesWithheld: refuses with ``SharedContainerError/contentWithheld`` while
    ///   the state is withheld (issue #81), read under the same lock: a share is never written
    ///   as plain text once the app withheld the open account. Refuses with
    ///   ``SharedContainerError/accountSignedOut`` once the state names another account or none,
    ///   which can follow a withheld one before a share that was checked earlier gets the lock.
    public func enqueue(_ command: ExtensionCommand, refusesWithheld: Bool = false) throws {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        let data = try ExtensionCoder.encode(command)
        try withQueueLock {
            guard !isRetired(command.accountID) else { throw SharedContainerError.accountSignedOut }
            if refusesWithheld {
                let state = storedState()
                if state?.isWithheld == true || isWithheldUntilSignIn(command.accountID) {
                    throw SharedContainerError.contentWithheld
                }
                guard state?.account?.id == command.accountID else { throw SharedContainerError.accountSignedOut }
            }
            try write(data, to: file(of: command))
        }
    }

    /// Persist the undo before withdrawing any completion. A failed write must leave
    /// the original action intact. An old widget may have read it before a layout move.
    ///
    /// What is withdrawn was read from the queue at the tap, so it was made before it, whatever the
    /// clock said then: the times are not compared.
    public func enqueueReopening(_ reopening: WidgetCompletion.Reopening) throws {
        let command = reopening.command
        try enqueue(command)
        guard case let .reopen(task) = command.action else { return }
        for id in reopening.withdrawn where id.isWellFormed {
            for file in files(of: id) {
                guard case let .found(original) = Self.completion(in: file, peeking: true),
                    original.accountID == command.accountID, original.source == .widget,
                    original.action == .complete(task)
                else { continue }
                removeCommand(ifMatching: original)
            }
        }
    }

    /// Repairs a share queued before the size check, or one whose workspace is gone. A second
    /// window cannot overwrite a newer edit, re-create a consumed command or move the draft to
    /// another account.
    /// - Parameter destination: another Inbox of the same account, for a share that was saved to
    ///   one that is gone (issue #60); `nil` keeps the share's.
    public func reviseShare(
        _ original: ExtensionCommand, for account: String, with draft: SharedTaskDraft,
        destination: ExtensionCommand.Destination? = nil
    ) throws -> Bool {
        guard original.id.isWellFormed, original.version == ExtensionSchema.version,
            original.accountID == account, original.source == .share,
            case let .create(taskID, _, _) = original.action, taskID.isWellFormed,
            !original.fieldsTooLongToSync.isEmpty || (destination != nil && original.destination != nil),
            draft.canSave
        else { return false }
        let task = draft.taskDraft
        var updated = original
        if let destination { updated.destination = destination }
        updated.action = .create(taskID: taskID, title: task.trimmedTitle, notes: task.notes)
        let data = try ExtensionCoder.encode(updated)
        return try withQueueLock {
            // Where it is: an older app's may not have moved yet.
            let file =
                files(of: original.id).first { FileManager.default.fileExists(atPath: $0.path) }
                ?? self.file(of: original)
            guard !isRetired(account),
                try ExtensionCoder.decode(ExtensionCommand.self, from: Data(contentsOf: file)) == original
            else { return false }
            try write(data, to: file)
            return true
        }
    }

    /// The queued commands of this schema version, from every folder, oldest first (by
    /// ``ExtensionCommand/issuedAt``, then ID; a widget's change after the one it
    /// ``ExtensionCommand/follows``): what the app takes in. Files that can never be
    /// applied (damaged, or named after another ID) are removed on the way; files of another
    /// schema version are left for the app that understands them. A command found in two
    /// folders (a move that stopped half way) is listed once.
    public func queuedCommands() -> [ExtensionCommand] {
        var seen: Set<CommandID> = []
        var commands: [ExtensionCommand] = []
        for folder in queueFolders {
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file) else { continue }
                let version = Self.version(of: data)
                if let version, version != ExtensionSchema.version { continue }
                guard version != nil, let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: data),
                    file.lastPathComponent == Self.fileName(command.id)
                else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                if seen.insert(command.id).inserted { commands.append(command) }
            }
        }
        return ExtensionCommand.inOrder(commands)
    }

    /// What reading the widget's completions found (``queuedCompletions()``, audit R7).
    public enum CompletionsRead: Hashable, Sendable {
        /// The completions and reopens queued in the widget, of every account, oldest first.
        case read([ExtensionCommand])
        /// The queue could not be read now (before the first unlock after a restart, an I/O
        /// error): which tasks were checked off in the widget is unknown, not none.
        case unavailable

        /// The commands read; `nil` while they could not be read.
        public var commands: [ExtensionCommand]? {
            guard case let .read(commands) = self else { return nil }
            return commands
        }
    }

    /// The completions and reopens waiting in the queue, as the Today widget needs them to
    /// show what it checked off (audit R7): read from `widget-changes/` and from `completions/`,
    /// never from a share. Only until the app moved an earlier build's completions out of `queue/`
    /// (``moveLegacyCompletions()``), the files there that are small enough to be one are
    /// looked at too, by their action only: a share's text is never decoded.
    ///
    /// Nothing is removed: a damaged file or one of another version is skipped, and left to
    /// the app's intake (``queuedCommands()``).
    public func queuedCompletions() -> CompletionsRead {
        var seen: Set<CommandID> = []
        var commands: [ExtensionCommand] = []
        // `queue/` first, like every reader (``queueFolders``).
        if !hasMovedLegacyCompletions() {
            guard let legacy = Self.listing(of: queueFolder) else { return .unavailable }
            for file in legacy where file.pathExtension == "json" {
                switch Self.completion(in: file, peeking: true) {
                case let .found(command): if seen.insert(command.id).inserted { commands.append(command) }
                case .absent: continue
                case .unreadable: return .unavailable
                }
            }
        }
        for folder in [completionsFolder, widgetChangesFolder] {
            guard let files = Self.listing(of: folder) else { return .unavailable }
            for file in files where file.pathExtension == "json" {
                switch Self.completion(in: file, peeking: false) {
                case let .found(command): if seen.insert(command.id).inserted { commands.append(command) }
                case .absent: continue
                case .unreadable: return .unavailable
                }
            }
        }
        return .read(ExtensionCommand.inOrder(commands))
    }

    /// Moves the completions and reopens an earlier build queued in `queue/` to `completions/`,
    /// once (audit R7). Each file is renamed as it is, under the queue's lock, so a command is in
    /// one of the two folders at every moment and nothing is copied or left behind. Shares,
    /// damaged files and files of another version stay where they are. Once every file that
    /// can be a completion was looked at, `queue-layout.json` records that the move is done;
    /// while a file cannot be read it is not, and the next call tries again. The app's intake
    /// calls it before each pass; once done it reads one small file.
    /// - Returns: `true` once the move is done (now or before).
    @discardableResult
    public func moveLegacyCompletions() -> Bool {
        if hasMovedLegacyCompletions() { return true }
        guard let files = Self.listing(of: queueFolder) else { return false }
        var candidates: [(file: URL, command: ExtensionCommand)] = []
        var complete = true
        for file in files where file.pathExtension == "json" {
            switch Self.completion(in: file, peeking: true) {
            case let .found(command): candidates.append((file, command))
            case .absent: continue
            case .unreadable: complete = false
            }
        }
        let manager = FileManager.default
        return (try? withQueueLock { () -> Bool in
            for candidate in candidates {
                // Taken in, withdrawn or removed at sign-out since the folder was listed: gone.
                let current: ExtensionCommand
                switch Self.completion(in: candidate.file, peeking: true) {
                case .absent: continue
                case .unreadable:
                    complete = false
                    continue
                case let .found(value):
                    guard value == candidate.command else {
                        complete = false
                        continue
                    }
                    current = value
                }
                let target = completionsFolder.appendingPathComponent(candidate.file.lastPathComponent)
                do {
                    try manager.createDirectory(at: completionsFolder, withIntermediateDirectories: true)
                    if manager.fileExists(atPath: target.path) {
                        // Moved before, then the old file came back (an earlier build): the
                        // command is in `completions/` already. Never two copies.
                        if case let .found(moved) = Self.completion(in: target, peeking: false), moved == current {
                            try manager.removeItem(at: candidate.file)
                        } else {
                            complete = false
                        }
                    } else {
                        try manager.moveItem(at: candidate.file, to: target)
                    }
                } catch {
                    complete = false
                }
            }
            guard complete else { return false }
            try write(ExtensionCoder.encode(QueueLayout()), to: layoutFile)
            return true
        }) ?? false
    }

    /// Whether `queue-layout.json` says the completions of an earlier build were moved out of
    /// `queue/`. A record that cannot be read says no: the widget then looks in `queue/` too.
    func hasMovedLegacyCompletions() -> Bool {
        guard let data = try? Data(contentsOf: layoutFile),
            let layout = try? ExtensionCoder.decode(QueueLayout.self, from: data)
        else { return false }
        return layout.version == ExtensionSchema.version && layout.completionsApart
    }

    /// `queue-layout.json`.
    private struct QueueLayout: Codable {
        var version = ExtensionSchema.version
        /// No completion or reopen is among the shares in `queue/`.
        var completionsApart = true
    }

    /// Brings what waits for the `enrolled` accounts in the folders of 1.0 out of its reach (issue
    /// #61). 1.0 can't read a list of several accounts and shows its sign-in screen. Whoever signs
    /// in there gets an account of its own, and 1.0 then deletes every other account's commands.
    ///
    /// Each file is renamed as it is, under the queue's lock: a command is in one folder at every
    /// moment, nothing is copied, and a file keeps its protection. The app calls this each time it
    /// looks for shares, right after the open account's intake, so what stopped half way, could not
    /// be read while the device was locked, or came from 1.0 after another return is moved the next
    /// time. Nothing is taken in here.
    /// These stay where they are:
    /// - the commands of an account that is not enrolled, such as one made by signing in on 1.0;
    /// - damaged files and those of another schema version (``queuedCommands()``);
    /// - a file whose ID already waits in the new folder with other content.
    ///
    /// A sign-out on 1.0 retires the account, but leaves the folders 1.0 doesn't know. So what a
    /// retired account that is no longer enrolled has waiting anywhere is removed here. While one is
    /// still enrolled its sign-out was interrupted, and the user is asked first.
    /// - Parameter enrolled: every account on this device, from an account list that was read.
    package func secureWaitingCommands(of enrolled: Set<String>) {
        // The usual case by far; nothing to lock or to create a folder for.
        guard waitingFolders.contains(where: { Self.listing(of: $0)?.isEmpty == false }) else { return }
        try? withQueueLock {
            // Unreadable: nobody can say whose commands may stay.
            let retired = Set(try retiredAccounts())
            for folder in waitingFolders {
                for file in Self.listing(of: folder) ?? [] where file.pathExtension == "json" {
                    guard let data = try? Data(contentsOf: file),
                        case let .account(owner, _) = Self.owner(of: data, in: file, sealed: folder == sealedFolder)
                    else { continue }
                    if retired.contains(owner) {
                        if !enrolled.contains(owner) { try? FileManager.default.removeItem(at: file) }
                    } else if enrolled.contains(owner), earlierFolders.contains(folder),
                        Self.version(of: data) == ExtensionSchema.version
                    {
                        try? secure(file, holding: ExtensionCoder.decode(ExtensionCommand.self, from: data))
                    }
                }
            }
        }
    }

    /// Renames `file`, which holds `command`, into the folder where it would be queued now. For a
    /// caller that holds the queue's lock.
    private func secure(_ file: URL, holding command: ExtensionCommand) throws {
        let manager = FileManager.default
        let target = self.file(of: command)
        guard manager.fileExists(atPath: target.path) else {
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            return try manager.moveItem(at: file, to: target)
        }
        // Moved before, then the old file came back. Never two copies.
        if try ExtensionCoder.decode(ExtensionCommand.self, from: Data(contentsOf: target)) == command {
            try manager.removeItem(at: file)
        }
    }

    /// The IDs of the commands queued for `account`, as the sign-out question counts them:
    /// those of this schema version, and those of another version whose file names the
    /// account (another build may still take them in). Damaged files and files named after
    /// another ID are left out, as they can never be applied; nothing is removed here.
    /// Sealed shares count too (issue #81), without being opened.
    ///
    /// - Returns: `nil` when the queue could not be read: a folder or file that cannot be
    ///   read, or a file of another version that does not say whose it is, may hold the
    ///   account's saves, which is not the same as nothing waiting. Every folder counts
    ///   (audit R7).
    public func queuedCommandIDs(for account: String) -> Set<CommandID>? {
        commandIDs(for: account, in: waitingFolders)
    }

    /// ``queuedCommandIDs(for:)`` without the sealed shares: what only an open account can
    /// take in. A sealed share waits for its account however often another one opens.
    package func unsealedCommandIDs(for account: String) -> Set<CommandID>? {
        commandIDs(for: account, in: queueFolders)
    }

    private func commandIDs(for account: String, in folders: [URL]) -> Set<CommandID>? {
        var ids: Set<CommandID> = []
        for folder in folders {
            // Some Foundation implementations return an empty listing for a regular file.
            // Only a missing queue or a readable directory can establish that no saves exist.
            guard let files = Self.listing(of: folder) else { return nil }
            for file in files where file.pathExtension == "json" {
                let data: Data
                do {
                    data = try Data(contentsOf: file)
                } catch {
                    // Taken in and removed since the folder was listed (or moved to one that
                    // is listed after it).
                    if Self.isMissing(error) { continue }
                    return nil
                }
                switch Self.owner(of: data, in: file, sealed: folder == sealedFolder) {
                case let .account(owner, id):
                    if owner == account { ids.insert(id) }
                case .unknown:
                    return nil
                case .neverApplied:
                    continue
                }
            }
        }
        return ids
    }

    /// Removes a command from the queue (the app stored it, or it can never be applied).
    public func removeCommand(_ id: CommandID) {
        guard id.isWellFormed else { return }
        for file in files(of: id) { try? FileManager.default.removeItem(at: file) }
    }

    /// Intake may have suspended after reading the queue. An ID alone does not
    /// authorize deleting a replacement from another account or a revised draft.
    package func removeCommand(ifMatching original: ExtensionCommand) {
        guard original.id.isWellFormed else { return }
        try? withQueueLock {
            // In any folder: an earlier build's command may have moved meanwhile.
            for file in files(of: original.id) {
                guard let data = try? Data(contentsOf: file),
                    let current = try? ExtensionCoder.decode(ExtensionCommand.self, from: data), current == original
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Removes `command`, which an account that is not the open one left in the queue, once that
    /// account signed out for good. Not while the record can't say so: ``isRetired(_:)`` blocks access
    /// then, but the account may be enrolled, and this may be all there is of what the user typed.
    /// - Returns: whether its account signed out.
    package func removeCommandOfSignedOutAccount(_ command: ExtensionCommand) -> Bool {
        guard retirement(of: command.accountID) == .retired else { return false }
        removeCommand(ifMatching: command)
        return true
    }

    // MARK: - Plain text from before the encryption (issue #81)

    /// What still waits for `account` in the plain queue, from every folder, oldest first. Unlike
    /// ``queuedCommands()`` it only looks: no file is removed or moved, and no other account's is
    /// returned. Damaged files and those of another schema version are left out.
    /// - Returns: `nil` when a folder cannot be listed, which is not the same as nothing waiting.
    package func waitingCommands(for account: String) -> [ExtensionCommand]? {
        var found: [CommandID: ExtensionCommand] = [:]
        for folder in queueFolders {
            guard let files = Self.listing(of: folder) else { return nil }
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file), Self.version(of: data) == ExtensionSchema.version,
                    let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: data),
                    command.accountID == account, file.lastPathComponent == Self.fileName(command.id),
                    found[command.id] == nil
                else { continue }
                found[command.id] = command
            }
        }
        return ExtensionCommand.inOrder(Array(found.values))
    }

    /// Whether `original` still waits exactly as it was read, for an account that has not signed
    /// out. Asked right before it is acted on.
    package func isQueued(_ original: ExtensionCommand) -> Bool {
        guard original.id.isWellFormed else { return false }
        let isWaiting = try? withQueueLock {
            !isRetired(original.accountID)
                && files(of: original.id).contains { file in
                    guard let data = try? Data(contentsOf: file) else { return false }
                    return (try? ExtensionCoder.decode(ExtensionCommand.self, from: data)) == original
                }
        }
        return isWaiting ?? false
    }

    /// Deletes `original` because the user said so. A file that holds anything else by now stays.
    /// - Returns: whether nothing waits under its ID any more.
    /// - Throws: when the file could not be read or deleted; it is still waiting then.
    package func discardCommand(_ original: ExtensionCommand) throws -> Bool {
        guard original.id.isWellFormed else { return false }
        return try withQueueLock {
            guard !isRetired(original.accountID) else { return false }
            var isGone = true
            for file in files(of: original.id) {
                let data: Data
                do { data = try Data(contentsOf: file) } catch  where Self.isMissing(error) { continue }
                guard (try? ExtensionCoder.decode(ExtensionCommand.self, from: data)) == original else {
                    isGone = false
                    continue
                }
                try FileManager.default.removeItem(at: file)
            }
            return isGone
        }
    }

    /// Removes every queued command (sign-out: nothing is kept for a later account).
    public func removeAllCommands() {
        for folder in waitingFolders { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: - Open requests (extensions → app)

    /// Asks the app to open `place` (the latest request wins).
    public func requestOpen(_ place: SharedOpenRequest.Place, at date: Date) throws {
        let data = try ExtensionCoder.encode(SharedOpenRequest(place: place, requestedAt: date))
        try withQueueLock { try write(data, to: openRequestFile) }
    }

    /// Takes the waiting request; it is gone afterwards. `nil` when there is none, or it is
    /// not fresh at `now` (``SharedOpenRequest/isFresh(at:)``).
    public func takeOpenRequest(now: Date) -> SharedOpenRequest? {
        // Claim the same file we read. A concurrent control must not lose its replacement
        // request, and a request that could not be removed must not be opened twice.
        let claimed = try? withQueueLock {
            let data = try Data(contentsOf: openRequestFile)
            try FileManager.default.removeItem(at: openRequestFile)
            return data
        }
        guard let data = claimed, Self.version(of: data) == ExtensionSchema.version,
            let request = try? ExtensionCoder.decode(SharedOpenRequest.self, from: data), request.isFresh(at: now)
        else { return nil }
        return request
    }

    // MARK: - Sign-out

    /// Signs `account` out of the shared folder for good, when the user confirmed a sign-out
    /// or an account switch (audit 1). Everything happens under the queue's lock, so no
    /// extension can queue anything for the account in between:
    /// 1. what the account has waiting is read (``queuedCommandIDs(for:)``, `nil` when
    ///    unreadable) and `confirm` decides whether the user was warned about it; when it
    ///    says no, nothing changes;
    /// 2. the account is recorded as retired: from now on ``enqueue(_:)`` refuses its
    ///    commands and ``writeState(_:)`` its Today state, in every process;
    /// 3. the signed-out state is written, and the account's commands (sealed shares too), its lists
    ///    for the widgets, its destinations in the share sheet, the address for sealed shares and
    ///    the open request are removed. Other accounts' commands stay.
    ///
    /// - Parameter confirm: runs under the lock; it must not change this container, which would
    ///   wait for the lock forever.
    /// - Returns: `true` once the account is retired; `false` when `confirm` said no.
    /// - Throws: when the account could not be recorded as retired (the folder cannot be
    ///   written): then nothing was removed, and it can still be saved for.
    @discardableResult
    public func retire(_ account: String, if confirm: (Set<CommandID>?) -> Bool) throws -> Bool {
        try withQueueLock {
            guard confirm(queuedCommandIDs(for: account)) else { return false }
            try recordRetired(account)
            // The fence is up; a signed-out state that cannot be written now is written by
            // the app's reset after the sign-out, which tries again. Meanwhile the account's
            // state reads as signed out (``readState()``, audit 6).
            _ = try? storeState(.signedOut)
            try? removeWidgetLists(of: account)
            try? removeShareChoices(of: account, signedOut: true)
            try? removeWithheld(account)
            removeCommands(of: account)
            try? FileManager.default.removeItem(at: openRequestFile)
            return true
        }
    }

    /// Also block access if the retirement record exists but cannot be verified.
    public func isRetired(_ account: String) -> Bool {
        (try? retiredAccounts().contains(account)) ?? true
    }

    /// What the retirement record says about an account (``retirement(of:)``).
    public enum Retirement: Hashable, Sendable {
        case retired
        case notRetired
        /// The record exists but cannot be read now (before the first unlock after a restart,
        /// an I/O error): look again later.
        case unreadable
        /// Nothing will say: the record is damaged, or there is no shared folder to look in.
        case unknown
    }

    /// Whether `account` is retired, for a decision that must not take "cannot say" for an
    /// answer. ``isRetired(_:)`` blocks access in that case, which is no proof of a sign-out.
    public func retirement(of account: String) -> Retirement {
        do {
            return try retiredAccounts().contains(account) ? .retired : .notRetired
        } catch is DecodingError {
            return .unknown
        } catch {
            return .unreadable
        }
    }

    /// What sign-out leaves, once the account closed in the app: the signed-out state and no
    /// open request.
    /// - Parameter account: the account that was open. It is retired (if the confirmation
    ///   did not do that already), and only its commands are removed: what another account
    ///   queued is never removed by this one's cleanup. `nil` when the app did not have an
    ///   account open (a launch while signed out): then every command goes, as nobody can
    ///   take it in.
    /// - Returns: `true` when the state file changed.
    /// - Throws: if the lock, retirement record or signed-out state is unavailable.
    @discardableResult
    public func reset(retiring account: String? = nil) throws -> Bool {
        try reset(retiring: account, preservingQueue: false)
    }

    /// A retry must still fence the old publisher but cannot discard any more saves.
    package func reset(retiring account: String?, preservingQueue: Bool) throws -> Bool {
        try withQueueLock {
            if let account {
                do {
                    try recordRetired(account)
                } catch {
                    // Hide titles if possible, but keep the retirement pending. A
                    // neutral snapshot alone cannot prevent a late write from A.
                    _ = try? storeState(.signedOut)
                    throw error
                }
            }
            if !preservingQueue {
                if let account {
                    removeCommands(of: account)
                } else {
                    removeAllCommands()
                }
                try? FileManager.default.removeItem(at: openRequestFile)
            }
            // The names of whoever signed out. Without an account nobody is enrolled.
            if let account {
                try? removeShareChoices(of: account, signedOut: true)
                // The retirement says more, and lasts.
                try? removeWithheld(account)
            } else {
                _ = try? removeShareChoices()
            }
            return try storeState(.signedOut)
        }
    }

    // MARK: - Coordination with the extensions

    /// Runs `body` while this process holds the queue's lock (`queue.lock`, `flock(2)`),
    /// which the app and every extension take for each change of the queue and the Today
    /// state, so a sign-out and a save never interleave (audit 1). Held only for `body`,
    /// which must be short and must not wait for anything: a process suspended while it
    /// holds a lock in the App Group container is ended by the system.
    /// - Parameter waiting: `false` fails at once with ``SharedContainerError/lockUnavailable``
    ///   while another holder has it (tests).
    func withQueueLock<T>(waiting: Bool = true, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let descriptor = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw SharedContainerError.lockUnavailable }
        defer { close(descriptor) }
        let operation = waiting ? LOCK_EX : LOCK_EX | LOCK_NB
        while flock(descriptor, operation) != 0 {
            guard errno == EINTR else { throw SharedContainerError.lockUnavailable }
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    var lockFile: URL { url.appendingPathComponent("queue.lock", isDirectory: false) }
    var retiredFile: URL { url.appendingPathComponent("retired-accounts.json", isDirectory: false) }

    /// How many signed-out accounts are remembered; only a publisher or an extension that is
    /// still finishing can name one, moments after its sign-out.
    static let retiredLimit = 32

    private struct RetiredAccounts: Codable {
        var version = ExtensionSchema.version
        var accounts: [String]
    }

    /// Only a missing file means no account has signed out yet.
    private func retiredAccounts() throws -> [String] {
        do {
            let data = try Data(contentsOf: retiredFile)
            return try ExtensionCoder.decode(RetiredAccounts.self, from: data).accounts
        } catch  where Self.isMissing(error) {
            return []
        }
    }

    /// For a caller that holds the queue's lock.
    private func recordRetired(_ account: String) throws {
        var accounts: [String]
        do {
            accounts = try retiredAccounts().filter { $0 != account }
        } catch is DecodingError {
            // Only a new retirement can replace a damaged record. Never overwrite one
            // we temporarily cannot read (for example while the device is locked).
            accounts = []
        }
        accounts.append(account)
        if accounts.count > Self.retiredLimit { accounts.removeFirst(accounts.count - Self.retiredLimit) }
        try write(ExtensionCoder.encode(RetiredAccounts(accounts: accounts)), to: retiredFile)
    }

    /// Removes the commands of `account`, of any schema version and in every folder, and
    /// leaves the others. For a caller that holds the queue's lock.
    private func removeCommands(of account: String) {
        removeInterruptedSeals()
        for folder in waitingFolders {
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                    case let .account(owner, _) = Self.owner(of: data, in: file, sealed: folder == sealedFolder),
                    owner == account
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Whose a queued file is.
    private enum Owner {
        case account(String, CommandID)
        /// Of another schema version, without an account this build can read.
        case unknown
        /// Damaged, or named after another ID: never applied by anybody.
        case neverApplied
    }

    /// - Parameter sealed: `file` holds a ``SealedShare``, whose envelope says whose it is.
    private static func owner(of data: Data, in file: URL, sealed: Bool) -> Owner {
        struct Envelope: Decodable {
            var version: Int
            var accountID: String?
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data) else { return .neverApplied }
        guard envelope.version == ExtensionSchema.version else {
            return envelope.accountID.map { .account($0, CommandID(file.deletingPathExtension().lastPathComponent)) }
                ?? .unknown
        }
        let named: (account: String, id: CommandID)?
        if sealed {
            named = (try? ExtensionCoder.decode(SealedShare.self, from: data)).map { ($0.accountID, $0.id) }
        } else {
            named = (try? ExtensionCoder.decode(ExtensionCommand.self, from: data)).map { ($0.accountID, $0.id) }
        }
        guard let named, file.lastPathComponent == fileName(named.id) else { return .neverApplied }
        return .account(named.account, named.id)
    }

    /// Whether `error` says that a file or folder does not exist.
    static func isMissing(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return true
        }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOENT) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isMissing(underlying)
        }
        return false
    }

    // MARK: - Files

    /// Where `command` is queued: a completion or reopen in `widget-changes/`, a share in `shares/`.
    func file(of command: ExtensionCommand) -> URL {
        let folder =
            switch command.action {
            case .complete, .reopen: widgetChangesFolder
            case .create: sharesFolder
            }
        return folder.appendingPathComponent(Self.fileName(command.id), isDirectory: false)
    }

    /// Every place a command with `id` can be queued, in the readers' order.
    private func files(of id: CommandID) -> [URL] {
        queueFolders.map { $0.appendingPathComponent(Self.fileName(id), isDirectory: false) }
    }

    /// The files in `folder`; empty when there is no such folder, `nil` when it cannot be
    /// listed (also a file in its place).
    static func listing(of folder: URL) -> [URL]? {
        let manager = FileManager.default
        do {
            // Query only the file kind, without requesting timestamps or assuming a trailing slash.
            let entry = URL(fileURLWithPath: folder.path, isDirectory: false)
            let kind = try entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard kind.isDirectory == true, kind.isSymbolicLink == false else { return nil }
            return try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])
        } catch {
            return isMissing(error) ? [] : nil
        }
    }

    /// The largest file a widget completion or reopen can be: its IDs are at most 64 bytes
    /// (``Identifier/isWellFormed``) and the account's at most 256 (``SharedAccount/isUsableID(_:)``),
    /// so a larger file in `queue/` is a share and is not read for the widget (audit R7).
    static let maximumCompletionFileSize = 8_192

    private enum QueuedCompletion {
        case found(ExtensionCommand)
        /// None here: a share, a file of another version, a damaged file, or one gone since
        /// the folder was listed.
        case absent
        case unreadable
    }

    /// The completion or reopen of this schema version in `file`, named after its ID.
    /// - Parameter peeking: `file` may be a share (in `queue/`): one too large to be a
    ///   completion is not read, and a smaller one is decoded whole only once its action
    ///   says it is a completion or a reopen.
    private static func completion(in file: URL, peeking: Bool) -> QueuedCompletion {
        if peeking, let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > maximumCompletionFileSize
        {
            return .absent
        }
        let data: Data
        do {
            data = try Data(contentsOf: file)
        } catch {
            return isMissing(error) ? .absent : .unreadable
        }
        if peeking {
            guard let header = try? JSONDecoder().decode(ActionHeader.self, from: data),
                header.version == ExtensionSchema.version, header.isCompletion
            else { return .absent }
        }
        guard version(of: data) == ExtensionSchema.version,
            let command = try? ExtensionCoder.decode(ExtensionCommand.self, from: data),
            file.lastPathComponent == fileName(command.id)
        else { return .absent }
        switch command.action {
        case .complete, .reopen: return .found(command)
        case .create: return .absent
        }
    }

    /// The version and the action's case of a queued file, without what the action holds: a
    /// share's title and notes are not decoded.
    private struct ActionHeader: Decodable {
        var version: Int
        var isCompletion: Bool

        private enum Keys: String, CodingKey {
            case version, action
        }

        private struct Case: CodingKey {
            var stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { nil }
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            version = try container.decode(Int.self, forKey: .version)
            let cases = try container.nestedContainer(keyedBy: Case.self, forKey: .action).allKeys.map(\.stringValue)
            isCompletion = cases == ["complete"] || cases == ["reopen"]
        }
    }

    static func fileName(_ id: CommandID) -> String {
        "\(id.rawValue).json"
    }

    func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: Self.writingOptions)
    }

    /// What a process that was ended while it wrote left next to its target: a whole Today list or
    /// share under a temporary name, which nothing reads and no sign-out would find. For a caller that
    /// holds the queue's lock, as every writer does: no write is on its way then, and one that was
    /// interrupted never counted as saved. Sealed shares have their own
    /// (``removeInterruptedSeals()``).
    func removeInterruptedWrites() {
        for folder in [url] + queueFolders {
            for file in Self.listing(of: folder) ?? [] {
                // Leave unknown files alone, including data written by a later app version.
                let name = file.lastPathComponent
                guard name.contains(".json.sb-") || name.hasPrefix(".dat.nosync"),
                    !file.pathExtension.isEmpty, file.pathExtension != "json",
                    (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// The `version` of a shared file, without decoding the rest; `nil` when unreadable.
    static func version(of data: Data) -> Int? {
        struct Header: Decodable { var version: Int }
        return (try? JSONDecoder().decode(Header.self, from: data))?.version
    }
}

public enum SharedContainerError: Error, Hashable, Sendable {
    /// A command ID that cannot be a file name (never generated by this app).
    case malformedCommandID
    /// The account signed out on this device (``SharedContainer/retire(_:if:)``): nothing is
    /// queued or published for it any more.
    case accountSignedOut
    /// The open account's content stays in the app (issue #81): nothing is queued for it as
    /// plain text.
    case contentWithheld
    /// A share cannot be sealed (issue #81): the address is damaged or another account's, or
    /// this system has no CryptoKit.
    case shareInboxUnavailable
    /// The app does not offer a share's destination any more (issue #60), or it is malformed.
    case shareTargetUnavailable
    /// The queue's lock could not be taken.
    case lockUnavailable
}
