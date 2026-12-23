import Foundation
import Observation
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// The tasks of an encrypted account for SwiftUI (issue #81): a ``ProtectedWatchStore``, which
/// holds them in memory for a moment, and the link it asks the iPhone through. ``WatchTodayModel``
/// owns it and takes Today and the lists from here while such an account is open on the iPhone.
///
/// Nothing here is saved, logged or handed to the complications. With the wrist down the views
/// get no tasks (``isConcealed``): watchOS draws the app in Always On then, and takes the picture
/// it shows in the app switcher, which it keeps.
@Observable
@MainActor
final class WatchProtectedModel {
    /// A change of a task that was not made, for the alert over Today.
    enum Failure: Hashable {
        /// The iPhone did not confirm it.
        case notSent
        /// The iPhone does not make it for a Watch.
        case refused
    }

    /// Goes up with every change of the store, so views read it again.
    private var revision = 0
    /// Whether the views get no tasks: the app is not in front, or did not say yet.
    private(set) var isConcealed = true
    /// Shown until dismissed.
    var failure: Failure?

    @ObservationIgnored private let store: ProtectedWatchStore
    /// Has the changes that waited on the Watch since before the account was encrypted
    /// (``WatchTodayStore/protectedBacklog``).
    @ObservationIgnored private let stored: WatchTodayStore
    @ObservationIgnored private let link: any WatchPhoneLink
    /// One of those changes left ``stored``.
    @ObservationIgnored var didSettle: (@MainActor () -> Void)?
    /// The iPhone did not take the last one: the others wait for the next answer with tasks.
    @ObservationIgnored private var isBacklogPaused = false
    /// The last question without a change, until it is answered.
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    init(store: ProtectedWatchStore, stored: WatchTodayStore, link: any WatchPhoneLink) {
        self.store = store
        self.stored = stored
        self.link = link
        link.noticeHandler = { [weak self] notice in
            guard let self else { return }
            self.store.receive(notice)
            refresh()
        }
    }

    // MARK: Reading

    /// Whether the iPhone has an encrypted account open that the Watch may ask about.
    var isActive: Bool {
        _ = revision
        return store.isActive
    }

    var state: ProtectedWatchStore.State {
        _ = revision
        return store.state
    }

    /// Whether the account's tasks are not to be seen now, whatever a screen was opened for.
    var hidesTasks: Bool { isActive && (isConcealed || state != .open) }

    /// Whether a new task has a chance to reach the iPhone.
    var acceptsCapture: Bool { state == .open || state == .asking }

    /// ``acceptsCapture`` for the New Task complication and control, which can start the app: the
    /// Watch may not know yet that the iPhone is in reach.
    var acceptsQuickCapture: Bool { acceptsCapture || state == .unavailable(.phoneNotReachable) }

    var dayStartMinutes: Int? {
        _ = revision
        return store.dayStartMinutes
    }

    var day: CalendarDay? {
        _ = revision
        return store.day
    }

    /// ``ProtectedWatchStore/content(over:)``, without the tasks while they are concealed.
    func content(over stored: WatchTodayContent) -> WatchTodayContent {
        _ = revision
        guard isConcealed else { return store.content(over: stored) }
        var content = stored
        content.addedToInbox = []
        return content
    }

    var lists: WatchListsContent? { isConcealed ? nil : openLists }

    /// ``lists``, also while concealed: only to tell which screens stay open meanwhile.
    var openLists: WatchListsContent? {
        _ = revision
        return store.lists()
    }

    func dictation(_ text: String) -> WatchDictation { store.dictation(text) }

    // MARK: Events

    /// The latest snapshot from the iPhone.
    func follow(_ snapshot: TodaySnapshot) {
        let before = store.accountKey
        store.follow(snapshot)
        guard store.accountKey != before else { return }
        isBacklogPaused = false
        failure = nil
        refresh()
    }

    func sceneChanged(to phase: ScenePhase) {
        switch phase {
        case .active:
            store.setInFront(true)
            isConcealed = false
        case .background:
            store.leaveScreen()
            isConcealed = true
        case .inactive:
            store.setInFront(false)
            isConcealed = true
        @unknown default:
            store.setInFront(false)
            isConcealed = true
        }
        if store.isActive { refresh() }
    }

    /// The user asks again.
    func retry() {
        store.askNow()
        refresh()
    }

    /// Asks the iPhone if something is due, drops what is too old, and sends a change that
    /// waited. Call it when the iPhone's reachability changed; otherwise the model wakes itself.
    func refresh() {
        if let request = store.takeRequest(isPhoneReachable: link.isPhoneReachable) {
            send(request)
        } else {
            sendBacklog()
        }
        changed()
    }

    private func changed() {
        revision += 1
        timer?.cancel()
        timer = nil
        guard let wait = store.nextWake() else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: wait) } catch { return }
            self?.refresh()
        }
    }

    private func send(_ request: ProtectedWatchRequest) {
        asking = Task {
            await ask(request)
            if store.state == .open { isBacklogPaused = false }
            sendBacklog()
            changed()
        }
    }

    @discardableResult
    private func ask(_ request: ProtectedWatchRequest) async -> ProtectedWatchReply.Outcome? {
        let reply = await link.ask(request)
        return store.receive(reply, to: request)
    }

    /// One at a time, oldest first, while the account's tasks are here.
    private func sendBacklog() {
        guard !isBacklogPaused, !store.isChanging, let command = stored.protectedBacklog,
            let request = store.takeRequest(
                for: command, isPhoneReachable: link.isPhoneReachable, isShown: false)
        else { return }
        Task {
            let outcome = await ask(request) ?? .notStored
            stored.settleProtected(command.id, outcome)
            isBacklogPaused = outcome == .notStored
            didSettle?()
            sendBacklog()
            changed()
        }
    }

    // MARK: Changes

    /// Makes a change on the iPhone, and returns once it answered. Its row shows it meanwhile.
    func perform(_ command: WatchCommand) async -> ProtectedWatchReply.Outcome {
        let request = store.takeRequest(for: command, isPhoneReachable: link.isPhoneReachable)
        changed()
        guard let request else { return .notStored }
        let outcome = await ask(request) ?? .notStored
        changed()
        return outcome
    }

    /// Adds a reviewed dictation to the Inbox of the account open when the capture began. `nil`
    /// only once the iPhone stored it. The Watch keeps no copy: refused, the words are on the
    /// review page and nowhere else.
    func add(_ dictation: WatchDictation, startedFor account: WatchPhoneAccount) async -> WatchCaptureRefusal? {
        let command: WatchCommand
        switch store.capture(dictation, startedFor: account) {
        case let .send(new): command = new
        case let .refused(refusal): return refusal
        }
        var outcome = await sendNew(command)
        // The iPhone app was started again since the Watch last asked: what it knew of the Watch
        // is gone, not the account. The same task, so nothing is added twice.
        if outcome == .notStored, store.state == .asking { outcome = await sendNew(command) }
        switch outcome {
        case .stored:
            store.endCapture()
            return nil
        case .refused: return .refused
        case .notStored: return .notSent
        }
    }

    /// Asks for the tasks first when they are not here: a change needs the session they name.
    private func sendNew(_ command: WatchCommand) async -> ProtectedWatchReply.Outcome {
        // Back from the text input, the app has just asked by itself.
        if store.state != .open { await asking?.value }
        if store.state != .open {
            store.askNow()
            if let request = store.takeRequest(isPhoneReachable: link.isPhoneReachable) { await ask(request) }
            changed()
        }
        return await perform(command)
    }

    func endCapture() {
        store.endCapture()
    }
}
