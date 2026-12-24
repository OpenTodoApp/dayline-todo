import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

/// The day of ``reminderNow`` in the test's calendar.
private let locationToday = CalendarDay(reminderNow, in: .current)

/// Watching, firing and the notification actions (WP-46, issue #93).
@Suite("Location reminder coordinator")
@MainActor
struct LocationReminderCoordinatorTests {
    struct Harness {
        let coordinator: LocationReminderCoordinator
        let settings: LocationReminderSettingsModel
        let authorizer: FakeLocationAuthorizer
        let monitor: FakeRegionMonitor
        let poster: FakeLocationPoster
        let position: FakePositionSource
        let firings: InMemoryLocationFiringStore
        let source: FakeReminderSource
        let repository: FixtureRepository

        var account: LocationReminderAccount {
            LocationReminderAccount(repository: repository, source: source, firings: firings)
        }
    }

    private func harness(
        _ snapshot: ReminderSnapshot, enabled: Bool = true, access: LocationAccess = .always,
        position: Coordinate? = point(north: 5_000), showsTitles: Bool = false,
        followUps: FakeFollowUpPoster = FakeFollowUpPoster()
    ) -> Harness {
        let authorizer = FakeLocationAuthorizer(access)
        let settings = LocationReminderSettingsModel(
            store: InMemoryLocationReminderPreferencesStore(.init(isEnabled: enabled)), authorizer: authorizer,
            notifications: FakeNotificationCenter())
        let monitor = FakeRegionMonitor()
        let poster = FakeLocationPoster()
        let positionSource = FakePositionSource(position)
        let coordinator = LocationReminderCoordinator(
            settings: settings, monitor: monitor, notifications: poster, position: positionSource,
            showsTitles: { showsTitles }, postFollowUp: { await followUps.post($0) }, now: { reminderNow })
        let repository = FixtureRepository(
            tasks: snapshot.tasks, places: snapshot.places, reminders: snapshot.reminders, now: { reminderNow })
        return Harness(
            coordinator: coordinator, settings: settings, authorizer: authorizer, monitor: monitor, poster: poster,
            position: positionSource, firings: InMemoryLocationFiringStore(), source: FakeReminderSource(snapshot),
            repository: repository)
    }

    private var twoPlaces: ReminderSnapshot {
        ReminderSnapshot(
            tasks: [placeTask("home", at: point()), placeTask("shop", title: "Buy stamps", at: point(north: 5_000))],
            reminders: [
                locationReminder("leave-home", task: "home", kind: .leave),
                locationReminder("arrive-shop", task: "shop"),
            ])
    }

    @Test("Watches the armed reminders, each from the side the phone is on, and follows significant changes")
    func watches() async {
        let h = harness(twoPlaces)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers == ["opentodo.region.arrive-shop", "opentodo.region.leave-home"])
        #expect(h.monitor.assumed("opentodo.region.arrive-shop") == .some(.inside))
        #expect(h.monitor.assumed("opentodo.region.leave-home") == .some(.outside))
        #expect(h.firings.load().states == ["arrive-shop": .inside, "leave-home": .outside])
        #expect(h.position.follows)
        #expect(h.settings.status == .on(watching: 2))

