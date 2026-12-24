#if os(iOS)
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge

/// What a Watch app in front may ask of an encrypted account (issue #81,
/// ``ProtectedWatchAccess``), read from the account's own repository.
///
/// The account's ``IntegrationPrivacy`` stays unknown for its whole session, so no widget, no
/// index and no file ever gets its content. As for the App Intents the user runs
/// (``AccountSession/isUnlocked(for:)``), the session itself is asked instead, at each use:
/// whether `repository` is still the open account's own and its encrypted session is verified and
/// unlocked.
extension ProtectedWatchAccess.Port {
    /// - Parameters:
    ///   - repository: the account's own repository, as `PhoneWatchLink.start` got it.
    ///   - session: asked at each use, and held weakly: without it the account counts as locked.
    @MainActor
    static func repository(_ repository: any Repository, accountKey: String, session: AccountSession) -> Self {
        let target = IntentTarget(repository: repository, owner: .account(AccountID(rawValue: accountKey)))
        return Self(
            status: { [weak session] in
                guard let session else { return .locked }
                if session.isUnlocked(for: target) { return .unlocked }
                return session.encryptedSessionStatus == .verifying ? .checking : .locked
            },
            waitUntilChecked: { [weak session] in await session?.waitUntilEncryptionVerified() },
            projects: { [weak session] in ProtectedWatchProjects(folder: session?.dataFolder).chosen },
            reading: repository, accountKey: accountKey)
    }

    /// The port on `repository` with an account state of the caller's (tests).
    /// - Parameter projects: the projects chosen for the Watch, read for each answer.
    @MainActor
    init(
        status: @escaping @MainActor @Sendable () -> ProtectedWatchAccess.Status,
        waitUntilChecked: @escaping @MainActor @Sendable () async -> Void = {},
        projects: @escaping @MainActor @Sendable () -> [ProjectID] = { [] },
        reading repository: any Repository, accountKey: String
    ) {
        let live = repository as? LiveRepository
        self.init(
            status: status,
            waitUntilChecked: waitUntilChecked,
            // Issue #334: without the tasks assigned to others while the lists leave them out.
            today: { OthersTasksFilter.todayAhead(of: repository) },
            completedToday: { OthersTasksFilter.completedToday(of: repository) },
            lists: { PhoneWatchLists.source(of: repository, accountKey: accountKey, projects: projects()) },
            task: { try await repository.currentTask($0) },
            // An encrypted account sends a change to a shared project unencrypted, and only after
            // a question in one of Dayline's windows. Nobody answers one here.
            allowsChange: { task in
                let projects = try await repository.currentProjects()
                return await !repository.currentTeam().sharesTasks(of: task.projectID, in: projects)
            },
            perform: { try await CompletionCascade.perform($0, for: $1, on: repository, fromWatch: true) },
            dayStartMinutes: { live?.dayStartMinutes })
    }
}
#endif
