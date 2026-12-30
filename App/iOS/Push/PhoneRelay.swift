#if os(iOS)
import Observation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoRepository
import Synchronization
import UIKit
import UserNotifications

/// One iPhone and one explicitly chosen account. No credentials in SwiftUI state or defaults.
/// Enrollment serializes writes to the server. The generation also invalidates callbacks
/// already on the way back from the system or an old account.
@MainActor @Observable
final class PhoneRelay {
    static let shared = PhoneRelay()
    nonisolated static let showsAlert = Mutex(false)

    enum State: Equatable {
        case off, connecting, active, revoking, pending, unavailable, failed, permission, wrongAccount, signIn
    }

    private(set) var state = State.off
    private(set) var context: RelayContext?
    private(set) var hasRegistration = false
    private var enabled: Bool { activeOwner != nil }

    @ObservationIgnored private weak var session: AccountSession?
    @ObservationIgnored private var coordinator: ReminderCoordinator?
    @ObservationIgnored private let enrollment = RelayEnrollment()
    @ObservationIgnored private var token: Data?
    @ObservationIgnored private var setup: Task<Void, Never>?
    @ObservationIgnored private var observation: Task<Void, Never>?
    @ObservationIgnored private var schedule: RelaySchedule?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var activeOwner: RelayOwner?
    @ObservationIgnored private var waitingForToken: ((Data?) -> Void)?

    private init() {}

    private var current: RelayContext? {
        guard let session, let account = session.account,
            session.notificationPrivacy.access(for: account.id) >= .contentFree
        else { return nil }
        return identity
    }

    private var identity: RelayContext? {
        guard let account = session?.account else { return nil }
        return RelayContext(
            account: account, relay: Bundle.main.object(forInfoDictionaryKey: "DaylinePushRelayURL") as? String,
            environment: Bundle.main.object(forInfoDictionaryKey: "DaylinePushEnvironment") as? String)
    }

    func follow(_ session: AccountSession, reminders: ReminderCoordinator) {
        guard UIDevice.current.userInterfaceIdiom == .phone,
            Bundle.main.object(forInfoDictionaryKey: "DaylinePushRelayURL") as? String == RelayContext.trustedRelay
        else { return }
        self.session = session
        self.coordinator = reminders
        reconcile()
    }

    func reconcile() {
        guard let session, let coordinator, !session.isAccountDataPending else { return }
        if let identity, let saved = try? enrollment.restore(),
            identity.waitsForUnlock(session.notificationPrivacy.access(for: session.account?.id), saved: saved),
            coordinator.settings.preferences.isEnabled, coordinator.settings.authorization != .denied,
            state != .connecting, state != .revoking
        {
            if enabled {
                generation += 1
                stopReporting()
            }
            hasRegistration = true
            context = identity
            return
        }
        let current = self.current
        if context != current {
            context = current
            if hasRegistration || state == .connecting {
                disable()
                return
            }
        }
        guard state != .revoking, state != .connecting else { return }
        do {
            let saved = try enrollment.restore()
            hasRegistration = saved != nil
            if enrollment.pendingRevocation {
                disable()
                return
            }
            guard let saved else { return }
            guard let current, current.owner(deviceID: saved.deviceID) == saved,
                coordinator.settings.preferences.isEnabled, coordinator.settings.authorization != .denied
            else {
                disable()
                return
            }
            if enabled, activeOwner == saved {
                Self.showsAlert.withLock { $0 = true }
                return
            }
            guard session.repository is LiveRepository else { return }
            connect(current, saved: saved, cookie: nil)
        } catch {
            state = .failed
        }
    }

    func enable(_ requested: RelayContext, cookie: String) {
        guard requested == context, requested == current, !hasRegistration,
            state != .revoking, state != .pending, state != .connecting,
            coordinator?.settings.preferences.isEnabled == true
        else {
            requested.endSession(cookie)
            return
        }
        connect(requested, saved: nil, cookie: cookie)
    }

    private func connect(_ requested: RelayContext, saved: RelayOwner?, cookie: String?) {
        guard let live = session?.repository as? LiveRepository else {
            if let cookie { requested.endSession(cookie) }
            return
        }
        state = .connecting
        generation += 1
        let attempt = generation
        setup = Task { [self] in
            var adopted = false
            defer {
                if let cookie, !adopted { requested.endSession(cookie) }
                if attempt == generation { setup = nil }
            }
            do {
                let owner = requested.owner(deviceID: try await live.syncEngine.deviceID())
                guard attempt == generation else { return }
                guard requested == current, saved == nil || owner == saved else { return disable() }
                let permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                guard attempt == generation else { return }
                guard [.authorized, .provisional, .ephemeral].contains(permission) else {
                    if saved != nil { disable() } else { state = .permission }
                    return
                }
                guard let deviceToken = await requestToken() else {
                    if attempt == generation { state = .failed }
                    return
                }
                guard attempt == generation else { return }
                guard requested == current, coordinator?.settings.preferences.isEnabled == true,
                    live === session?.repository as? LiveRepository
                else { return disable() }
                if let cookie {
                    try await enrollment.enable(owner: owner, sessionCookie: cookie, token: deviceToken)
                } else {
                    try await enrollment.refresh(token: deviceToken)
                }
                guard attempt == generation else { return }
                guard requested == current else { return disable() }
                adopted = true
                activeOwner = owner
                Self.showsAlert.withLock { $0 = true }
                observation = Task { [weak self] in
                    for await activity in live.syncEngine.activity() where !activity.isSyncing {
                        guard let self, self.generation == attempt, !Task.isCancelled else { return }
                        self.coordinator?.reschedule()
                    }
                }
                hasRegistration = true
                schedule = RelaySchedule(
                    send: { [weak self] report in
                        try await self?.send(report, generation: attempt)
                    },
                    failed: { [weak self] error in
                        if self?.generation == attempt { self?.failed(error) }
                    })
                state = .active
                coordinator?.reportCoverage(of: [AccountID(rawValue: owner.accountID)]) { [weak self] value in
                    self?.receive(value, generation: attempt)
                }
                if let token, token != deviceToken {
                    stopReporting()
                    connect(requested, saved: owner, cookie: nil)
                }
            } catch {
                if attempt == generation { failed(error) }
            }
        }
    }

