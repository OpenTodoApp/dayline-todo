import Foundation
import OpenTodoWatchBridge
import SwiftUI

@main
struct OpenTodoWatchApp: App {
    @State private var model: WatchTodayModel
    /// The real iPhone link; `nil` in the Debug prototype.
    private let connectivity: WatchConnectivityLink?
    /// The iPhone's reminder notifications tapped on the Watch (issue #27).
    @State private var reminders: WatchReminderRouter
    /// The New Task control's requests to open dictation (audit G-20).
    @State private var quickAdd: WatchQuickAddRequests
    #if DEBUG
    /// The pretend iPhone, only in the Debug prototype (launch arguments, see
    /// ``WatchPrototypeConfiguration``).
    @State private var simulation: SimulatedPhoneLink?
    #endif
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let calendar = Calendar.autoupdatingCurrent
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if WatchPrototypeConfiguration.isRequested(in: arguments) {
            // WP-14 prototype: fixture snapshot and a pretend iPhone. Nothing on disk.
            let configuration = WatchPrototypeConfiguration(arguments: arguments)
            let link = SimulatedPhoneLink(
                isPhoneReachable: configuration.isPhoneReachable,
                timing: configuration.timing
            )
            // Fixture texts in the language the UI is shown in.
            let uiLocale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
            let language = WatchFixtureFeed.language(for: uiLocale)
            let now = Date()
            let snapshot = WatchFixtureFeed.snapshotWithLists(
                language: language,
                now: now,
                calendar: calendar,
                empty: configuration.isTodayEmpty
            )
            _simulation = State(initialValue: link)
            let model = WatchTodayModel(snapshot: snapshot, link: link, calendar: calendar)
            _model = State(initialValue: model)
            _reminders = State(initialValue: Self.reminderRouter(for: model))
            _quickAdd = State(initialValue: Self.quickAddRequests())
            connectivity = nil
            return
        }
        _simulation = State(initialValue: nil)
        #endif
        // The real iPhone link: the last snapshot and the change queue from disk at once,
        // then snapshots, durable commands and acks over WatchConnectivity.
        let link = WatchConnectivityLink()
        // What the complications and the Smart Stack show, from the first moment (audit G-20).
        let model = WatchTodayModel(
            store: .applicationSupport(calendar: calendar), link: link, complications: .appGroup())
        link.activate()
        _model = State(initialValue: model)
        connectivity = link
        // Before any window: a tap on a notification that launched the app arrives right after.
        _reminders = State(initialValue: Self.reminderRouter(for: model))
        _quickAdd = State(initialValue: Self.quickAddRequests())
    }

    /// Listens for the New Task control from launch: its intent may run in this process.
    private static func quickAddRequests() -> WatchQuickAddRequests {
        let requests = WatchQuickAddRequests(container: WatchAppGroup.container)
        requests.start()
        return requests
    }

    private static func reminderRouter(for model: WatchTodayModel) -> WatchReminderRouter {
        let router = WatchReminderRouter()
        router.start(
            opens: { [weak model] taskID, account in model?.opensReminderTask(taskID, accountKey: account) ?? false },
            complete: { [weak model] taskID, account, due, namesake in
                model?.completeFromReminder(taskID, accountKey: account, due: due, namesake: namesake)
            })
        return router
    }

    var body: some Scene {
        WindowGroup {
            todayView
                .watchAppearance()
                .sensoryFeedback(.success, trigger: model.savedFeedback)
                .sensoryFeedback(.error, trigger: model.failureFeedback)
                .task {
                    // While the app runs: resends of the durable queue (backoff per
                    // WatchResendPolicy) and the day change at the day start, whichever is
                    // due first, at least once a minute.
                    while !Task.isCancelled {
                        let wait = model.refresh()
                        try? await Task.sleep(for: .seconds(wait))
                    }
                }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // An encrypted account's tasks are only here while the app is in front (issue #81).
            model.sceneChanged(to: phase)
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            // Back from the background (the loop above was suspended): maybe a new day.
            model.refresh()
            // Opened by the New Task control: dictation.
            quickAdd.check()
        }
        // Snapshots and acks that arrive while the app is in the background (or not
        // running): the system wakes the app, the session hands them over, the model saves
        // them; the task ends once nothing is pending (issue #149).
        .backgroundTask(.watchConnectivity) { [connectivity] in
            await connectivity?.finishPendingContent()
        }
    }

    @ViewBuilder
    private var todayView: some View {
        #if DEBUG
        WatchTodayView(model: model, simulation: simulation, reminders: reminders, quickAdd: quickAdd)
        #else
        WatchTodayView(model: model, reminders: reminders, quickAdd: quickAdd)
        #endif
    }
}
