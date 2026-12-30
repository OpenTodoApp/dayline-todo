import Foundation
import OpenTodoModel

// `widget-lists.json` (issue #128): the lists a widget can be set to, next to the Today state and
// bound to it. The file is only ever written while `today.json` names the same account with its
// tasks, and every state that doesn't takes it away under the same lock (``storeState(_:)``). So a
// signed-out account, one that turned out to be encrypted and another account's widgets need no rule
// of their own. The one exception is an account that is withheld until its next sign-in
// (``isWithheldUntilSignIn(_:)``): it is looked up here too, for a state that could not be replaced.

extension SharedContainer {
    var widgetListsFile: URL { url.appendingPathComponent("widget-lists.json", isDirectory: false) }

    /// What reading the lists found, as ``StateRead`` tells it for Today.
    public enum WidgetListsRead: Hashable, Sendable {
        case lists(SharedWidgetLists)
        /// None that can be shown: not written yet, of a signed-out account, another version, damaged.
        case missing
        /// There are some, but they cannot be read now: look again later.
        case unavailable
    }

    public func widgetListsRead() -> WidgetListsRead {
        let data: Data
        do {
            data = try Data(contentsOf: widgetListsFile)
        } catch {
            return Self.isMissing(error) ? .missing : .unavailable
        }
        guard let lists = Self.widgetLists(from: data), !isRetired(lists.account.id),
            !isWithheldUntilSignIn(lists.account.id)
        else { return .missing }
        return .lists(lists)
    }

    /// The lists of the account whose Today the widgets may show now; `nil` for every other reason.
    public func shownWidgetLists() -> SharedWidgetLists? {
        guard let account = readState()?.account, case let .lists(lists) = widgetListsRead(), lists.account == account
        else { return nil }
        return lists
    }

    /// Writes `lists` unless the stored ones say the same.
    /// - Returns: the lists that a widget draws differently now; empty when nothing was written.
    /// - Throws: ``SharedContainerError/accountSignedOut`` or ``SharedContainerError/contentWithheld``
    ///   when the Today state does not show this account's tasks (any more, or not yet). Nothing is
    ///   written then, or when the file can't be.
    @discardableResult
    public func writeWidgetLists(_ lists: SharedWidgetLists) throws -> Set<WidgetListPlace> {
        // Encoded before the lock is taken: it is held for the shortest time.
        let data = try ExtensionCoder.encode(lists)
        return try withQueueLock {
            // Check the owner and both records under the queue lock, exactly as for a timeline.
            // On a read error Today may already be in place and never trigger another write.
            switch stateReadForTimeline() {
            case .unavailable:
                throw CocoaError(.fileReadUnknown)
            case let .state(state) where state.account == lists.account && !state.isWithheld:
                break
            case let .state(state) where state.isWithheld:
                throw SharedContainerError.contentWithheld
            default:
                // A withheld account can still be on record while another account owns Today.
                if isWithheldUntilSignIn(lists.account.id) { throw SharedContainerError.contentWithheld }
                throw SharedContainerError.accountSignedOut
            }
            let stored = (try? Data(contentsOf: widgetListsFile)).flatMap(Self.widgetLists)
            if let stored, stored.hasSameContent(as: lists) { return [] }
            try write(data, to: widgetListsFile)
            return lists.changes(from: stored)
        }
    }

    /// Takes the lists out of the folder. For a caller that holds the queue's lock.
    func removeWidgetLists() throws {
        do {
            try FileManager.default.removeItem(at: widgetListsFile)
        } catch  where Self.isMissing(error) {}
    }

    /// ``removeWidgetLists()`` when they are of `account`, or of one that can't be told. For a caller
    /// that holds the queue's lock.
    func removeWidgetLists(of account: String) throws {
        guard let data = try? Data(contentsOf: widgetListsFile), let lists = Self.widgetLists(from: data),
            lists.account.id != account
        else { return try removeWidgetLists() }
    }

    private static func widgetLists(from data: Data) -> SharedWidgetLists? {
        guard version(of: data) == ExtensionSchema.version else { return nil }
        return try? ExtensionCoder.decode(SharedWidgetLists.self, from: data)
    }

    // MARK: - Checking off once

    /// ``enqueue(_:refusesWithheld:)`` for a completion, unless one of the same row waits already: a
    /// task can be in several widgets, and one that was not drawn again yet still offers it. Looked up
    /// and written under one lock, so two taps never both add one. After a reopen that still waits, it
    /// is performed after that one, also when the clock was set back (``ExtensionCommand/follows``).
    /// - Returns: whether `command` was added.
    @discardableResult
    public func enqueueCompletion(_ command: ExtensionCommand) throws -> Bool {
        guard command.id.isWellFormed else { throw SharedContainerError.malformedCommandID }
        return try withQueueLock {
            guard !isRetired(command.accountID) else { throw SharedContainerError.accountSignedOut }
            // Not readable now: added. The app completes a task once, however often it is asked to.
            let waiting = queuedCompletions().commands ?? []
            guard !WidgetCompletion.checked(by: waiting, of: command.accountID).contains(command.shown) else {
                return false
            }
            try write(ExtensionCoder.encode(command.placed(after: waiting)), to: file(of: command))
            return true
        }
    }
}
