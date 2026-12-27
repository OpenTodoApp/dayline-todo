import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry var serverAccounts: AppAccounts?
    @Entry var serverNavigation: ServerNavigation?
}

/// Keep temporary blockers distinct from a project or workspace that disappeared.
enum ServerSwitchProblem: Equatable {
    case busy, drafts, extensionSaves, signIn, unavailable

    init(_ error: ServerChangeError) {
        switch error {
        case .busy: self = .busy
        case .unsavedEdits: self = .drafts
        case .extensionSavesWaiting: self = .extensionSaves
        case .unknownServer, .unavailable, .unconfirmedIdentity, .notStored, .serverInUse:
            self = .unavailable
        }
    }

    var message: Text {
        switch self {
        case .busy:
            Text("Another account change is in progress. Try again shortly.", tableName: "Servers")
        case .drafts:
            Text("Couldn’t switch servers. Check your drafts and try again.", tableName: "Servers")
        case .extensionSaves:
            Text("Wait for widget and share sheet changes to be saved, then switch servers.", tableName: "Servers")
        case .signIn:
            Text("Sign in again on this server to open its tasks.", tableName: "Servers")
        case .unavailable:
            Text("This server is unavailable.", tableName: "Servers")
        }
    }
}

/// Only the initiating window follows a shortcut. All windows change account.
@Observable
@MainActor
final class ServerNavigation {
    struct Request: Equatable {
        enum Action: Equatable {
            case browse
            case task(TaskID)
            case capture
            /// The user chose a server without cached workspace information.
            /// Open its existing selection and show it before any entry.
            case resumeCapture
        }

        let action: Action
        let owner: RouteOwner
        let workspace: WorkspaceID?
        let project: ProjectID?
        let id = UUID()

        init(project: ProjectRef, workspace: WorkspaceID?) {
            action = .browse
            owner = project.owner
            self.workspace = workspace
            self.project = project.value
        }

        init(workspace: WorkspaceID, owner: RouteOwner) {
            action = .browse
            self.owner = owner
            self.workspace = workspace
            project = nil
        }

        init(source: WorkspaceRef, action: Action) {
            self.action = action
            owner = source.owner
            workspace = source.value
            project = nil
        }

        var destination: SidebarItem { project.map(SidebarItem.project) ?? .inbox }
    }

    /// A request that leads to a server whose sign-in stopped working. The window asks before
    /// it signs in (``acceptSignIn(_:accounts:)``), and the request goes on afterwards.
    struct SignInOffer: Identifiable {
        let request: Request
        let server: StoredAccount
        var id: UUID { request.id }
    }

    private(set) var pending: Request?
    var signInOffer: SignInOffer?
    private var opening: UUID?
    /// Finds where the list of a tapped widget is.
    @ObservationIgnored private var lookup: UUID?
    /// Also covers the interval between a menu selection and the session starting the switch.
    var isOpeningServer: Bool { opening != nil }
    /// The server that is being opened, for "Switching to …". A quick switch is over before a view
    /// has seen it.
    private(set) var openingAccount: StoredAccount.ID?
    /// Another server than the open one was chosen in this window. Stays, so that the views of the
    /// next account can still ask for it (issue #56).
    private(set) var hasChosenAnotherServer = false
    /// What to open once the open server is signed in to.
    @ObservationIgnored private var resuming: Request?
    /// Waits for that sign-in to end, one way or the other.
    @ObservationIgnored private var signIn: Task<Void, Never>?
    private(set) var failureMessage = ServerSwitchProblem.unavailable.message
    var failed = false

    /// Forgets what this window was about to open: the user chose something else.
    private func begin() {
        failed = false
        pending = nil
        lookup = nil
        signInOffer = nil
        stopOpening()
        resuming = nil
        signIn?.cancel()
        signIn = nil
    }

    private func startOpening(_ id: StoredAccount.ID, attempt: UUID, in session: AccountSession) {
        opening = attempt
        openingAccount = id
        if id != session.account?.id { hasChosenAnotherServer = true }
    }

    private func stopOpening() {
        opening = nil
        openingAccount = nil
    }

