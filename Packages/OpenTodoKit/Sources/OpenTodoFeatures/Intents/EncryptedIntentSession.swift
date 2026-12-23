import Foundation
import OpenTodoModel
import OpenTodoRepository

// Siri and Shortcuts in an encrypted account (issue #81). The account's policy stays
// ``IntegrationPrivacy/unknown`` for its whole session, so nothing it holds is listed, indexed
// or copied outside the app. An App Intent is different: it runs in the app's own process, on
// the open account's repository, and only when somebody runs it. So the intents, and nothing
// else, also ask the session itself whether the account is unlocked right now.

extension AccountSession {
    /// Whether `target` is the open account's own repository and its encrypted session is
    /// unlocked at this moment. `false` for every other state, an account without encryption
    /// included: a session that is verifying, locked, paused, blocked or closed, another
    /// account, and an earlier repository of the same account.
    public func isUnlocked(for target: IntentTarget) -> Bool {
        guard contentExposure == .restricted, encryptedSessionStatus == .unlocked, let account, let repository
        else { return false }
        return target.owner == .account(account.id) && target.isBound(to: repository)
    }

    /// Waits while the encrypted session has not checked the account's profile yet, at most
    /// `limit`: the system can launch the app for an intent, which then runs before the first
    /// exchange. Returns at once in every other state. It starts no exchange itself (opening the
    /// account does), so offline the time runs out and ``isUnlocked(for:)`` is still `false`.
    public func waitUntilEncryptionVerified(
        atMost limit: Duration = .seconds(5), checkingEvery interval: Duration = .milliseconds(100)
    ) async {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: limit)
        while contentExposure == .restricted, repository != nil, encryptedSessionStatus == .verifying,
            clock.now < end, !Task.isCancelled
        {
            try? await Task.sleep(for: interval)
        }
    }
}

extension IntentTarget {
    /// Whether the target works on `account`, an account's own repository, also when it sees
    /// it through the chosen workspace (``WorkspaceScopedRepository``).
    func isBound(to account: any Repository) -> Bool {
        (repository.unscoped as AnyObject) === (account as AnyObject)
    }
}

extension Team {
    /// Whether a change to a task in `project` goes to the members of a shared project: the
    /// project or one above it is shared.
    ///
    /// An encrypted account sends such a change unencrypted, and only after the user confirmed
    /// it in one of Dayline's windows (``SharedDisclosurePrompt``). An intent runs without a
    /// window, where nobody answers, so it refuses the change before it starts.
    public func sharesTasks(of project: ProjectID?, in projects: [Project]) -> Bool {
        var next = project
        var seen: Set<ProjectID> = []
        while let id = next, seen.insert(id).inserted {
            if isShared(id) { return true }
            next = projects.first { $0.id == id }?.parentID
        }
        return false
    }
}