        // Nothing changed: the circles are left alone.
        await h.coordinator.repick().value
        #expect(h.monitor.calls == ["add 2"])
    }

    @Test("Off, or without Always: nothing is watched and position is not followed")
    func notWatching() async {
        for (enabled, access) in [(false, LocationAccess.always), (true, .whenInUse), (true, .denied)] {
            let h = harness(twoPlaces, enabled: enabled, access: access)
            h.coordinator.follow(h.account)
            await h.coordinator.waitUntilIdle()
            #expect(h.monitor.identifiers.isEmpty)
            #expect(!h.position.follows)
        }

        // Turning it off stops watching.
        let h = harness(twoPlaces)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        await h.settings.setEnabled(false)
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.isEmpty)
        #expect(!h.position.follows)
    }

    @Test("More than 19: the nearest are watched and picked again when the phone travels")
    func travel() async {
        let tasks = (0..<25).map { placeTask(String(format: "t%02d", $0), at: point(east: Double($0) * 2_000)) }
        let reminders = (0..<25).map {
            locationReminder(String(format: "r%02d", $0), task: String(format: "t%02d", $0))
        }
        let h = harness(ReminderSnapshot(tasks: tasks, reminders: reminders), position: point())
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.count == 19)
        #expect(h.monitor.identifiers.last == "opentodo.region.r18")
        #expect(h.settings.status == .tooManyPlaces(watching: 19, armed: 25))

        h.coordinator.positionChanged(point(east: 48_000))
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.first == "opentodo.region.r06")
        #expect(h.monitor.identifiers.last == "opentodo.region.r24")
        #expect(h.monitor.calls == ["add 19", "remove 6", "add 6"], "only what changed")
    }

    @Test("A crossing in the reminder's direction notifies once an hour; other reports do not")
    func fires() async {
        let h = harness(twoPlaces, showsTitles: true)
        var account = h.account
        account.id = AccountID(rawValue: "a")
        h.coordinator.follow(account)
        await h.coordinator.waitUntilIdle()
        // Each circle names its account (issue #60).
        let shop = WatchedRegion.identifier(for: "arrive-shop", account: account.id)
        let home = WatchedRegion.identifier(for: "leave-home", account: account.id)
        #expect(h.monitor.identifiers == [shop, home])

        // At the shop already (assumed inside): leaving does not fire "arrive".
        h.coordinator.regionEvent(.init(identifier: shop, state: .outside, date: reminderNow))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty)

        h.coordinator.regionEvent(
            .init(identifier: shop, state: .inside, date: reminderNow.adding(minutes: 1)))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.map(\.reminderID) == ["arrive-shop"])
        #expect(LocationNotificationRequest.owner(in: h.poster.posted.first?.userInfo ?? [:]) == account.id)
        #expect(h.poster.posted.first?.title == "Buy stamps")
        #expect(h.poster.posted.first?.direction == .arrive)

        // A GPS jump at the edge within the hour: no second notification.
        for (minutes, state) in [(2.0, RegionState.outside), (3, .inside), (4, .outside), (5, .inside)] {
            h.coordinator.regionEvent(
                .init(
                    identifier: shop, state: state, date: reminderNow.adding(minutes: minutes))
            )
        }
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.count == 1)

        // An hour later it fires again.
        h.coordinator.regionEvent(
            .init(identifier: shop, state: .outside, date: reminderNow.adding(minutes: 70)))
        h.coordinator.regionEvent(
            .init(identifier: shop, state: .inside, date: reminderNow.adding(minutes: 71)))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.count == 2)

        // Leaving home fires the leave reminder.
        h.coordinator.regionEvent(.init(identifier: home, state: .inside, date: reminderNow))
        h.coordinator.regionEvent(
            .init(identifier: home, state: .outside, date: reminderNow.adding(minutes: 1)))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.last?.reminderID == "leave-home")
        #expect(h.poster.posted.last?.direction == .leave)
    }

    @Test("A reminder dismissed or completed meanwhile, or the setting off, never fires")
    func readsAgainBeforeFiring() async {
        let h = harness(twoPlaces)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        var dismissed = twoPlaces
        dismissed.reminders[1].dismissedAt = reminderNow
        h.source.set(dismissed)
        h.coordinator.regionEvent(.init(identifier: "opentodo.region.arrive-shop", state: .outside, date: reminderNow))
        h.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-shop", state: .inside, date: reminderNow.adding(minutes: 1)))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty)

        h.source.set(twoPlaces)
        h.authorizer.set(.whenInUse)
        h.coordinator.regionEvent(.init(identifier: "opentodo.region.arrive-shop", state: .outside, date: reminderNow))
        h.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-shop", state: .inside, date: reminderNow.adding(minutes: 2)))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty, "without Always nothing fires")
    }

    @Test("Reports that arrive before the account opens are handled once it does")
    func backgroundLaunch() async {
        let h = harness(twoPlaces)
        // The log from the previous run: the phone was outside the shop's circle.
        h.firings.save(LocationFiringLog(states: ["arrive-shop": .outside]))
        h.coordinator.regionEvent(.init(identifier: "opentodo.region.arrive-shop", state: .inside, date: reminderNow))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.map(\.reminderID) == ["arrive-shop"])
        #expect(h.poster.posted.first?.title == nil, "discreet by default")
    }

    @Test("Paused keeps the circles; signed out removes them and the delivered notifications")
    func accounts() async {
        let h = harness(twoPlaces)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        h.coordinator.pause()
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.count == 2)
        #expect(h.poster.removals == 0)

        h.coordinator.follow(nil)
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.isEmpty)
        #expect(h.poster.removals == 1)
        #expect(!h.position.follows)
        #expect(h.settings.armedCount == 0)

        // Another account: the previous account's circles go, its own come.
        let other = ReminderSnapshot(tasks: [placeTask("x")], reminders: [locationReminder("other", task: "x")])
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        h.coordinator.follow(
            LocationReminderAccount(repository: h.repository, source: FakeReminderSource(other), firings: h.firings))
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers == ["opentodo.region.other"])
    }

    @Test("Done completes the task offline; Dismiss writes dismissed_at; both stop watching")
    func actions() async throws {
        let h = harness(twoPlaces)
        await h.repository.setOffline(true)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()

        let stale = await h.coordinator.perform(
            .done, reminderID: "arrive-shop", taskID: "shop", accountID: AccountID(rawValue: "other"))
        #expect(stale == .notFound)
        #expect(await h.repository.task("shop")?.completedAt == nil)
        let done = await h.coordinator.perform(.done, reminderID: "arrive-shop", taskID: "shop")
        #expect(done == .completed)
        #expect(await h.repository.task("shop")?.completedAt == reminderNow)
        #expect(await h.coordinator.perform(.done, reminderID: "arrive-shop", taskID: "shop") == .unchanged)

        let dismissed = await h.coordinator.perform(.dismiss, reminderID: "leave-home", taskID: "home")
        #expect(dismissed == .dismissed)
        #expect(await h.repository.reminder("leave-home")?.dismissedAt == reminderNow)
        #expect(await h.coordinator.perform(.dismiss, reminderID: "leave-home", taskID: "home") == .unchanged)

        let commands = await h.repository.pendingCommands()
        #expect(commands.count == 2, "offline: stored and queued for sync, like any change")

        #expect(await h.coordinator.perform(.dismiss, reminderID: "nope", taskID: "home") == .notFound)
        #expect(await h.coordinator.perform(.done, reminderID: "x", taskID: "nope") == .notFound)

        // The source reads the repository in the app; here the test updates it.
        var after = twoPlaces
        after.tasks[1].completedAt = reminderNow
        after.reminders[0].dismissedAt = reminderNow
        h.source.set(after)
        await h.coordinator.repick().value
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.isEmpty)
    }

    /// "water" repeats daily from today and has the reminder "arrive-water" at the shop's point.
    private var series: ReminderSnapshot {
        var water = placeTask("water", title: "Water the herbs", at: point(north: 5_000))
        water.serverFacts.recurrence = "every day"
        water.due = .allDay(locationToday)
        return ReminderSnapshot(tasks: [water], reminders: [locationReminder("arrive-water", task: "water")])
    }

    /// ``series`` with the server's next date tomorrow.
    private func seriesHarness(
        showsTitles: Bool = false, followUps: FakeFollowUpPoster = FakeFollowUpPoster()
    ) async -> Harness {
        let h = harness(series, showsTitles: showsTitles, followUps: followUps)
        await h.repository.setOccurrenceDates([locationToday.adding(days: 1)], of: "water")
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        return h
    }

    @Test("Done on a repeating task completes the occurrence it fired for, as a list does; the reminder stays")
    func doneRepeating() async throws {
        let h = await seriesHarness()

        // The notification names the occurrence it fired for; the app reads it back.
        h.coordinator.regionEvent(.init(identifier: "opentodo.region.arrive-water", state: .outside, date: reminderNow))
        h.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-water", state: .inside, date: reminderNow.adding(minutes: 1)))
        await h.coordinator.waitUntilIdle()
        let request = try #require(h.poster.posted.first)
        #expect(request.occurrence == locationToday)
        let occurrence = LocationNotificationRequest.occurrence(fromUserInfo: request.userInfo)
        #expect(occurrence == locationToday)

        let done = await h.coordinator.perform(
            .done, reminderID: "arrive-water", taskID: "water", occurrence: occurrence)
        #expect(done == .completed)
        // The server's plan (issue #221): a completed record of today, the series on tomorrow.
        let water = try #require(await h.repository.task("water"))
        #expect(!water.isCompleted, "the series stays open")
        #expect(water.due?.date == locationToday.adding(days: 1))
        let record = try #require(await h.repository.task(TaskID("water:" + locationToday.description)))
        #expect(record.completedAt == reminderNow)
        #expect(record.serverFacts.seriesID == "water")
        #expect(await h.repository.reminder("arrive-water")?.dismissedAt == nil, "the reminder stays on the series")

        // The same notification again: its occurrence is done; tomorrow's is not completed.
        let again = await h.coordinator.perform(
            .done, reminderID: "arrive-water", taskID: "water", occurrence: occurrence)
        #expect(again == .occurrenceMoved)
        #expect(await h.repository.task("water")?.due?.date == locationToday.adding(days: 1))

        // The reminder keeps watching the series for its next occurrence.
        var after = series
        after.tasks[0].due = .allDay(locationToday.adding(days: 1))
        h.source.set(after)
        await h.coordinator.repick().value
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers == ["opentodo.region.arrive-water"])
    }

    @Test("Done on a repeating task offline writes nothing: the occurrence needs the server")
    func doneRepeatingOffline() async {
        let h = await seriesHarness()
        await h.repository.setOffline(true)

        let offline = await h.coordinator.perform(
            .done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
        #expect(offline == .needsConnection)
        #expect(await h.repository.task("water")?.due?.date == locationToday)
        #expect(await h.repository.task("water")?.isCompleted == false)
        #expect(await h.repository.pendingCommands().isEmpty, "nothing queued: the client never plans the next date")

        // Connected again, the same notification completes the occurrence.
        await h.repository.setOffline(false)
        let online = await h.coordinator.perform(
            .done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
        #expect(online == .completed)
        #expect(await h.repository.task("water")?.due?.date == locationToday.adding(days: 1))
    }

    @Test("Done that wrote nothing offline or for a moved occurrence posts a follow-up (issue #239)")
    func doneRepeatingFollowUp() async {
        let followUps = FakeFollowUpPoster()
        let h = await seriesHarness(showsTitles: true, followUps: followUps)
        await h.repository.setOffline(true)
        #expect(
            await h.coordinator.perform(.done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
                == .needsConnection)
        #expect(
            followUps.posted == [
                ReminderFollowUpRequest(reason: .needsConnection, taskID: "water", title: "Water the herbs")
            ])

        await h.repository.setOffline(false)
        #expect(
            await h.coordinator.perform(.done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
                == .completed)
        #expect(followUps.posted.count == 1, "a completion posts nothing")
        #expect(
            await h.coordinator.perform(.done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
                == .occurrenceMoved)
        #expect(followUps.posted.last?.reason == .occurrenceMoved)
        #expect(followUps.posted.count == 2)

        // Dismiss, and Done on a plain task, post nothing.
        _ = await h.coordinator.perform(.dismiss, reminderID: "arrive-water", taskID: "water")
        #expect(followUps.posted.count == 2)

        // Titles off: the generic text.
        let discreet = FakeFollowUpPoster()
        let other = await seriesHarness(followUps: discreet)
        await other.repository.setOffline(true)
        _ = await other.coordinator.perform(
            .done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
        #expect(discreet.posted.map(\.title) == [nil])
    }

    @Test("Done whose occurrence another completion took first answers that the occurrence moved on (C-3)")
    func doneOccurrenceTaken() async {
        let followUps = FakeFollowUpPoster()
        let h = await seriesHarness(followUps: followUps)
        var account = h.account
        account.repository = FailingWritesRepository(base: h.repository, error: CommandError.occurrenceMoved("water")) {
            _ in true
        }
        h.coordinator.follow(account)
        await h.coordinator.waitUntilIdle()

        #expect(
            await h.coordinator.perform(.done, reminderID: "arrive-water", taskID: "water", occurrence: locationToday)
                == .occurrenceMoved)
        #expect(followUps.posted.map(\.reason) == [.occurrenceMoved])
        #expect(await h.repository.task("water")?.due?.date == locationToday)
    }

    @Test("Done on a repeating task without a date, or for another occurrence, writes nothing")
    func doneRepeatingRefused() async {
        var undated = series
        undated.tasks[0].due = nil
        let h = harness(undated)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        #expect(await h.coordinator.perform(.done, reminderID: "arrive-water", taskID: "water") == .repeats)

        let dated = await seriesHarness()
        for occurrence in [nil, locationToday.adding(days: -1)] {
            let outcome = await dated.coordinator.perform(
                .done, reminderID: "arrive-water", taskID: "water", occurrence: occurrence)
            #expect(outcome == .occurrenceMoved)
        }
        #expect(await dated.repository.task("water")?.due?.date == locationToday)
        #expect(await dated.repository.pendingCommands().isEmpty)
        #expect(await h.repository.pendingCommands().isEmpty)
    }

    @Test("A repeating task without a date gets Open and Dismiss; a dated one and a plain task get Done")
    func categoryWhenPosted() async throws {
        var undated = series
        undated.tasks[0].due = nil
        var snapshot = undated
        snapshot.tasks.append(placeTask("shop", title: "Buy stamps", at: point(north: 5_000)))
        snapshot.reminders.append(locationReminder("arrive-shop", task: "shop"))
        let h = harness(snapshot)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        for identifier in ["opentodo.region.arrive-water", "opentodo.region.arrive-shop"] {
            h.coordinator.regionEvent(.init(identifier: identifier, state: .outside, date: reminderNow))
            h.coordinator.regionEvent(
                .init(identifier: identifier, state: .inside, date: reminderNow.adding(minutes: 1)))
        }
        await h.coordinator.waitUntilIdle()
        let posted = Dictionary(uniqueKeysWithValues: h.poster.posted.map { ($0.reminderID, $0) })

        // Done could not complete it (no occurrence), so Open is offered instead, and
        // Dismiss stays (issues #240 and #243).
        let water = try #require(posted["arrive-water"])
        #expect(!water.offersDone)
        #expect(water.occurrence == nil)
        #expect(water.category == .locationWithoutDone)
        #expect(water.category.identifier == "opentodo.location-reminder.without-done")
        #expect(
            water.category.actionIdentifiers == [
                ReminderNotificationAction.open.rawValue, LocationNotificationRequest.Action.dismiss.rawValue,
            ], "Open and Dismiss, no Done")
        // Registered on the iPhone with the location category with Done.
        #expect(AppNotificationCategory.all(locationReminders: true).contains(water.category))
        #expect(!AppNotificationCategory.all(locationReminders: false).contains(water.category))

        let shop = try #require(posted["arrive-shop"])
        #expect(shop.offersDone)
        #expect(shop.category == .location)
        #expect(shop.category.identifier == LocationNotificationRequest.categoryIdentifier)
        #expect(
            shop.category.actionIdentifiers == LocationNotificationRequest.Action.allCases.map(\.rawValue),
            "Done and Dismiss")

        // The dated series fires with Done for its current occurrence.
        let dated = await seriesHarness()
        dated.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-water", state: .outside, date: reminderNow))
        dated.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-water", state: .inside, date: reminderNow.adding(minutes: 1)))
        await dated.coordinator.waitUntilIdle()
        let request = try #require(dated.poster.posted.first)
        #expect(request.offersDone)
        #expect(request.occurrence == locationToday)
        #expect(request.category == .location)
    }

    @Test("Done is offered unless the task repeats without a current occurrence")
    func offersDone() throws {
        let plain = placeTask("shop")
        #expect(LocationNotificationRequest.offersDone(for: plain, at: reminderNow))
        let dated = try #require(series.tasks.first)
        #expect(LocationNotificationRequest.offersDone(for: dated, at: reminderNow))
        var undated = dated
        undated.due = nil
        #expect(!LocationNotificationRequest.offersDone(for: undated, at: reminderNow))

        let region = WatchedRegion(
            reminderID: "arrive-water", taskID: "water", direction: .arrive, center: point(), radiusMeters: 150,
            taskTitle: "Water the herbs", placeName: "Shop")
        #expect(LocationNotificationRequest(region, firedAt: reminderNow, showsTitles: false).offersDone)
        let openOnly = LocationNotificationRequest(region, firedAt: reminderNow, showsTitles: false, task: undated)
        #expect(!openOnly.offersDone)
        #expect(openOnly.category == .locationWithoutDone)
        #expect(openOnly.userInfo.count == 3, "no occurrence in the user info")
        let withDone = LocationNotificationRequest(region, firedAt: reminderNow, showsTitles: false, task: dated)
        #expect(withDone.offersDone)
        #expect(withDone.category == .location)
        #expect(withDone.occurrence == locationToday)
    }

    @Test("A tap, or Open of the category without Done, opens the task; Done, Dismiss and dismissing do not")
    func opensTask() {
        #expect(LocationNotificationRequest.opensTask(actionIdentifier: "tap", isDefaultAction: true))
        #expect(
            LocationNotificationRequest.opensTask(
                actionIdentifier: ReminderNotificationAction.open.rawValue, isDefaultAction: false))
        for action in LocationNotificationRequest.Action.allCases {
            #expect(!LocationNotificationRequest.opensTask(actionIdentifier: action.rawValue, isDefaultAction: false))
        }
        #expect(
            !LocationNotificationRequest.opensTask(
                actionIdentifier: ReminderNotificationAction.complete.rawValue, isDefaultAction: false))
        #expect(
            !LocationNotificationRequest.opensTask(
                actionIdentifier: "com.apple.UNNotificationDismissActionIdentifier", isDefaultAction: false))
    }

    @Test("Dismiss from the category without Done writes dismissed_at, as from the one with Done")
    func dismissWithoutDone() async throws {
        var undated = series
        undated.tasks[0].due = nil
        let h = harness(undated)
        await h.repository.setOffline(true)
        h.coordinator.follow(h.account)
        await h.coordinator.waitUntilIdle()
        h.coordinator.regionEvent(.init(identifier: "opentodo.region.arrive-water", state: .outside, date: reminderNow))
        h.coordinator.regionEvent(
            .init(identifier: "opentodo.region.arrive-water", state: .inside, date: reminderNow.adding(minutes: 1)))
        await h.coordinator.waitUntilIdle()
        let request = try #require(h.poster.posted.first)
        #expect(request.category == .locationWithoutDone)
        #expect(h.monitor.identifiers == ["opentodo.region.arrive-water"])

        // Its Dismiss is the same button as the category with Done's, and the app reads it
        // as that action from the system's response.
        let dismissIdentifier = try #require(request.category.actionIdentifiers.last)
        #expect(AppNotificationCategory.location.actionIdentifiers.contains(dismissIdentifier))
        let action = try #require(LocationNotificationRequest.Action(rawValue: dismissIdentifier))
        #expect(action == .dismiss)
        #expect(!LocationNotificationRequest.opensTask(actionIdentifier: dismissIdentifier, isDefaultAction: false))
        // Its Open is not an action of the coordinator: it opens the task.
        let openIdentifier = try #require(request.category.actionIdentifiers.first)
        #expect(LocationNotificationRequest.Action(rawValue: openIdentifier) == nil)
        #expect(LocationNotificationRequest.opensTask(actionIdentifier: openIdentifier, isDefaultAction: false))

        // Performed with the notification's target and occurrence, as the app does.
        let target = try #require(LocationNotificationRequest.target(fromUserInfo: request.userInfo))
        let outcome = await h.coordinator.perform(
            action, reminderID: target.reminderID, taskID: target.taskID,
            occurrence: LocationNotificationRequest.occurrence(fromUserInfo: request.userInfo))
        #expect(outcome == .dismissed)
        #expect(await h.repository.reminder("arrive-water")?.dismissedAt == reminderNow)
        #expect(await h.repository.pendingCommands().count == 1, "offline: stored and queued for sync")
        #expect(await h.repository.task("water")?.completedAt == nil, "the task stays open")

        // The reminder is off, so its circle goes.
        var after = undated
        after.reminders[0].dismissedAt = reminderNow
        h.source.set(after)
        await h.coordinator.repick().value
        await h.coordinator.waitUntilIdle()
        #expect(h.monitor.identifiers.isEmpty)
    }

    @Test("A notification says which of two tasks with the ID it is about, only where there are two")
    func namesake() async throws {
        for mark in ["n1", nil] {
            var snapshot = twoPlaces
            snapshot.namesakes = ["shop": mark].compactMapValues(\.self)
            let h = harness(snapshot)
            h.coordinator.follow(h.account)
            await h.coordinator.waitUntilIdle()
            for (state, minutes) in [(RegionState.outside, 0.0), (.inside, 1.0)] {
                h.coordinator.regionEvent(
                    .init(
                        identifier: "opentodo.region.arrive-shop", state: state,
                        date: reminderNow.adding(minutes: minutes)))
            }
            await h.coordinator.waitUntilIdle()
            let request = try #require(h.poster.posted.first)
            #expect(request.taskID == "shop")
            #expect(LocationNotificationRequest.namesake(fromUserInfo: request.userInfo) == mark)
        }
    }

    @Test("A plain task's notification names no occurrence")
    func plainTaskHasNoOccurrence() {
        let request = LocationNotificationRequest(
            reminderID: "arrive-shop", taskID: "shop", direction: .arrive, firedAt: reminderNow, title: nil,
            placeName: nil)
        #expect(request.userInfo[LocationNotificationRequest.UserInfoKey.occurrence] == nil)
        #expect(LocationNotificationRequest.occurrence(fromUserInfo: request.userInfo) == nil)
        #expect(LocationNotificationRequest.occurrence(fromUserInfo: ["opentodo.occurrence": "tomorrow"]) == nil)
    }

    // MARK: - Two accounts with the same reminder and task IDs (issue #60)

    private static let accountA = AccountID(rawValue: "account-a")
    private static let accountB = AccountID(rawValue: "account-b")

    /// `h`'s reminders as another account's: the same IDs, a log of its own.
    private func account(
        _ id: AccountID, _ h: Harness, repository: (any Repository)? = nil,
        firings: InMemoryLocationFiringStore = InMemoryLocationFiringStore()
    ) -> LocationReminderAccount {
        var account = LocationReminderAccount(
            repository: repository ?? h.repository, source: h.source, firings: firings)
        account.id = id
        return account
    }

    @Test("A crossing of A's circle never fires B's reminder with the same ID, late or kept while nothing was open")
    func crossingOfAnotherAccount() async {
        let h = harness(twoPlaces)
        h.coordinator.follow(account(Self.accountA, h))
        await h.coordinator.waitUntilIdle()
        let shopA = WatchedRegion.identifier(for: "arrive-shop", account: Self.accountA)
        #expect(h.monitor.identifiers.contains(shopA))

        // The switch: A closes, its circle is crossed, B opens. B was outside the shop.
        h.coordinator.pause()
        h.coordinator.regionEvent(.init(identifier: shopA, state: .inside, date: reminderNow))
        let firings = InMemoryLocationFiringStore()
        firings.save(LocationFiringLog(states: ["arrive-shop": .outside]))
        h.coordinator.follow(account(Self.accountB, h, firings: firings))
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty)
        #expect(h.poster.removals == 1, "What A's reminders delivered is gone")
        let shopB = WatchedRegion.identifier(for: "arrive-shop", account: Self.accountB)
        let homeB = WatchedRegion.identifier(for: "leave-home", account: Self.accountB)
        #expect(h.monitor.identifiers == [shopB, homeB], "None of A's circles is left")

        // Reported only now.
        for (minutes, state) in [(1.0, RegionState.outside), (2, .inside)] {
            h.coordinator.regionEvent(
                .init(identifier: shopA, state: state, date: reminderNow.adding(minutes: minutes)))
        }
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.isEmpty)

        // B's own circle fires for B.
        for (minutes, state) in [(3.0, RegionState.outside), (4, .inside)] {
            h.coordinator.regionEvent(
                .init(identifier: shopB, state: state, date: reminderNow.adding(minutes: minutes)))
        }
        await h.coordinator.waitUntilIdle()
        #expect(h.poster.posted.map(\.accountID) == [Self.accountB])
    }

    @Test("A circle of an earlier build fires once more for the account that watched it, never for another")
    func unownedCircles() async {
        let unowned = WatchedRegion.identifier(for: "arrive-shop")
        for watchedBefore in [true, false] {
            let h = harness(twoPlaces, position: nil)
            let firings = InMemoryLocationFiringStore()
            if watchedBefore { firings.save(LocationFiringLog(states: ["arrive-shop": .outside])) }
            h.coordinator.regionEvent(.init(identifier: unowned, state: .inside, date: reminderNow))
            h.coordinator.follow(account(Self.accountA, h, firings: firings))
            await h.coordinator.waitUntilIdle()
            #expect(h.poster.posted.count == (watchedBefore ? 1 : 0))
            // Its circles name the account now: a late report without one is nobody's.
            firings.save(LocationFiringLog(states: ["arrive-shop": .outside]))
            h.coordinator.regionEvent(
                .init(identifier: unowned, state: .inside, date: reminderNow.adding(minutes: 90)))
            await h.coordinator.waitUntilIdle()
            #expect(h.poster.posted.count == (watchedBefore ? 1 : 0))
        }
    }

    @Test("Replacing an earlier build's circle keeps the side last seen when the position is unknown")
    func unownedCircleKeepsItsSide() async throws {
        let h = harness(twoPlaces, position: nil)
        let region = try #require(LocationReminderSelection.armed(twoPlaces).first { $0.reminderID == "arrive-shop" })
        await h.monitor.add([.init(region: region.monitored, assumed: nil)])
        let firings = InMemoryLocationFiringStore()
        firings.save(LocationFiringLog(states: ["arrive-shop": .outside, "leave-home": .inside]))
        h.coordinator.follow(account(Self.accountA, h, firings: firings))
        await h.coordinator.waitUntilIdle()
        #expect(!h.monitor.identifiers.contains(region.identifier))
        #expect(firings.load().states == ["arrive-shop": .outside], "leave-home had no circle")
    }

    @Test("Done used just before a switch writes to neither account", .timeLimit(.minutes(1)))
    func doneAcrossSwitch() async {
        let h = harness(twoPlaces)
        let gate = WriteGate()
        let held = FailingWritesRepository(
            base: h.repository, afterRead: { _ in await gate.pass() }, fails: { _ in false })
        let b = FixtureRepository(tasks: twoPlaces.tasks, reminders: twoPlaces.reminders, now: { reminderNow })
        h.coordinator.follow(account(Self.accountA, h, repository: held))
        await h.coordinator.waitUntilIdle()
        let done = Task {
            await h.coordinator.perform(.done, reminderID: "arrive-shop", taskID: "shop", accountID: Self.accountA)
        }
        await gate.reached()
        h.coordinator.pause()
        h.coordinator.follow(account(Self.accountB, h, repository: b))
        await gate.open()
        #expect(await done.value == .notFound)
        #expect(await h.repository.task("shop")?.isCompleted == false)
        #expect(await b.task("shop")?.isCompleted == false)
    }

    @Test("Without an open account the actions do nothing")
    func actionsWithoutAccount() async {
        let h = harness(twoPlaces)
        #expect(await h.coordinator.perform(.done, reminderID: "arrive-shop", taskID: "shop") == .notFound)
        #expect(await h.repository.pendingCommands().isEmpty)
    }
}