    func open(_ request: Request, accounts: AppAccounts) {
        begin()
        guard let session = accounts.session else { return reject(request, problem: .unavailable) }
        guard !session.isInTransition, !session.isChangingServer, !session.gate.isRenewingSignIn else {
            return reject(request, problem: .busy)
        }
        guard let target = session.enrolledAccounts.first(where: { RouteOwner.account($0.id) == request.owner }),
            target.account.encryptionEnabled == false
        else { return reject(request) }
        guard target.status == .active else {
            signInOffer = SignInOffer(request: request, server: target)
            return
        }
        guard target.id != session.account?.id else {
            pending = request
            return
        }
        startOpening(target.id, attempt: request.id, in: session)
        Task {
            guard opening == request.id else { return }
            do throws(ServerChangeError) {
                try await session.switchServer(to: target.id)
                await session.waitUntilOpened()
            } catch {
                if opening == request.id {
                    reject(request, problem: ServerSwitchProblem(error))
                }
                return
            }
            guard opening == request.id else { return }
            stopOpening()
            guard let current = session.account, current.id == target.id,
                current.account.server == target.account.server, current.account.userID == target.account.userID,
                current.status == .active, current.account.encryptionEnabled == false,
                session.contentExposure == .allowed, session.repository != nil
            else {
                reject(request, problem: .unavailable)
                return
            }
            pending = request
        }
    }

    /// Opens the list a tapped widget is set to (issue #128): its workspace first, when the window shows
    /// another one. A list that is gone is said to be, and nothing else opens in its place.
    /// - Parameter openInbox: shows the only Inbox of an account without workspaces to choose from.
    func open(
        widgetList place: WidgetListPlace, in lists: TaskLists, accounts: AppAccounts,
        openInbox: @escaping () -> Void
    ) {
        begin()
        let attempt = UUID()
        lookup = attempt
        Task {
            let target = await WidgetListTarget.resolve(place, in: lists.repository)
            // The user, or another request, went somewhere else meanwhile.
            guard lookup == attempt else { return }
            lookup = nil
            // `nil`: this account was closed.
            guard let target, accounts.repository as AnyObject === lists.repository as AnyObject else { return }
            switch target {
            case .inbox: openInbox()
            case let .workspace(workspace): open(Request(workspace: workspace, owner: lists.owner), accounts: accounts)
            case let .project(project, workspace):
                open(
                    Request(project: ProjectRef(project, owner: lists.owner), workspace: workspace),
                    accounts: accounts)
            case .gone:
                fail(
                    place.isInbox
                        ? Text("This server or workspace is no longer available.", tableName: "Servers")
                        : Text("This project is no longer available on that server.", tableName: "Servers"))
            }
        }
    }

    /// Opens a server itself, without a destination to check: this device knows none of its
    /// workspaces, or it needs a new sign-in, which starts as soon as it is open. This window
    /// says why it did not open.
    func switchServer(to id: StoredAccount.ID, accounts: AppAccounts) {
        begin()
        guard let session = accounts.session, let target = session.enrolledAccounts.first(where: { $0.id == id })
        else { return fail(ServerSwitchProblem.unavailable.message) }
        guard !session.needsSignIn(to: target) else { return startSignIn(to: id, then: nil, accounts: accounts) }
        guard !session.isInTransition, !session.isChangingServer, !session.gate.isRenewingSignIn else {
            return fail(ServerSwitchProblem.busy.message)
        }
        guard id != session.account?.id else { return }
        let attempt = UUID()
        startOpening(id, attempt: attempt, in: session)
        Task {
            guard opening == attempt else { return }
            do throws(ServerChangeError) {
                try await session.switchServer(to: id)
                if opening == attempt { stopOpening() }
            } catch {
                if opening == attempt { fail(ServerSwitchProblem(error).message) }
            }
        }
    }

    // MARK: Signing in on the way

    /// The user answered ``signInOffer`` with Sign In.
    func acceptSignIn(_ offer: SignInOffer, accounts: AppAccounts) {
        begin()
        startSignIn(to: offer.server.id, then: offer.request, accounts: accounts)
    }

