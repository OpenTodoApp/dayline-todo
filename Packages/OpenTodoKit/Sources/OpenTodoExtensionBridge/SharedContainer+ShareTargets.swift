import Foundation
import OpenTodoModel

// The shared folder's part of the share sheet's destinations with several accounts (issue #60):
// the Inboxes the app offers there, of the open account and of the others, the user's "Default
// for New Tasks", and a share bound to the one that was picked. Every write happens under the
// queue's lock, so a sign-out and a share never interleave.
//
// The file exists while several accounts are enrolled, and with a single one while the user has a
// default or lost it. Without the file the share sheet saves to the open account's Inbox.

/// An Inbox a shared task can go to: an account and one of its workspaces.
public struct ShareTarget: Hashable, Sendable, Codable {
    /// The app's local account ID, as in ``SharedAccount/id``.
    public var accountID: String
    /// `nil` when the account's server has no workspaces.
    public var workspaceID: WorkspaceID?

    public init(accountID: String, workspaceID: WorkspaceID? = nil) {
        self.accountID = accountID
        self.workspaceID = workspaceID
    }

    var isWellFormed: Bool { SharedAccount.isUsableID(accountID) && workspaceID?.isWellFormed != false }
}

/// A target with the names the share sheet shows for it. Only ever of an account that is known
/// not to be encrypted: an encrypted one is never named in the shared folder.
public struct ShareChoice: Hashable, Sendable, Codable, Identifiable {
    public var target: ShareTarget
    /// The account's name on this device.
    public var accountName: String
    /// `nil` when the account's server has no workspaces.
    public var workspaceName: String?
    /// The default workspace still has the server's name "Personal", which is shown translated.
    public var isUntouchedPersonal: Bool

    public var id: ShareTarget { target }

    public init(
        target: ShareTarget, accountName: String, workspaceName: String? = nil, isUntouchedPersonal: Bool = false
    ) {
        self.target = target
        self.accountName = accountName
        self.workspaceName = workspaceName
        self.isUntouchedPersonal = isUntouchedPersonal
    }
}

/// `share-destinations.json`: what the app offers the share sheet while several accounts are
/// enrolled. Only the app writes it.
public struct ShareChoices: Hashable, Sendable, Codable {
    public var version: Int
    public var choices: [ShareChoice]
    /// The user's "Default for New Tasks"; `nil` when there is none among ``choices``.
    public var preferred: ShareTarget?
    /// The list may lack a destination, or the default is not in it: a single choice is then no
    /// answer to where the task goes, and the user picks.
    public var mustChoose: Bool

    /// - Parameter preferred: the user's default, wherever it points. One that is not among
    ///   `choices` is never replaced by another destination: the user has to pick.
    public init(
        choices: [ShareChoice], preferred: ShareTarget? = nil, mustChoose: Bool = false,
        version: Int = ExtensionSchema.version
    ) {
        self.version = version
        self.choices = choices
        let isOffered = choices.contains { $0.target == preferred }
        self.preferred = isOffered ? preferred : nil
        self.mustChoose = mustChoose || (preferred != nil && !isOffered)
    }

    func contains(_ target: ShareTarget) -> Bool { choices.contains { $0.target == target } }

    var isWellFormed: Bool {
        version == ExtensionSchema.version && choices.allSatisfy(\.target.isWellFormed)
            && Set(choices.map(\.target)).count == choices.count && preferred.map(contains) != false
    }

    /// Without the accounts in `gone`. Losing the default never makes another one the default.
    /// - Parameter signedOut: `false` when the account is still enrolled, so a destination is
    ///   missing from the list.
    func removing(signedOut: Bool, _ gone: (String) -> Bool) -> ShareChoices {
        guard choices.contains(where: { gone($0.target.accountID) }) else { return self }
        return ShareChoices(
            choices: choices.filter { !gone($0.target.accountID) }, preferred: preferred,
            mustChoose: mustChoose || !signedOut)
    }
}

/// One destination in the share sheet.
public enum ShareOption: Hashable, Sendable, Identifiable {
    /// An Inbox of an account without encryption, named.
    case inbox(ShareChoice)
    /// The Inbox of the open encrypted account (issue #81). It is not named: the shared folder
    /// says nothing about it.
    case sealed(SharedAccount)

    public var id: ShareOption { self }

