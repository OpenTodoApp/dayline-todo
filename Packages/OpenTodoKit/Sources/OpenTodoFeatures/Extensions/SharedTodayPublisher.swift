import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge

/// Keeps the widgets' Today state (``SharedTodayState`` in the App Group folder) in step
/// with the open account's Today list and that of the next days (WP-51; a week at a
/// time, so the widgets stay right while the app does not run). Written only for a signed-in live account:
/// the app never starts one on fixture data (``AppLaunchMode/sharesDataWithExtensions``),
/// so demo tasks never reach the widgets of a device with a live account.
///
/// Each new Today list is written at most once per ``Timing/interval`` (the latest wins),
/// and only when what the widget shows changed; then `onChange` asks WidgetKit to reload.
///
/// A write that fails (the folder's lock or file cannot be written, audit 6) is not taken
/// for "unchanged": the latest list stays to be written, by the next list or by
/// ``retryPending()``, which the app calls when it becomes active. Once it is in place, the
/// widgets reload, also when the file turns out to hold it already.
///
/// An encrypted account's list never reaches the folder (issue #81): with
/// ``Disclosure/count`` the list stays in this process and only its number is written, for the
/// day it is of (``countOnly(of:now:calendar:)``).
public actor SharedTodayPublisher {
    /// How much of the account's Today list the folder gets.
    public enum Disclosure: Hashable, Sendable {
        /// The list, with its titles.
        case list
        /// How many open tasks Today holds, and nothing else (``SharedTodayState/withholding(_:)``).
        case count
    }

    public struct Timing: Sendable {
        /// The shortest time between two writes.
        public var interval: TimeInterval
        /// Waiting; throws when cancelled.
        public var sleep: @Sendable (TimeInterval) async throws -> Void

        public init(
            interval: TimeInterval = 1,
            sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            }
        ) {
            self.interval = interval
            self.sleep = sleep
        }

        /// Writes at once (tests).
        public static let immediate = Timing(interval: 0, sleep: { _ in })
    }

    private let container: SharedContainer
    private let account: SharedAccount
    private let disclosure: Disclosure
    private let dayStartMinutes: @Sendable () -> Int?
    private let calendar: Calendar
    private let onChange: @Sendable () -> Void
    private let timing: Timing
    private let now: @Sendable () -> Date

    private var latest: TodayAhead?
    private var pending: Task<Void, Never>?
    private var isStopped = false
    /// The last write of ``latest`` failed: it is still to be written.
    public private(set) var hasFailedWrite = false

    /// - Parameters:
    ///   - disclosure: ``Disclosure/count`` for an account whose lists stay in the app.
    ///   - dayStartMinutes: the account's day start as the repository applies it
    ///     (`LiveRepository.dayStartMinutes`), read for every write.
    ///   - onChange: called after the file changed (reload the widgets).
    public init(
        container: SharedContainer, account: SharedAccount, disclosure: Disclosure = .list,
        dayStartMinutes: @escaping @Sendable () -> Int? = { nil },
        calendar: Calendar = .autoupdatingCurrent, timing: Timing = Timing(),
        now: @escaping @Sendable () -> Date = { Date() },
        onChange: @escaping @Sendable () -> Void
    ) {
        self.container = container
        self.account = account
        self.disclosure = disclosure
        self.dayStartMinutes = dayStartMinutes
        self.calendar = calendar
        self.timing = timing
        self.now = now
        self.onChange = onChange
    }

    /// Publishes every Today list of `today` until cancelled.
    public func run(today: AsyncStream<TodayAhead>) async {
        for await ahead in today {
            todayChanged(ahead)
        }
        pending?.cancel()
        pending = nil
    }

    /// Writes nothing more, not even a list that is waiting for its turn. The app stops the
    /// publisher of an account before it writes the next state (sign-out, account switch).
    public func stop() {
        isStopped = true
        pending?.cancel()
        pending = nil
        latest = nil
        hasFailedWrite = false
    }

    /// A new Today list.
    public func todayChanged(_ ahead: TodayAhead) {
        guard !isStopped else { return }
        latest = ahead
        guard timing.interval > 0 else {
            publish()
            return
        }
        guard pending == nil else { return }
        let (sleep, interval) = (timing.sleep, timing.interval)
        pending = Task {
            do {
                try await sleep(interval)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.pending = nil
            self.publish()
        }
    }

    /// Writes `ahead` now, without waiting for the interval (after a background sync,
    /// issue #377: the app may be suspended before a waiting list has its turn). `true`
    /// when what the widgets show differs from the stored state: only then is the file
    /// written and `onChange` called (reload the widgets); an unchanged list reloads
    /// nothing, which saves WidgetKit's reload budget. `false` also when the write failed:
    /// then it stays to be written (``hasFailedWrite``).
    @discardableResult
    public func publishNow(_ ahead: TodayAhead) -> Bool {
        guard !isStopped else { return false }
        latest = ahead
        pending?.cancel()
        pending = nil
        return publish() == .written
    }

    /// Writes the latest list again when its last write failed (audit 6): when the app
    /// becomes active, the folder may take it again. `nil`, and no work, when nothing failed
    /// or the publisher stopped; a write that fails again reloads nothing.
    @discardableResult
    public func retryPending() -> SharedTodayWrite? {
        guard !isStopped, hasFailedWrite else { return nil }
        pending?.cancel()
        pending = nil
        return publish()
    }

    /// Flushes a waiting change before the app can be suspended. A second scene transition
    /// with nothing new to write costs no folder read.
    public func publishPending() {
        guard pending != nil, let latest else { return }
        publishNow(latest)
    }

    @discardableResult
    private func publish() -> SharedTodayWrite? {
        guard !isStopped, let latest else { return nil }
        let moment = now()
        let list = Self.state(
            account: account, ahead: latest, now: moment, calendar: calendar, dayStartMinutes: dayStartMinutes())
        let state =
            switch disclosure {
            case .list: list
            case .count: Self.countOnly(of: list, now: moment, calendar: calendar)
            }
        let outcome: SharedTodayWrite
        do {
            outcome = try container.writeState(state, calendar: calendar) ? .written : .unchanged
        } catch {
            // Also refused for an account that signed out: its publisher is stopped by then.
            hasFailedWrite = true
            return .failed
        }
        let settled = hasFailedWrite
        hasFailedWrite = false
        // After a failure the widgets may still show what they read before it: they read the
        // file again once it is settled, also when this write found the list in place.
        if outcome == .written || settled { onChange() }
        return outcome
    }

    /// The state the widgets get for `ahead`: the open Overdue, Today and This Evening
    /// tasks at `now` and those joining on the next days (the Watch's snapshot rules and
    /// caps), and which of them cannot be completed there (a repeating series).
    public static func state(
        account: SharedAccount, ahead: TodayAhead, now: Date, calendar: Calendar, dayStartMinutes: Int?
    ) -> SharedTodayState {
        var snapshot = TodaySnapshot(at: now, ahead: ahead, calendar: calendar, dayStartMinutes: dayStartMinutes)
        snapshot.setNamesakes(ahead.namesakes)
        let listed = Set((snapshot.items + (snapshot.ahead ?? []).flatMap(\.items)).map(\.id))
        let blocked = ahead.tasks.filter {
            listed.contains($0.id) && ($0.isRecurring || !$0.canChangeCompletion)
        }.map(\.id)
        return SharedTodayState(account: account, today: snapshot, notCompletableTaskIDs: blocked)
    }

    /// `list` as the folder gets it for an account whose lists stay in the app (issue #81): the
    /// number the widget would show above the list, until the account's next day starts. The
    /// following days' tasks are not counted ahead, as that would say how many are due when.
    static func countOnly(of list: SharedTodayState, now: Date, calendar: Calendar) -> SharedTodayState {
        guard let account = list.account else { return .withheld }
        let content = WidgetTodayContent.make(state: list, queued: [], now: now, calendar: calendar)
        let count = WidgetTodayContent.nextDayStart(state: list, now: now, calendar: calendar).map {
            SharedWithheldAccount.TodayCount(openCount: content.openCount, validUntil: $0)
        }
        return .withholding(SharedWithheldAccount(id: account.id, today: count))
    }
}

