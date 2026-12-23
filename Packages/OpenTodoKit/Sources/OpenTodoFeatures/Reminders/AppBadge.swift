import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository
import Synchronization

/// The number on the app icon (issue #308): the open tasks of the Today view, the overdue
/// ones included, on the account's day. On the iPhone it is the app icon's badge, on the
/// Mac the Dock tile's.
///
/// It counts exactly what the Today list shows (docs/design.md: "the Today badge counts
/// everything the Today list shows (overdue included)"), by the rules of
/// ``TodayBucketing/todayGroup(for:now:calendar:)``: due today or earlier, a deadline today
/// or passed, started, and This Evening. Completed and deleted tasks never count, and
/// neither do skipped occurrence records (they carry `completed_at`). The day starts at the
/// account's `user_prefs.day_start` (``DayStart``): until then, the previous day's tasks
/// are today's.
///
/// Every workspace counts (the account's whole repository, ``Repository/unscoped``): the
/// icon belongs to the app, not to a window and its chosen workspace, as reminders,
/// Spotlight and the Watch do (docs/architecture.md, "Workspaces").
///
/// Tasks assigned to someone else count while "Show tasks assigned to others" is on, as
/// the Today list shows them then, and not while it is off (``OthersTasksFilter``; owner
/// decision of 2026-12-11, issue #334), as the sidebar's Today count
/// (``TodayModel/badgeCount``). Upstream's sidebar count and badge leave them out whatever
/// the switch says (openspec/specs/task-assignment/spec.md v1.15.0,
/// web/src/lib/sidebarCounts.ts).
public enum AppBadgeCount {
    /// The badge for Today's tasks as a repository lists them (``Repository/today()``,
    /// which applies the day start), without the ones `filter` leaves out.
    public static func count(_ buckets: TodayBuckets, filter: OthersTasksFilter) -> Int {
        filter.visible(buckets).count
    }

    /// The badge for the counts a repository reports (``Repository/openTaskCounts()``,
    /// which applies the day start).
    public static func count(_ counts: OpenTaskCounts) -> Int {
        max(counts.today, 0)
    }

    /// The badge for `tasks` at `now`, with the account's day start: the rule
    /// ``count(_:)`` applies to what a repository counts.
    public static func count(
        of tasks: some Sequence<TaskItem>, now: Date, calendar: Calendar, dayStartMinutes: Int
    ) -> Int {
        let accountNow = DayStart(minutes: dayStartMinutes).accountTime(now, in: calendar)
        return count(OpenTaskCounts.counting(tasks, now: accountNow, calendar: calendar))
    }
}

/// This device's badge setting (Settings › Notifications). On by default; not synced.
public struct AppBadgePreferences: Hashable, Sendable, Codable {
    /// The app icon shows the count.
    public var showsCount: Bool

    public init(showsCount: Bool = true) {
        self.showsCount = showsCount
    }

    private enum CodingKeys: String, CodingKey {
        case showsCount
    }

    /// Decodes; a missing value is the default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showsCount = try container.decodeIfPresent(Bool.self, forKey: .showsCount) ?? true
    }
}

/// Where the badge setting is kept.
public protocol AppBadgePreferencesStore: Sendable {
    func load() -> AppBadgePreferences
    func save(_ preferences: AppBadgePreferences)
}

