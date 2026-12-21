#if DEBUG
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge

// Pure value types, no SwiftUI: unit-testable without a watchOS host.
//
// Debug builds only, like the iPhone's `--fixtures` (docs/architecture.md, "Launch
// mode"): a Release build always talks to the real iPhone app.

/// Launch options of the fixture prototype (WP-14). Since WP-32 the app talks to the
/// real iPhone app over WatchConnectivity; the prototype (fixture snapshot, pretend
/// iPhone) runs only in Debug builds, and only when one of these arguments is given.
///
/// Launch arguments (Xcode scheme › Run › Arguments, or `simctl launch`):
/// - `--prototype`: run the prototype with its defaults.
/// - `--simulate-phone-unreachable`: start with the iPhone unreachable, so changes
///   stay "Saved on Watch" until reachability is switched on again.
/// - `--simulate-empty-today`: start with an empty Today list.
/// - `--simulate-instant-sync`: no delays between the three states.
struct WatchPrototypeConfiguration: Hashable, Sendable {
    static let prototypeArgument = "--prototype"
    static let phoneUnreachableArgument = "--simulate-phone-unreachable"
    static let emptyTodayArgument = "--simulate-empty-today"
    static let instantSyncArgument = "--simulate-instant-sync"

    /// `true` when any prototype argument is given.
    static func isRequested(in arguments: [String]) -> Bool {
        let options = [prototypeArgument, phoneUnreachableArgument, emptyTodayArgument, instantSyncArgument]
        return arguments.contains { options.contains($0) }
    }

    var isPhoneReachable: Bool
    var isTodayEmpty: Bool
    var timing: SimulatedSyncTiming

    init(
        isPhoneReachable: Bool = true,
        isTodayEmpty: Bool = false,
        timing: SimulatedSyncTiming = .prototype
    ) {
        self.isPhoneReachable = isPhoneReachable
        self.isTodayEmpty = isTodayEmpty
        self.timing = timing
    }

    init(arguments: [String]) {
        self.init(
            isPhoneReachable: !arguments.contains(Self.phoneUnreachableArgument),
            isTodayEmpty: arguments.contains(Self.emptyTodayArgument),
            timing: arguments.contains(Self.instantSyncArgument) ? .instant : .prototype
        )
    }
}

/// How long the simulated iPhone takes to answer.
struct SimulatedSyncTiming: Hashable, Sendable {
    /// From sending until the iPhone confirms receipt ("Sent to iPhone").
    var receive: Duration
    /// From receipt until the server confirms ("Synced").
    var sync: Duration

    /// Slow enough to read each state on the Watch.
    static let prototype = SimulatedSyncTiming(receive: .milliseconds(1_500), sync: .milliseconds(2_500))
    static let instant = SimulatedSyncTiming(receive: .zero, sync: .zero)
}

/// Builds the Today snapshot from fixtures, the way the iPhone builds it from the
/// Repository: Today buckets → ``TodaySnapshot``.
enum WatchFixtureFeed {
    /// German fixtures when the user's language is German, otherwise English.
    static func language(for locale: Locale) -> FixtureLanguage {
        locale.language.languageCode?.identifier == FixtureLanguage.german.rawValue ? .german : .english
    }

    static func todaySnapshot(
        language: FixtureLanguage,
        now: Date,
        calendar: Calendar,
        empty: Bool = false
    ) -> TodaySnapshot {
        guard !empty else { return TodaySnapshot(generatedAt: now, items: [], accountKey: "fixtures") }
        let data = Fixtures.sample(language, now: now, calendar: calendar)
        let buckets = TodayBucketing.buckets(for: data.tasks, now: now, calendar: calendar)
        return TodaySnapshot(generatedAt: now, buckets: buckets, accountKey: "fixtures")
    }

    /// ``todaySnapshot(language:now:calendar:empty:)`` with the lists next to it (issue #97): the
    /// fixtures' Inbox, next days and first projects, as if those were the favorites.
    static func snapshotWithLists(
        language: FixtureLanguage, now: Date, calendar: Calendar, empty: Bool = false
    ) -> TodaySnapshot {
        var snapshot = todaySnapshot(language: language, now: now, calendar: calendar, empty: empty)
        let data = empty ? nil : Fixtures.sample(language, now: now, calendar: calendar)
        let open = (data?.tasks ?? []).filter { !$0.isCompleted && !$0.isDeleted }
        let projects = (data?.projects ?? []).filter { !$0.isArchived }.prefix(WatchLists.maximumProjectCount)
        let source = WatchListSource(
            inbox: open.filter(\.isInInbox),
            upcoming: UpcomingGrouping.days(for: open, now: now, calendar: calendar),
            projects: projects.map { project in
                WatchListSource.Project(
                    id: project.id, name: project.name, tasks: open.filter { $0.projectID == project.id })
            })
        snapshot.setLists(WatchLists(source: source, today: CalendarDay(now, in: calendar)))
        return snapshot
    }
}
#endif