    /// The most bytes a title or notes saved there may take (``ShareDestination/maximumTextBytes``).
    public var maximumTextBytes: Int {
        switch self {
        case .inbox: SyncValueSize.maximumBytes
        case .sealed: SyncValueSize.maximumBytesBeforeEncryption
        }
    }
}

/// The destinations the share sheet offers, and the one it may start with.
public struct ShareOffer: Hashable, Sendable {
    /// Never empty.
    public var options: [ShareOption]
    /// The user's default, or the only destination there is; `nil` when the user has to pick.
    public var preselected: ShareOption?

    public init(options: [ShareOption], preselected: ShareOption?) {
        self.options = options
        self.preselected = preselected
    }
}

/// What the share sheet opens with.
public enum ShareOpening: Hashable, Sendable {
    /// One account, or none that can be saved to (``SharedContainer/shareDestination()``).
    case single(ShareDestination)
    /// Several accounts are enrolled.
    case choose(ShareOffer)
}

extension SharedContainer {
    var shareChoicesFile: URL { url.appendingPathComponent("share-destinations.json", isDirectory: false) }

    enum ShareChoicesRead: Hashable {
        /// The app offers no choice: a single account, or it has not run since the update.
        case missing
        case found(ShareChoices)
        /// Damaged, of another version, or it cannot be read now. Which accounts there are is
        /// unknown, which is not the same as a single one.
        case unusable
    }

    /// The published destinations, without those of accounts that signed out on this device or are
    /// withheld until their next sign-in.
    func shareChoices() -> ShareChoicesRead {
        let read = storedShareChoices()
        guard case let .found(stored) = read else { return read }
        return .found(offerable(stored))
    }

    private func offerable(_ choices: ShareChoices) -> ShareChoices {
        choices.removing(signedOut: true, isRetired).removing(signedOut: false, isWithheldUntilSignIn)
    }

    /// The file as written, whichever accounts it names.
    private func storedShareChoices() -> ShareChoicesRead {
        let data: Data
        do {
            data = try Data(contentsOf: shareChoicesFile)
        } catch {
            return Self.isMissing(error) ? .missing : .unusable
        }
        guard Self.version(of: data) == ExtensionSchema.version,
            let stored = try? ExtensionCoder.decode(ShareChoices.self, from: data), stored.isWellFormed
        else { return .unusable }
        return .found(stored)
    }

    // MARK: - The destinations (app → Share extension)

    /// Offers the share sheet `choices`; `nil` takes them away (a single account, or none).
    /// - Returns: `true` when the file changed.
    /// - Throws: when nothing was written: the file still holds what it held.
    @discardableResult
    package func publishShareChoices(_ choices: ShareChoices?) throws -> Bool {
        guard let choices else {
            // The usual case by far; nothing to lock or to create a folder for.
            guard FileManager.default.fileExists(atPath: shareChoicesFile.path) else { return false }
            return try withQueueLock { try removeShareChoices() }
        }
        return try withQueueLock {
            let offered = offerable(choices)
            guard offered.isWellFormed else { throw SharedContainerError.shareTargetUnavailable }
            if storedShareChoices() == .found(offered) { return false }
            try write(ExtensionCoder.encode(offered), to: shareChoicesFile)
            return true
        }
    }

    /// Takes every destination of `account` away at once: its content stays in the app from now on
    /// (issue #81), so nothing more is queued for it as plain text and its names go. The other
    /// accounts' destinations stay, and none of them takes its place unasked.
    public func withdrawShareChoices(of account: String) throws {
        guard FileManager.default.fileExists(atPath: shareChoicesFile.path) else { return }
        try withQueueLock { try removeShareChoices(of: account, signedOut: false) }
    }

    /// For a caller that holds the queue's lock. A file that cannot be read may name the account,
    /// so an empty list takes its place until the app writes it again. Without the file the share
    /// sheet would take the open account for the only one.
    func removeShareChoices(of account: String, signedOut: Bool) throws {
        let rest: ShareChoices
        switch storedShareChoices() {
        case .missing: return
        case .unusable: rest = ShareChoices(choices: [], mustChoose: true)
        case let .found(stored):
            rest = stored.removing(signedOut: signedOut) { $0 == account }
            guard rest != stored else { return }
        }
        try write(ExtensionCoder.encode(rest), to: shareChoicesFile)
    }