/// What became of a write of the widgets' Today state (audit 6). Three answers, so a failure
/// is never taken for "nothing to do".
public enum SharedTodayWrite: Hashable, Sendable {
    /// The file already shows it: nothing was written.
    case unchanged
    /// Written: the widgets are to read the file again.
    case written
    /// Not written: the folder's lock or the file could not be written. The file still holds
    /// what it held, so it is tried again.
    case failed
}

/// The widgets' Today state while no account's list is published (audit 6): after a sign-out,
/// and while the signed-in account has no open repository. `AppExtensionLink` runs one
/// ``Step`` per change of account, once the previous account's publisher stopped.
///
/// - **Done once on disk.** Both the signed-out state and any retirement must persist. A step that
///   failed stays open (``pending``) and is tried again by ``retryPending()``, which the app
///   calls when it becomes active and after a background run. Meanwhile the widgets show
///   nothing of an account that signed out (``SharedContainer/readState()``).
/// - **Preserve queued saves on retry.** Only the first reset removes commands. A retry
///   verifies retirement and writes the signed-out state without changing the queue.
/// - **Never over the next account.** Once the next account's publisher takes over
///   (``handOver()``), nothing open is tried again: its own list replaces the old state.
/// - **Reloads.** The widgets reload after each step, so they read the folder again also when
///   the write failed, and after a try again that settled the open step. A try again that
///   fails again, or finds nothing open, reloads nothing. Neither does ``Step/wait(account:)``
///   when it kept what is there: every start in the background would otherwise cost a reload.
@MainActor
public final class SharedTodayCleanup {
    public enum Step: Hashable, Sendable {
        /// The account signed out (``SharedContainer/reset(retiring:)``); `nil`: no account was
        /// open (a launch while signed out).
        case signOut(retiring: String?)
        /// The signed-in account has no open repository: the widgets show the signed-out
        /// state, and what it queued stays.
        case hide
        /// The signed-in account's content may not leave the app (issue #81,
        /// ``IntegrationPrivacy``): the widgets show ``SharedTodayState/withheld``, which
        /// replaces the account's list and names no account, and what it queued stays.
        case withhold
        /// As ``withhold``, but a number that is already there for `account` stays
        /// (``SharedContainer/withholdKeepingCount(of:)``): whether it may be shown is not known
        /// yet, or its publisher (``SharedTodayPublisher/Disclosure/count``) starts now. The
        /// account's list, with its titles, goes either way.
        case wait(account: String)
    }