    /// Opens the server unless it is open already, and starts its sign-in. Nobody is signed
    /// out, and `request` is followed only once that sign-in succeeded.
    private func startSignIn(to id: StoredAccount.ID, then request: Request?, accounts: AppAccounts) {
        guard let session = accounts.session, session.enrolledAccounts.contains(where: { $0.id == id }) else {
            return fail(ServerSwitchProblem.unavailable.message)
        }
        let gate = session.gate
        guard !session.isInTransition, !session.isChangingServer, !gate.isRenewingSignIn, !gate.isSigningInAgain
        else { return fail(ServerSwitchProblem.busy.message) }
        let attempt = UUID()
        startOpening(id, attempt: attempt, in: session)
        Task {
            guard opening == attempt else { return }
            do throws(ServerChangeError) {
                if session.account?.id != id { try await session.switchServer(to: id) }
                await session.waitUntilOpened()
            } catch {
                if opening == attempt { fail(ServerSwitchProblem(error).message) }
                return
            }
            guard opening == attempt else { return }
            stopOpening()
            guard session.account?.id == id else { return fail(ServerSwitchProblem.unavailable.message) }
            // Another window can have signed in by now, or the server accepted the token again.
            guard gate.signInAgainReason != nil else {
                pending = request
                return
            }
            resuming = request
            // Returns once the token's form is open, or the Cloudflare login has ended.
            await gate.signInAgain()
            if let request, resuming == request { resume(request, afterSigningInTo: id, session: session) }
        }
    }

    /// Where the sign-in of the open server stands.
    enum SignInProgress: Equatable {
        /// The form or the Cloudflare login is open, or a login failed and can be repeated
        /// where the lists say so.
        case waiting
        case signedIn
        /// The user closed it, or another account is open.
        case ended

        @MainActor
        init(of id: StoredAccount.ID, in session: AccountSession) {
            let gate = session.gate
            if session.account?.id != id || gate.account == nil {
                self = .ended
            } else if gate.signInAgainReason == nil {
                self = session.account?.status == .active ? .signedIn : .waiting
            } else if gate.isRenewingSignIn || gate.isSigningInAgain || gate.signInAgainError != nil {
                self = .waiting
            } else {
                self = .ended
            }
        }
    }

    /// Follows `request` once the open server is signed in to. Drops it when the user closes
    /// the sign-in: going there much later, after a sign-in for another reason, would surprise.
    private func resume(_ request: Request, afterSigningInTo id: StoredAccount.ID, session: AccountSession) {
        let states = Observations { @MainActor [weak session] in
            session.map { SignInProgress(of: id, in: $0) } ?? .ended
        }
        signIn = Task { [weak self] in
            for await state in states {
                guard !Task.isCancelled, let self else { return }
                if state == .waiting { continue }
                if state == .signedIn { pending = request }
                resuming = nil
                signIn = nil
                return
            }
        }
    }

    private func fail(_ message: Text) {
        stopOpening()
        pending = nil
        failureMessage = message
        failed = true
    }

    private func reject(_ request: Request, problem: ServerSwitchProblem? = nil) {
        if let problem {
            fail(problem.message)
        } else if case .task = request.action {
            fail(Text("Task no longer available", tableName: "Servers"))
        } else if request.project == nil {
            fail(Text("This server or workspace is no longer available.", tableName: "Servers"))
        } else {
            fail(Text("This project is no longer available on that server.", tableName: "Servers"))
        }
    }

    /// Check the full directory, including inherited workspaces, even if the
    /// requested workspace was the only one last time this account was open.
    static func canOpen(_ request: Request, owner: RouteOwner, scope: WorkspaceScope) -> Bool {
        guard request.owner == owner, case .account = owner else { return false }
        if let project = request.project {
            return ServerFavorites.canOpen(project, in: request.workspace, scope: scope)
        }
        if request.action == .resumeCapture { return request.workspace == nil }
        guard let id = request.workspace else { return request.action != .browse && scope.workspaces.isEmpty }
        guard id.isWellFormed else { return false }
        let matches = scope.workspaces.filter { $0.id == id }
        return matches.count == 1 && !EncryptedValue.isEncrypted(matches[0].name)
    }