    /// For a caller that holds the queue's lock.
    @discardableResult
    func removeShareChoices() throws -> Bool {
        do {
            try FileManager.default.removeItem(at: shareChoicesFile)
            return true
        } catch  where Self.isMissing(error) {
            return false
        }
    }

    // MARK: - Saving to one of them (Share extension → app)

    /// What the share sheet opens with now.
    ///
    /// - A state of another build: as with a single account.
    /// - Nobody open: the published Inboxes of the accounts that are still signed in. Only the
    ///   user's default is preselected. Without any, the share sheet says that nobody is signed in.
    /// - Several accounts: every published Inbox, and the open encrypted account's when a share can
    ///   be sealed for it. The user's default is preselected. Without one, a single destination is
    ///   only when nothing is missing from the list; else the user picks.
    public func shareOpening() -> ShareOpening {
        let open = shareDestination()
        switch open {
        case .openAppFirst: return .single(open)
        case .signedOut, .inbox, .sealedInbox, .appOnly: break
        }
        let published: ShareChoices
        switch shareChoices() {
        case .missing: return .single(open)
        case .unusable: return .single(open == .signedOut ? .signedOut : .openAppFirst)
        case let .found(choices): published = choices
        }
        var options = published.choices.map(ShareOption.inbox)
        if case let .sealedInbox(account) = open { options.append(.sealed(account)) }
        guard let first = options.first else {
            // The open account can be saved to, but the app does not offer it: it has to say why.
            if case .inbox = open { return .single(.openAppFirst) }
            return .single(open)
        }
        let preferred = published.choices.first { $0.target == published.preferred }.map(ShareOption.inbox)
        // The open account's content stays in the app and it is not in the list. While nobody is
        // open, no account is the obvious one.
        let isComplete = !published.mustChoose && open != .appOnly && open != .signedOut
        return .choose(
            ShareOffer(
                options: options, preselected: preferred ?? (isComplete && options.count == 1 ? first : nil)))
    }

    /// Queues `draft` as a new Inbox task for `option`, bound to its account and workspace. The
    /// open account does not matter: another one's share waits for it in the queue.
    ///
    /// The destination is looked up again under the queue's lock. Once the app took it away, or
    /// its account signed out, nothing is queued, and it is never replaced by another one
    /// (``ShareSaveResult/destinationUnavailable``).
    public func queueSharedTask(
        _ draft: SharedTaskDraft, to option: ShareOption, at date: Date, taskID: TaskID = .generate(),
        commandID: CommandID = .generate()
    ) throws -> ShareSaveResult {
        let target: ShareTarget
        switch option {
        case let .sealed(account):
            let result = try queueSharedTask(
                draft, at: date, shownFor: account, sealedOnly: true, taskID: taskID, commandID: commandID)
            switch result {
            case .notSignedIn, .accountChanged: return .destinationUnavailable
            default: return result
            }
        case let .inbox(choice): target = choice.target
        }
        let task = draft.taskDraft
        guard task.canSave else { return .titleMissing }
        let tooLong = task.fieldsTooLongToSync(maximumBytes: option.maximumTextBytes)
        guard tooLong.isEmpty else { return .tooLong(tooLong) }
        let command = ExtensionCommand(
            id: commandID, accountID: target.accountID,
            action: .create(taskID: taskID, title: task.trimmedTitle, notes: task.notes), issuedAt: date,
            source: .share, destination: ExtensionCommand.Destination(workspaceID: target.workspaceID))
        do {
            try enqueueShare(command, to: target)
        } catch SharedContainerError.accountSignedOut {
            return .destinationUnavailable
        } catch SharedContainerError.shareTargetUnavailable {
            return .destinationUnavailable
        }
        return .queued(command)
    }

    /// Adds a share for `target` to the queue, only while the app offers it.
    /// - Throws: ``SharedContainerError/accountSignedOut`` or
    ///   ``SharedContainerError/shareTargetUnavailable``; nothing is written then.
    func enqueueShare(_ command: ExtensionCommand, to target: ShareTarget) throws {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        let data = try ExtensionCoder.encode(command)
        try withQueueLock {
            guard !isRetired(target.accountID) else { throw SharedContainerError.accountSignedOut }
            // A state that withholds the account wins over a list that still names it.
            guard case let .found(choices) = shareChoices(), choices.contains(target),
                readState()?.withheldAccount?.id != target.accountID
            else { throw SharedContainerError.shareTargetUnavailable }
            try write(data, to: file(of: command))
        }
    }
}
