#if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// Exercises the regular server picker and routing on Mac and in the simulator, with
/// independent local stores and intentionally identical wire identifiers.
@MainActor
public enum SwitchingFixture {
    public static var requested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--fixtures") && arguments.contains("--switching-fixture")
    }

    /// With `--two-workspaces --revocable-alpha-team`, a UI test posts this Darwin notification
    /// when Alpha is to lose Team, as in a sync that no longer lists it. The test repeats the name.
    nonisolated static let revokeTeamNotification = "dayline.fixture.revoke-alpha-team"
    private static var revocable: FixtureRepository?

    /// With `--revocable-alpha-launch`, Alpha's Launch is shared and the user may edit it, and
    /// Alpha has a second project of the user's own, Garden. A UI test posts this Darwin
    /// notification when the user is to become a viewer of Launch, as in a sync that lists the
    /// new role. ``launchRevokedNotification`` answers. The test repeats the names and the IDs.
    nonisolated static let revokeLaunchNotification = "dayline.fixture.revoke-alpha-launch"
    /// Posted once Alpha's repository takes no more tasks for Launch.
    nonisolated static let launchRevokedNotification = "dayline.fixture.alpha-launch-revoked"

    /// With `--growing-alpha-inbox`, a UI test posts this Darwin notification when Alpha's Inbox is
    /// to get one more task, as from a sync, so its counts change whatever is on screen.
    /// ``taskAddedNotification`` answers. The test repeats the names.
    nonisolated static let addTaskNotification = "dayline.fixture.add-alpha-task"
    /// Posted once Alpha's repository has the task.
    nonisolated static let taskAddedNotification = "dayline.fixture.alpha-task-added"
    private static var growing: FixtureRepository?

    /// With `--hold-alpha-save`, Alpha's first new task is held before it is stored, so a UI test
    /// can switch servers during the save. This Darwin notification says that it is held. The test
    /// then posts ``storeHeldSaveNotification`` or ``failHeldSaveNotification``, and
    /// ``heldSaveEndedNotification`` answers. The test repeats the names. The accounts' drafts are
    /// files in a temporary folder of this launch: in memory they would end with the switch.
    nonisolated static let saveHeldNotification = "dayline.fixture.alpha-save-held"
    /// Alpha stores the held task.
    nonisolated static let storeHeldSaveNotification = "dayline.fixture.store-alpha-save"
    /// Alpha stores nothing, and the held save fails.
    nonisolated static let failHeldSaveNotification = "dayline.fixture.fail-alpha-save"
    /// Posted once Alpha has stored the held task or refused to.
    nonisolated static let heldSaveEndedNotification = "dayline.fixture.alpha-save-ended"
    /// Whether the held task is to be stored.
    private nonisolated static let heldSave = AsyncStream.makeStream(of: Bool.self)

    /// With `--encrypted-beta`, Beta uses end-to-end encryption. It stays enrolled, so Alpha still
    /// offers Combined Lists, but they leave Beta out. Never open it: its data is not encrypted.
    private static var encryptsBeta: Bool { ProcessInfo.processInfo.arguments.contains("--encrypted-beta") }

    /// `accounts.json` as 1.0.0 writes it after a sign-in: one account, and no
    /// `encryptionEnabled`. With `--profile-from-1.0`, the app's own registry reads this file, as
    /// in the first launch after the update, and its Alpha is the only account. The name tells
    /// it from the Alpha of the other launches. Invented values.
    private static let firstVersionAccounts = #"""
        {
          "accounts" : [
            {
              "account" : {
                "accountName" : "Alpha 1.0",
                "connectionMode" : "tunnelOnly",
                "server" : {
                  "url" : "https:\/\/alpha.example.test"
                },
                "serverVersion" : "1.20.0",
                "userID" : "user"
              },
              "id" : "switch-qa-Alpha",
              "signedInAt" : 1797850000.25,
              "status" : "active",
              "statusChange" : {
                "at" : 1797850000.25,
                "reason" : "signedIn"
              }
            }
          ],
          "currentID" : "switch-qa-Alpha",
          "pendingSignOuts" : [

          ]
        }
        """#

    private struct Offline: HTTPTransport {
        func send(_ request: HTTPRequest) async throws -> HTTPResponse { throw URLError(.notConnectedToInternet) }
    }

    public static func session() throws -> AccountSession {
        let credentials = InMemoryCredentialStore()
        let project = Project(id: "launch", name: "Launch")
        let enrolment = ProcessInfo.processInfo.arguments.contains("--enrol-server")
        let names = enrolment ? ["Alpha"] : ["Alpha", "Beta"]
        var accounts = try names.map { name in
            let id = AccountID(rawValue: "switch-qa-" + name)
            try credentials.setCredential(StoredCredential(value: "fixture"), .openTodoToken, for: id)
            return StoredAccount(
                id: id,
                account: SignedInAccount(
                    server: try ServerAddress(parsing: name.lowercased() + ".example.test"),
                    connectionMode: .tunnelOnly, accountName: name, userID: "user",
                    encryptionEnabled: name == "Beta" && encryptsBeta),
                signedInAt: Date())
        }
        var registry: any AccountRegistry = InMemoryAccountRegistry(
            AccountList(accounts: accounts, currentID: accounts.first?.id, format: .multiple))
        if ProcessInfo.processInfo.arguments.contains("--profile-from-1.0") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data(firstVersionAccounts.utf8).write(to: file)
            registry = FileAccountRegistry(fileURL: file)
            accounts = try registry.load().accounts
        }
        let holdsSave = ProcessInfo.processInfo.arguments.contains("--hold-alpha-save")
        let drafts = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let manager = AccountManager(
            registry: registry, credentials: credentials, presenter: nil,
            transport: Offline(), dataDirectory: holdsSave ? drafts : nil, allowsMultipleAccounts: true)
        let multiple = ProcessInfo.processInfo.arguments.contains("--two-workspaces")
        let losesLaunch = ProcessInfo.processInfo.arguments.contains("--revocable-alpha-launch")
        let emptyAccount = ProcessInfo.processInfo.arguments.contains("--empty-alpha") ? accounts.first?.id : nil
        let repositories = Dictionary(
            uniqueKeysWithValues: accounts.map { account in
                let personal = Workspace(id: "default", name: "Personal", isDefault: true)
                if account.id == emptyAccount {
                    return (account.id, FixtureRepository(projects: [], tasks: [], workspaces: [personal]))
                }
                let task = TaskItem(
                    id: "one", title: (account.account.accountName ?? "") + " only", projectID: project.id,
                    createdAt: Date(), position: 1)
                var workspaces = [personal]
                var tasks = [task]
                if account.id == accounts.first?.id, ProcessInfo.processInfo.arguments.contains("--long-inbox") {
                    for index in 1...32 {
                        tasks.append(
                            TaskItem(id: TaskID("book-\(index)"), title: "Return book \(index)", createdAt: Date()))
                    }
                }
                if multiple {
                    workspaces.append(Workspace(id: "team", name: "Team"))
                    tasks.append(
                        TaskItem(
                            id: "team-inbox", title: (account.account.accountName ?? "") + " team only",
                            workspaceID: "team", createdAt: Date()))
                }
                if ProcessInfo.processInfo.arguments.contains("--combined-dates") {
                    let today = CalendarDay(Date(), in: .current)
                    tasks.append(
                        TaskItem(
                            id: "late", title: "Take books back", due: .allDay(today.adding(days: -1)),
                            createdAt: Date()))
                    tasks.append(TaskItem(id: "now", title: "Water plants", due: .allDay(today), createdAt: Date()))
                    var deadline = TaskItem(id: "deadline", title: "Renew library card", createdAt: Date())
                    deadline.deadline = today.adding(days: 1)
                    tasks.append(deadline)
                }
                if losesLaunch, account.id == accounts.first?.id {
                    return (
                        account.id,
                        FixtureRepository(
                            projects: [project, Project(id: "garden", name: "Garden")], tasks: tasks,
                            workspaces: workspaces, team: launchTeam(role: .editor))
                    )
                }
                return (
                    account.id,
                    FixtureRepository(projects: [project], tasks: tasks, workspaces: workspaces)
                )
            })
        if ProcessInfo.processInfo.arguments.contains("--revocable-alpha-team") {
            revocable = repositories[AccountID(rawValue: "switch-qa-Alpha")]
            observeRevocation()
        }
        if losesLaunch {
            revocable = repositories[AccountID(rawValue: "switch-qa-Alpha")]
            observeLaunchRevocation()
        }
        if ProcessInfo.processInfo.arguments.contains("--growing-alpha-inbox") {
            growing = repositories[AccountID(rawValue: "switch-qa-Alpha")]
            observeGrowth()
        }
        if holdsSave, let alpha = repositories[AccountID(rawValue: "switch-qa-Alpha")] {
            holdFirstSave(of: alpha)
        }
        let favorites = ServerFavorites.shared
        favorites.reconcile(accounts: accounts)
        for account in accounts where account.id != emptyAccount {
            favorites.toggle(account: account, project: project, workspace: "default")
        }
        // Enrol Beta through the normal form. The first token has expired. Later sign-ins
        // confirm the same user, so the session must reuse Beta's account and repository.
        let token = TokenInfo(scope: .full, accountName: "Beta", userID: "user", encryptionEnabled: false)
        let service =
            enrolment
            ? FakeSignInService(.init(tokenValidation: [.failure(.expired), .success(token)]))
            : FakeSignInService()
        var opened = repositories
        let session = AccountSession(
            manager: manager, signInService: service, transport: PausableTransport(Offline())
        ) { account, _, _ in
            if enrolment, opened[account.id] == nil {
                opened[account.id] = FixtureRepository(projects: [], tasks: [])
            }
            guard let repository = opened[account.id] else { throw AccountStorageError.registry }
            return OpenedRepository(repository: repository)
        }
        session.combinedFixtures = repositories
        return session
    }

    /// One of the servers of ``session(of:signIn:)``. Its account ID is its name.
    public struct Server {
        let name: String
        let status: AccountStatus
        let repository: FixtureRepository

        public init(_ name: String, status: AccountStatus = .active, repository: FixtureRepository) {
            self.name = name
            self.status = status
            self.repository = repository
        }
    }

    /// A session with exactly these servers, the first one open, for the app's own tests and
    /// previews. Every sign-in confirms the user the servers already have.
    public static func session(of servers: [Server], signIn: FakeSignInService? = nil) throws -> AccountSession {
        let credentials = InMemoryCredentialStore()
        let accounts = try servers.map { server in
            let id = AccountID(rawValue: server.name)
            try credentials.setCredential(StoredCredential(value: "fixture"), .openTodoToken, for: id)
            return StoredAccount(
                id: id,
                account: SignedInAccount(
                    server: try ServerAddress(parsing: server.name.lowercased() + ".example.test"),
                    connectionMode: .tunnelOnly, accountName: server.name, userID: "user", encryptionEnabled: false),
                status: server.status, signedInAt: Date(timeIntervalSince1970: 0))
        }
        let manager = AccountManager(
            registry: InMemoryAccountRegistry(
                AccountList(accounts: accounts, currentID: accounts.first?.id, format: .multiple)),
            credentials: credentials, presenter: nil, transport: Offline(), dataDirectory: nil,
            allowsMultipleAccounts: true)
        let repositories = Dictionary(uniqueKeysWithValues: zip(accounts.map(\.id), servers.map(\.repository)))
        let token = TokenInfo(scope: .full, accountName: nil, userID: "user", encryptionEnabled: false)
        let session = AccountSession(
            manager: manager, signInService: signIn ?? FakeSignInService(.init(tokenValidation: [.success(token)])),
            transport: PausableTransport(Offline())
        ) { account, _, _ in
            guard let repository = repositories[account.id] else { throw AccountStorageError.registry }
            return OpenedRepository(repository: repository)
        }
        session.combinedFixtures = repositories
        return session
    }

    /// Never removed: the fixture lives as long as the app.
    private static func observeRevocation() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    await SwitchingFixture.revokeTeam()
                }
            },
            revokeTeamNotification as CFString, nil, .deliverImmediately)
    }

    /// Team's task goes first. Personal is then the only workspace and lists everything left.
    private static func revokeTeam() async {
        guard let repository = revocable else { return }
        await repository.simulatePurge(of: "team-inbox")
        await repository.setWorkspaces([Workspace(id: "default", name: "Personal", isDefault: true)])
    }

    /// Never removed, like ``observeRevocation()``.
    private static func observeGrowth() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    guard let repository = SwitchingFixture.growing else { return }
                    _ = try? await repository.create(TaskDraft(title: "Return book"))
                    SwitchingFixture.post(SwitchingFixture.taskAddedNotification)
                }
            },
            addTaskNotification as CFString, nil, .deliverImmediately)
    }

    /// Never removed, like ``observeRevocation()``.
    private static func observeLaunchRevocation() {
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(), nil,
            { _, _, _, _, _ in
                Task { @MainActor in
                    await SwitchingFixture.revokeLaunch()
                }
            },
            revokeLaunchNotification as CFString, nil, .deliverImmediately)
    }

    /// Launch and its task stay visible. Only the role changes.
    private static func revokeLaunch() async {
        guard let repository = revocable else { return }
        await repository.setTeam(launchTeam(role: .viewer))
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(launchRevokedNotification as CFString), nil, nil, true)
    }

    /// The observers are never removed, like ``observeRevocation()``.
    private static func holdFirstSave(of repository: FixtureRepository) {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterAddObserver(
            center, nil, { _, _, _, _, _ in SwitchingFixture.heldSave.continuation.yield(true) },
            storeHeldSaveNotification as CFString, nil, .deliverImmediately)
        CFNotificationCenterAddObserver(
            center, nil, { _, _, _, _, _ in SwitchingFixture.heldSave.continuation.yield(false) },
            failHeldSaveNotification as CFString, nil, .deliverImmediately)
        Task {
            await repository.holdNextCreate(
                until: {
                    post(saveHeldNotification)
                    var answers = heldSave.stream.makeAsyncIterator()
                    guard await answers.next() == true else { throw AppError.offline }
                },
                ended: { post(heldSaveEndedNotification) })
        }
    }

    private nonisolated static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString), nil, nil, true)
    }

    /// Alpha's user in Launch, which belongs to someone else.
    private static func launchTeam(role: ProjectRole) -> Team {
        let members = [
            ProjectMember(id: "owner", name: "Mika", role: .owner),
            ProjectMember(id: "user", name: "Alpha", role: role),
        ]
        return Team(
            me: "user",
            memberships: [ProjectMembership(projectID: "launch", role: role, ownerID: "owner", members: members)])
    }
}
#endif