    /// An inactive server's row may be stale. Resolve the current task and any
    /// inherited destination strictly, even when only one workspace remains.
    static func canOpenTask(
        _ request: Request, owner: RouteOwner, scope: WorkspaceScope, tasks: [TaskID: TaskItem]
    ) -> Bool {
        guard case let .task(id) = request.action, canOpen(request, owner: owner, scope: scope) else { return false }
        var next = id
        var visited = Set<TaskID>()
        while visited.insert(next).inserted, let task = tasks[next], task.id == next,
            !task.isDeleted, !task.isTitleEncrypted, !task.areNotesEncrypted
        {
            if let project = task.projectID {
                return ServerFavorites.canOpen(project, in: request.workspace, scope: scope)
            }
            guard let parent = task.parentID else {
                if let workspace = task.workspaceID { return workspace == request.workspace }
                if scope.workspaces.isEmpty { return request.workspace == nil }
                let defaults = scope.workspaces.filter(\.isDefault)
                return defaults.count == 1 && defaults.first?.id == request.workspace
            }
            next = parent
        }
        return false
    }

    private func validateTask(_ request: Request, repository: WorkspaceScopedRepository) async -> Bool {
        guard case let .task(id) = request.action else { return true }
        var tasks: [TaskID: TaskItem] = [:]
        var next: TaskID? = id
        while let key = next, tasks[key] == nil, !Task.isCancelled,
            let task = try? await repository.currentTask(key)
        {
            tasks[key] = task
            next = task.projectID == nil ? task.parentID : nil
        }
        guard let scope = try? await repository.currentScope(),
            !scope.isPartitioned || scope.current == request.workspace
        else { return false }
        return Self.canOpenTask(request, owner: request.owner, scope: scope, tasks: tasks)
    }

    func follow(_ lists: TaskLists, accounts: AppAccounts, open: (Request) -> Void) async {
        guard let request = pending, request.owner == lists.owner,
            let repository = lists.repository as? WorkspaceScopedRepository
        else { return }
        for await scope in repository.scopes() {
            guard !Task.isCancelled, pending == request else { return }
            guard accounts.repository as AnyObject === repository,
                let session = accounts.session, let current = session.account,
                request.owner == .account(current.id), current.status == .active, session.contentExposure == .allowed,
                current.account.encryptionEnabled == false, Self.canOpen(request, owner: lists.owner, scope: scope)
            else {
                reject(request)
                return
            }
            if let workspace = request.workspace, scope.isPartitioned, scope.current != workspace {
                repository.selection.choose(workspace)
                continue
            }
            let valid = await validateTask(request, repository: repository)
            guard !Task.isCancelled, pending == request else { return }
            guard valid, accounts.repository as AnyObject === repository, session.account == current,
                session.contentExposure == .allowed, !session.isChangingServer, !session.isInTransition
            else {
                reject(request)
                return
            }
            pending = nil
            open(request)
            return
        }
    }
}

extension View {
    /// Asks before a favorite or another choice on a server whose sign-in stopped working leads
    /// to that sign-in, at the root of the window that asked.
    func offersServerSignIn(_ navigation: ServerNavigation, accounts: AppAccounts) -> some View {
        alert(
            ServerText.signInQuestion(
                navigation.signInOffer.map { ServerFavorites.shared.displayName(for: $0.server) } ?? ""),
            isPresented: Binding(
                get: { navigation.signInOffer != nil }, set: { if !$0 { navigation.signInOffer = nil } }),
            presenting: navigation.signInOffer
        ) { offer in
            Button {
                navigation.acceptSignIn(offer, accounts: accounts)
            } label: {
                Text("Sign In…", tableName: "Servers")
            }
            .keyboardShortcut(.defaultAction)
            Button(role: .cancel) {
            } label: {
                Text("Cancel", tableName: "Servers")
            }
        } message: { _ in
            ServerText.signInReason
        }
    }

    func followsServerNavigation(_ lists: TaskLists, open: @escaping (ServerNavigation.Request) -> Void) -> some View {
        modifier(FollowServerNavigation(lists: lists, open: open))
    }
}

private struct FollowServerNavigation: ViewModifier {
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.serverAccounts) private var accounts
    let lists: TaskLists
    let open: (ServerNavigation.Request) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: lists.workspaces.pickerSnapshot, initial: true) { _, snapshot in
                if let snapshot { accounts?.remember(snapshot, from: lists) }
            }
            .task(id: navigation?.pending?.id) {
                if let accounts { await navigation?.follow(lists, accounts: accounts, open: open) }
            }
    }
}