    private let container: SharedContainer
    private let reload: @MainActor () -> Void
    /// The step whose signed-out state is not on disk yet; `nil` when nothing is open.
    public private(set) var pending: Step?

    /// - Parameter reload: asks the widgets to read the folder again.
    public init(container: SharedContainer, reload: @escaping @MainActor () -> Void) {
        self.container = container
        self.reload = reload
    }

    /// Runs `step`; it stays open when it failed. Reloads the widgets either way.
    @discardableResult
    public func run(_ step: Step) -> SharedTodayWrite {
        apply(step, retrying: false)
    }

    /// Retry the pending step without clearing any newly queued commands.
    @discardableResult
    public func retryPending() -> SharedTodayWrite? {
        guard let pending else { return nil }
        return apply(pending, retrying: true)
    }

    private func apply(_ step: Step, retrying: Bool) -> SharedTodayWrite {
        do {
            let changed: Bool
            switch step {
            case let .signOut(retiring): changed = try container.reset(retiring: retiring, preservingQueue: retrying)
            case .hide: changed = try container.writeState(.signedOut)
            case .withhold: changed = try container.writeState(.withheld)
            case let .wait(account): changed = try container.withholdKeepingCount(of: account)
            }
            pending = nil
            if case .wait = step, !changed, !retrying { return .unchanged }
            reload()
            return changed ? .written : .unchanged
        } catch {
            pending = step
            if !retrying { reload() }
            return .failed
        }
    }

    /// The next account's publisher takes the folder over: what is open is dropped, never
    /// written over its list.
    public func handOver() {
        pending = nil
    }
}

extension AppLaunchMode {
    /// Whether the app may read or write the App Group folder it shares with its widgets
    /// and extensions: only when it runs on the live account. Fixture data and the fake
    /// sign-in (UI tests, demos) never touch it, so demo tasks never reach the widgets, and
    /// nothing a widget queued for the live account is taken in by fixture data.
    public var sharesDataWithExtensions: Bool { self == .live }
}