/// The iPhone's location notifications as the Watch app reads them when watchOS hands it a
/// tap or a button (issue #263): the identifiers and user info the iPhone builds.
@Suite("Location notifications on the Watch")
struct LocationNotificationWatchTests {
    @Test("A tap or Open shows the task on the Watch; Done and Dismiss are never read there")
    func watchOpensTheTask() {
        #expect(WatchReminderResponse.locationIdentifierPrefix == LocationNotificationRequest.identifierPrefix)
        #expect(LocationNotificationRequest.UserInfoKey.taskID == WatchReminderResponse.taskIDKey)
        #expect(ReminderNotificationAction.open.rawValue == WatchReminderResponse.openAction)
        for offersDone in [true, false] {
            for direction in [LocationReminderDirection.arrive, .leave] {
                for occurrence in [nil, locationToday] {
                    let request = LocationNotificationRequest(
                        reminderID: "arrive-water", taskID: "water", direction: direction, firedAt: reminderNow,
                        title: nil, placeName: nil, occurrence: occurrence, offersDone: offersDone)
                    #expect(WatchReminderResponse.Kind(identifier: request.identifier) == .location)
                    #expect(
                        WatchReminderResponse(
                            identifier: request.identifier, actionIdentifier: "", isDefaultAction: true,
                            userInfo: request.userInfo) == .open("water"))
                    // Every button of its category: Open shows the task; Done and Dismiss
                    // run on the iPhone and are nothing on the Watch.
                    for action in request.category.actionIdentifiers {
                        let response = WatchReminderResponse(
                            identifier: request.identifier, actionIdentifier: action, isDefaultAction: false,
                            userInfo: request.userInfo)
                        if LocationNotificationRequest.opensTask(actionIdentifier: action, isDefaultAction: false) {
                            #expect(response == .open("water"))
                        } else {
                            #expect(LocationNotificationRequest.Action(rawValue: action) != nil)
                            #expect(response == nil)
                        }
                    }
                    #expect(
                        request.category.actionIdentifiers.contains(LocationNotificationRequest.Action.done.rawValue)
                            == offersDone)
                }
            }
        }
    }
}