/// Keeps the badge setting in `UserDefaults` (no secrets, nothing per account).
public struct UserDefaultsAppBadgePreferencesStore: AppBadgePreferencesStore, @unchecked Sendable {
    // UserDefaults is thread-safe; it is not marked Sendable on every platform.
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "OpenTodoAppBadgePreferences") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppBadgePreferences {
        guard let data = defaults.data(forKey: key),
            let preferences = try? JSONDecoder().decode(AppBadgePreferences.self, from: data)
        else { return AppBadgePreferences() }
        return preferences
    }

    public func save(_ preferences: AppBadgePreferences) {
        guard let data = try? JSONEncoder().encode(preferences) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The badge setting in memory (tests, previews).
public final class InMemoryAppBadgePreferencesStore: AppBadgePreferencesStore {
    private let stored: Mutex<AppBadgePreferences>

    public init(_ preferences: AppBadgePreferences = AppBadgePreferences()) {
        stored = Mutex(preferences)
    }

    public func load() -> AppBadgePreferences { stored.withLock { $0 } }
    public func save(_ preferences: AppBadgePreferences) { stored.withLock { $0 = preferences } }
}

/// Whether the system shows the app's badge.
public enum AppBadgePermission: Hashable, Sendable {
    /// Not asked yet (iPhone): the badge needs the notification permission, which is asked
    /// together with alerts and sounds, never on its own.
    case notAsked
    /// Notifications or their badges are off for the app in the system Settings.
    case denied
    /// The badge is shown (always on the Mac, where the Dock tile needs no permission).
    case allowed
}

/// The system's badge, as ``AppBadgeModel`` needs it: `UNUserNotificationCenter` on the
/// iPhone, the Dock tile on the Mac; tests use a fake.
public protocol AppBadgeSystem: Sendable {
    /// Shows `count` on the app icon; 0 shows none.
    func setCount(_ count: Int) async
    /// The current permission.
    func permission() async -> AppBadgePermission
    /// Asks for the notification permission (alerts, sounds and badges, the same question
    /// as for reminders); `true` when allowed.
    func requestPermission() async -> Bool
}

/// The badge on the app icon: the setting, the system's permission and the count it shows
/// (issue #308). One for the app's lifetime (``AppBadgeCount`` says what it counts).
///
/// - It follows the open account's repository (``follow(_:)``): while the switch is on it
///   observes ``Repository/today()``, ``Repository/team()`` and
///   ``Repository/showsOthersTasks()``, which the repository re-evaluates after every
///   change (local edits and every sync) and Today also at every start of the account's
///   day, and counts ``AppBadgeCount/count(_:filter:)``.
///   Without an account (signed out, fixture or demo data) it shows no badge.
/// - The background refresh asks for the count once more after its sync (``updateNow()``).
/// - Off, or 0, shows no badge.
/// - The iPhone shows the badge only with the notification permission. Turning the switch
///   on asks for it when it was never asked (the same question as for reminders, with
///   badges, alerts and sounds); so does ``requestPermission()``. It is on by default, but
///   nothing is asked until the user acts.
@Observable
@MainActor
public final class AppBadgeModel {
    /// The stored setting.
    public private(set) var preferences: AppBadgePreferences
    /// The system permission as last read (``refreshPermission()``).
    public private(set) var permission: AppBadgePermission = .allowed
    /// `true` while the system's permission question is shown.
    public private(set) var isRequestingPermission = false
    /// The count last given to the system (0: no badge); `nil` before the first.
    public private(set) var shownCount: Int?

    @ObservationIgnored private let store: any AppBadgePreferencesStore
    @ObservationIgnored private let system: any AppBadgeSystem
    @ObservationIgnored private var repository: (any Repository)?
    /// Nothing is known yet (``pause()``).
    @ObservationIgnored private var isPaused = false
    @ObservationIgnored private var observation: Task<Void, Never>?
    /// The repository's latest count, while one is followed and the switch is on.
    @ObservationIgnored private var latestCount: Int?
    /// The last write to the system; the next waits for it, so they arrive in order.
    @ObservationIgnored private var lastWrite: Task<Void, Never>?

    public init(store: any AppBadgePreferencesStore, system: any AppBadgeSystem) {
        self.store = store
        self.system = system
        preferences = store.load()
    }

    /// The count the icon should show now.
    public var wantedCount: Int {
        guard preferences.showsCount, repository != nil else { return 0 }
        return latestCount ?? 0
    }

    /// Follows another account's repository, or none (`nil`: no badge).
    public func follow(_ repository: (any Repository)?) {
        isPaused = false
        self.repository = repository
        latestCount = nil
        restartObservation()
        apply(force: shownCount == nil)
    }

    /// The open account is encrypted and the server has not said yet whether it is unlocked
    /// (issue #81). The icon keeps the number it has, since a background refresh would
    /// otherwise clear it at every start, until the next ``follow(_:)``.
    public func pause() {
        isPaused = true
        repository = nil
        restartObservation()
    }

    /// Turns the count on (asking for the permission when it was never asked) or off.
    public func setShowsCount(_ showsCount: Bool) async {
        update { $0.showsCount = showsCount }
        restartObservation()
        apply()
        guard showsCount else { return }
        await refreshPermission()
        if permission == .notAsked { await requestPermission() }
    }

    /// Reads the system permission again (when the Settings page shows and when the app
    /// becomes active: the user may have changed it in the system Settings).
    public func refreshPermission() async {
        permission = await system.permission()
    }

    /// Asks for the notification permission with badges (iPhone), then reads it again.
    public func requestPermission() async {
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        let allowed = await system.requestPermission()
        isRequestingPermission = false
        permission = allowed ? await system.permission() : .denied
        if allowed, permission == .notAsked { permission = .allowed }
        // Allowed now: the system shows the count it was given before.
        apply(force: true)
    }

    /// Reads the count once and shows it, for the background refresh after its sync: the
    /// observation does the same, but the system may suspend the app before it runs.
    public func updateNow() async {
        guard let repository, preferences.showsCount else {
            apply()
            await lastWrite?.value
            return
        }
        let buckets = await Self.first(repository.today())
        let filter = await OthersTasksFilter.current(of: repository)
        if self.repository as AnyObject === repository as AnyObject, let buckets {
            latestCount = AppBadgeCount.count(buckets, filter: filter)
        }
        apply()
        await lastWrite?.value
    }

    // MARK: - Private

    private func restartObservation() {
        observation?.cancel()
        observation = nil
        guard let repository, preferences.showsCount else {
            latestCount = nil
            return
        }
        let counts = LatestValues.combine(repository.today(), OthersTasksFilter.updates(of: repository)) {
            buckets, filter in AppBadgeCount.count(buckets, filter: filter)
        }
        observation = Task { [weak self] in
            for await count in counts {
                guard !Task.isCancelled, let self else { return }
                self.latestCount = count
                self.apply()
            }
        }
    }

    /// The first element of a query: its current snapshot.
    private static func first<Element: Sendable>(_ stream: AsyncStream<Element>) async -> Element? {
        for await element in stream { return element }
        return nil
    }

    /// Gives the system the wanted count when it differs from the one it has (always with
    /// `force`).
    private func apply(force: Bool = false) {
        // Turned off, it goes at once also while nothing is known.
        guard !isPaused || !preferences.showsCount else { return }
        let count = wantedCount
        guard force || count != shownCount else { return }
        shownCount = count
        let (previous, system) = (lastWrite, system)
        lastWrite = Task {
            await previous?.value
            await system.setCount(count)
        }
    }

    private func update(_ change: (inout AppBadgePreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        preferences = next
        store.save(next)
    }
}
