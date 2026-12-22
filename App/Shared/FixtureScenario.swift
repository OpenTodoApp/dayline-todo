import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// The fixture data the app runs on until the live repository exists (WP-23/24), in
/// the states every screen must handle (docs/design.md). Pick one with a launch
/// argument, for example `-OpenTodoFixtureScenario offline`; the default is `sample`.
/// Fixture texts follow the UI language (English or German); the demo also speaks every
/// language of ``DemoLanguage``.
enum FixtureScenario: String, CaseIterable {
    /// The sample dataset, dated around now.
    case sample
    /// The in-app demo with public blog links. Keep automated sample runs host-free.
    case demo
    /// No projects and no tasks: the empty states.
    case empty
    /// Offline with the sample data cached: content stays, with last sync and
    /// pending changes.
    case offline
    /// Every change applies locally but fails to sync: "Not synced" with Retry.
    case failingSync
    /// Every change fails to store: the failed-write banner with Retry.
    case failingWrites
    /// The sample data with half a second of latency on every write.
    case slow
    /// The sample data plus a weekly repeating task due today ("Take out the bins"),
    /// whose next dates the fixture repository knows, so completing or skipping it moves
    /// it on a week as the server would (issue #221).
    case repeating
    /// 2,000 tasks over ten projects and the Inbox (`Fixtures.largeTaskList`), dated around
    /// now, a mix of overdue, today, upcoming, undated and completed: long lists for
    /// scrolling, launch and memory checks with Instruments without a live account
    /// (WP-61, docs/acceptance/m6.md).
    case large
    /// The sample data in two workspaces, Personal and Team, with Work and one Inbox task
    /// in Team (`Fixtures.workspaceSample`): the workspace switcher shows (issue #196).
    case workspaces
    /// The sample data with two shared projects (`Fixtures.teamSample`, issue #159):
    /// Renovation, which the user edits with two invented members, and Family calendar,
    /// which they may only view; tasks assigned to the user and to others.
    case team
    /// The sample data with the account's Today in the day order ("Manual order" in the
    /// web app) and no task placed yet, so Today's rows can be moved by hand (issue #390).
    case dayOrder

    /// The scenario named by the `OpenTodoFixtureScenario` launch argument.
    static var current: FixtureScenario {
        UserDefaults.standard.string(forKey: "OpenTodoFixtureScenario").flatMap(Self.init(rawValue:)) ?? .sample
    }

    /// How many tasks ``large`` has: 2,000, or the number given with the launch argument
    /// `-OpenTodoFixtureTaskCount <n>` (at most 20,000). The performance tests ask for
    /// 2,750, which puts 250 tasks into the Inbox and into each of the ten projects
    /// (docs/workflow.md, "Performance").
    static var largeTaskCount: Int {
        let count = UserDefaults.standard.integer(forKey: "OpenTodoFixtureTaskCount")
        return count > 0 ? min(count, 20_000) : 2_000
    }

    /// The UI language's fixtures: German for a German UI, English otherwise.
    static var uiLanguage: FixtureLanguage {
        Locale.current.language.languageCode?.identifier == "de" ? .german : .english
    }

    /// The UI language's demo, with its script (Simplified or Traditional Chinese); English when the demo
    /// isn't written in it.
    static var demoLanguage: DemoLanguage {
        DemoLanguage(locale: .current)
    }

    /// The scenario's data in `language`. The demo follows ``demoLanguage`` unless a language
    /// is given.
    func makeRepository(language: FixtureLanguage? = nil) -> FixtureRepository {
        let demoLanguage = language.map { DemoLanguage($0) } ?? Self.demoLanguage
        let language = language ?? Self.uiLanguage
        let data: FixtureDataset
        var workspaces: [Workspace] = []
        var team = Team.none
        switch self {
        case .demo: data = Fixtures.demo(in: demoLanguage, now: Date(), calendar: .current)
        case .empty: data = FixtureDataset(projects: [], tasks: [])
        case .large:
            data = Fixtures.largeTaskList(
                count: Self.largeTaskCount, language: language, now: Date(), calendar: .current)
        case .workspaces:
            let sample = Fixtures.workspaceSample(language, now: Date(), calendar: .current)
            data = sample.data
            workspaces = sample.workspaces
        case .team:
            let sample = Fixtures.teamSample(language, now: Date(), calendar: .current)
            data = sample.data
            team = sample.team
        default: data = Fixtures.sample(language, now: Date(), calendar: .current)
        }
        let series = self == .repeating ? Fixtures.repeatingSeries(language, now: Date(), calendar: .current) : nil
        let repository = FixtureRepository(
            projects: data.projects,
            tasks: data.tasks + (series.map { [$0.task] } ?? []),
            sections: data.sections,
            labels: data.labels,
            // Saved places and the tasks' reminders (issue #125), so the detail's Reminder
            // row shows location reminders and their places in fixture runs and UI tests.
            places: data.places,
            reminders: data.reminders,
            // A thread on the expense report (issue #159), by the sample account and an
            // invented teammate.
            comments: self == .empty || self == .demo ? []
                : Fixtures.sampleComments(language, now: Date(), calendar: .current),
            latency: self == .slow ? .milliseconds(500) : .zero,
            workspaces: workspaces,
            team: team
        )
        // Invented places for the Where editor's address search (issue #93): fixture runs
        // never reach a server or a map provider.
        let catalog =
            self == .demo ? Fixtures.demoPlaceSearchCatalog(demoLanguage) : Fixtures.placeSearchCatalog(language)
        Task { await repository.setPlaceSearchCatalog(catalog) }
        switch self {
        case .sample, .demo, .empty, .slow, .large, .workspaces, .team:
            break
        case .repeating:
            if let series {
                Task { await repository.setOccurrenceDates(series.occurrenceDates, of: series.task.id) }
            }
        case .dayOrder:
            let manual = DayOrderSettings(
                sortBy: DayOrderSettings.manualSort, sortDirection: DayOrderSettings.ascending)
            Task { await repository.setDayOrder(manual) }
        case .offline:
            Task { await repository.setOffline(true) }
        case .failingSync:
            Task { await repository.setFailure(.failingSync(.server(statusCode: 503))) }
        case .failingWrites:
            Task { await repository.setFailure(.throwing(.timeout())) }
        }
        return repository
    }
}

extension FixtureRepository {
    /// Sample data in the user's language, dated around now.
    static let placeholder: FixtureRepository = FixtureScenario.sample.makeRepository()
}
