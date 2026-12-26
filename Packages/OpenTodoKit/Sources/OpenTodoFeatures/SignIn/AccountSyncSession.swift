import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// The lifetime of one open repository. The app can keep several of these alive
/// without consulting the foreground selection when a status arrives.
@MainActor
final class AccountSyncSession {
    let owner: AccountID
    let opened: OpenedRepository
    let channels: AccountSyncChannels
    private var observation: Task<Void, Never>?
    private var onStatus: (@MainActor (AccountID, AppError?) -> Void)?
    /// Counts the sign-ins, so an older one's retry leaves the newest one's alone.
    private var signIns = 0

    init(owner: AccountID, opened: OpenedRepository, channels: AccountSyncChannels) {
        self.owner = owner
        self.opened = opened
        self.channels = channels
    }

    /// Subscribe before the launch trigger. Report every status for credential
    /// recovery, but only report a new authentication error once.
    func start(onStatus: @escaping @MainActor (AccountID, AppError?) -> Void) {
        guard observation == nil else { return }
        self.onStatus = onStatus
        observe(reportsErrors: true)
        if let target = opened.sync { channels.sync.attach(target) }
        if let source = opened.live { channels.live.attach(source) }
    }

    /// Follows the status anew, from its current value.
    private func observe(reportsErrors: Bool) {
        guard let onStatus else { return }
        observation?.cancel()
        let stream = opened.repository.status()
        observation = Task { [owner] in
            var previous: AppError?
            for await status in stream {
                guard !Task.isCancelled else { return }
                let error = status.lastError
                let isNew = reportsErrors && error != previous && error?.requiresSignIn == true
                onStatus(owner, isNew ? error : nil)
                previous = error
            }
        }
    }

    /// The account works again, after a new sign-in or an accepted check: sends its failed
    /// changes again.
    ///
    /// A run from before can still end with a rejection of the credentials it used, and an
    /// error does not say which those were (issue #56). So the runs up to now end first, the
    /// retry clears what they left, and only then an authentication error counts again. The
    /// retry uses the new credentials: when they are turned down as well, its own error is the
    /// current status by then, even one equal to the old. Everything else is reported all the
    /// time.
    func retryAfterSignIn() {
        guard observation != nil else { return }
        guard let live = opened.repository as? LiveRepository else {
            Task { [repository = opened.repository] in await repository.retryFailed() }
            return
        }
        observe(reportsErrors: false)
        signIns += 1
        let signIn = signIns
        Task { [weak self] in
            await live.syncEngine.waitForCurrentRuns()
            // A newer sign-in's own retry follows. A closed account's changes still become
            // sendable, for when it is opened again.
            if let self, self.signIns != signIn { return }
            await live.retryFailed()
            guard let self, self.signIns == signIn, self.observation != nil else { return }
            self.observe(reportsErrors: true)
        }
    }

    /// The caller awaits engine cancellation before deleting the account folder.
    func stop() -> SyncTarget? {
        guard let observation else { return nil }
        observation.cancel()
        self.observation = nil
        channels.live.detach()
        return channels.sync.detach()
    }

    deinit { observation?.cancel() }
}

/// One set per account, available even before opening the database so an expired
/// credential can stop network activity before the first launch trigger.
@MainActor
final class AccountSyncChannels {
    let transport: PausableTransport
    let sync: SyncScheduler
    let live: LiveUpdates

    init(transport: PausableTransport, sync: SyncScheduler = SyncScheduler(), live: LiveUpdates? = nil) {
        self.transport = transport
        self.sync = sync
        self.live = live ?? LiveUpdates(scheduler: sync)
    }

    func pause(because error: AppError) {
        transport.pause(because: error)
        sync.setPaused(true)
        live.setPaused(true)
    }

    func resume() {
        transport.resume()
        sync.setPaused(false)
        live.setPaused(false)
    }
}