    /// The APNs callback is for the installation, never a particular account. A late
    /// callback cannot opt anyone in. A new token while active replaces the old token.
    func registered(_ value: Data?) {
        if let waitingForToken {
            self.waitingForToken = nil
            token = value
            waitingForToken(value)
        } else if state == .connecting, let value {
            token = value
        } else if enabled, let value, token != value, let owner = activeOwner, let context {
            token = value
            stopReporting()
            connect(context, saved: owner, cookie: nil)
        }
    }

    func becameActive() {
        reconcile()
        if enabled, current == context {
            schedule?.retry()
            coordinator?.reschedule()
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    /// The envelope is only a hint to run an ordinary automatic sync. It cannot
    /// override a pause, select a server, or supply an operation.
    func refresh() async -> UIBackgroundFetchResult {
        await RelayRefresh.run {
            await QuickAddIntentBridge.shared.waitForAccount?()
            guard let session = self.session, let current = self.current, current == self.context,
                self.state != .revoking, self.state != .pending,
                self.coordinator?.settings.preferences.isEnabled == true,
                let saved = try? self.enrollment.restore(), saved == current.owner(deviceID: saved.deviceID),
                session.sync.isAttached, !session.sync.isPaused, !Task.isCancelled,
                let live = session.repository as? LiveRepository
            else { return .noData }
            let attempt = self.generation
            guard let deviceID = try? await live.syncEngine.deviceID(), deviceID == saved.deviceID,
                self.current == current, self.generation == attempt, !Task.isCancelled
            else { return .noData }
            let result = await live.syncEngine.sync(manual: false)
            guard self.current == current, self.generation == attempt, !Task.isCancelled else { return .noData }
            switch result.outcome {
            case .completed, .yielded:
                await self.coordinator?.rescheduleNow()
                guard self.current == current, self.generation == attempt, !Task.isCancelled else { return .noData }
                if result.opsPulled > 0 { await AppBackgroundSync.publish() }
                return result.opsPulled > 0 ? .newData : .noData
            case .skipped: return .noData
            default: return .failed
            }
        }
    }

    private func requestToken() async -> Data? {
        if let token { return token }
        let expiry = Task {
            try await Task.sleep(for: .seconds(20))
            registered(nil)
        }
        defer { expiry.cancel() }
        return await withCheckedContinuation { continuation in
            waitingForToken = { continuation.resume(returning: $0) }
            UIApplication.shared.registerForRemoteNotifications()
        }
    }

    private func stopReporting() {
        Self.showsAlert.withLock { $0 = false }
        observation?.cancel()
        observation = nil
        activeOwner = nil
        coordinator?.reportCoverage(of: [], to: nil)
        schedule?.stop()
        schedule = nil
    }

    func disable() {
        guard session != nil, state != .revoking else { return }
        generation += 1
        setup?.cancel()
        setup = nil
        registered(nil)
        token = nil
        stopReporting()
        hasRegistration = false
        state = .revoking
        UIApplication.shared.unregisterForRemoteNotifications()
        Task {
            do {
                try await enrollment.disable()
                state = .off
            } catch {
                state = .pending
            }
        }
    }

    private func failed(_ error: Error) {
        let saved = try? enrollment.restore()
        hasRegistration = saved != nil
        if saved == nil {
            stopReporting()
            UIApplication.shared.unregisterForRemoteNotifications()
            token = nil
        }
        if enrollment.pendingRevocation {
            state = .pending
            return
        }
        switch error as? RelayClientError {
        case .wrongAccount: state = .wrongAccount
        case .wrongRelay, .relayDisabled, .relayUnsupported: state = .unavailable
        case .sessionRequired: state = .signIn
        default: state = .failed
        }
    }

    private func receive(_ value: ReminderCoverage, generation attempt: Int) {
        guard attempt == generation, enabled, value.account.rawValue == activeOwner?.accountID else { return }
        guard value.state != .remindersOff, value.state != .notPermitted else { return disable() }
        guard current == context else { return reconcile() }
        schedule?.submit(value)
    }

    private func send(_ report: ReminderCoverage, generation attempt: Int) async throws {
        guard generation == attempt, enabled, current == context else { throw CancellationError() }
        let renew = try await enrollment.report(cursor: report.cursor, untilMilliseconds: report.untilMilliseconds)
        guard generation == attempt else { return }
        if renew, let token {
            try await enrollment.refresh(token: token)
            guard generation == attempt else { return }
            // A 404 renewal recreated the registration with an empty schedule.
            _ = try await enrollment.report(cursor: report.cursor, untilMilliseconds: report.untilMilliseconds)
        }
        if generation == attempt { state = .active }
    }
}
#endif
