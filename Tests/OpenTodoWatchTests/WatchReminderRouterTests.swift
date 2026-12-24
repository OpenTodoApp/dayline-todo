import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
import UserNotifications
@testable import OpenTodoWatch

// The iPhone's notifications in the Watch app (issues #27, #248, #263): what a tap or a button
// that watchOS hands to the Watch app does, and how a notification is shown while the app
// is in front. Reading the identifiers and user info is tested on Linux
// (WatchReminderResponseTests).

extension WatchReminderRouter {
    /// A response for the test account.
    fileprivate func handle(_ response: WatchReminderResponse) {
        handle(response, accountKey: "a")
    }
}

@Suite("Watch reminder router")
@MainActor
struct WatchReminderRouterTests {
    /// The response the delegate hands the router for a notification of the iPhone app.
    func response(
        _ identifier: String, action: String = "", tapped: Bool = true, userInfo: [AnyHashable: Any]
    ) -> WatchReminderResponse? {
        WatchReminderResponse(
            identifier: identifier, actionIdentifier: tapped ? UNNotificationDefaultActionIdentifier : action,
            isDefaultAction: tapped, userInfo: userInfo)
    }

    let followUpInfo: [AnyHashable: Any] = [
        "opentodo.taskID": "series", "opentodo.accountID": "a", "opentodo.followUpReason": "occurrence-moved",
    ]

    @Test("A tap or Open on a follow-up shows its task over Today, once, and completes nothing")
    func followUpOpensTheTask() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start(opens: { _, _ in true }, complete: { id, _, _, _ in completed.append(id) })

        router.handle(try #require(response("opentodo.followup.series", userInfo: followUpInfo)))
        #expect(router.pendingTaskID == "series")
        #expect(router.take()?.id == "series")
        #expect(router.take() == nil)

        router.handle(
            try #require(
                response(
                    "opentodo.followup.series", action: WatchReminderResponse.openAction, tapped: false,
                    userInfo: followUpInfo)))
        #expect(router.take()?.id == "series")

        // Dismissing it, or a Complete it never offers, reaches the router as nothing.
        #expect(response("opentodo.followup.series", action: "dismiss", tapped: false, userInfo: followUpInfo) == nil)
        #expect(
            response(
                "opentodo.followup.series", action: WatchReminderResponse.completeAction, tapped: false,
                userInfo: followUpInfo) == nil)
        #expect(completed.isEmpty)
    }

    @Test("A tap or Open on a location notification shows its task; Done and Dismiss complete nothing")
    func locationOpensTheTask() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start(opens: { _, _ in true }, complete: { id, _, _, _ in completed.append(id) })
        let id = "opentodo.location.arrive-water.1796724000000"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "water", "opentodo.reminderID": "arrive-water", "opentodo.direction": "arrive",
        ]

        router.handle(try #require(response(id, userInfo: info)))
        #expect(router.take()?.id == "water")
        #expect(router.take() == nil)
        router.handle(
            try #require(response(id, action: WatchReminderResponse.openAction, tapped: false, userInfo: info)))
        #expect(router.take()?.id == "water")

        // Done and Dismiss run on the iPhone: on the Watch they reach the router as nothing.
        for action in ["opentodo.location.done", "opentodo.location.dismiss", WatchReminderResponse.completeAction] {
            #expect(response(id, action: action, tapped: false, userInfo: info) == nil)
        }
        #expect(completed.isEmpty)
        #expect(router.pendingTaskID == nil)
    }

    @Test("A tap on a reminder shows its task the same way; its Complete queues a completion")
    func reminderStillWorks() throws {
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start(opens: { _, _ in true }, complete: { id, _, _, _ in completed.append(id) })
        let info: [AnyHashable: Any] = ["opentodo.taskID": "t1"]

        router.handle(try #require(response("opentodo.reminder.r.1796724000000", userInfo: info)))
        #expect(router.take()?.id == "t1")
        router.handle(
            try #require(
                response(
                    "opentodo.reminder.r.1796724000000", action: WatchReminderResponse.completeAction,
                    tapped: false, userInfo: info)))
        #expect(completed == ["t1"])
        #expect(router.pendingTaskID == nil)
    }

    @Test("Complete hands on the due date and the namesake that the notification names (#10, #81)")
    func completeNamesTheDueDate() {
        let router = WatchReminderRouter()
        var dates: [CalendarDay?] = []
        var namesakes: [String?] = []
        router.start(
            opens: { _, _ in true },
            complete: { _, _, due, namesake in
                dates.append(due)
                namesakes.append(namesake)
            })
        let day = CalendarDay(year: 2026, month: 3, day: 11)
        router.handle(.complete("t1"), accountKey: "a", due: day)
        router.handle(.complete("t1"), accountKey: "a", namesake: "n1")
        router.handle(.complete("t1"), accountKey: "a")
        #expect(dates == [day, nil, nil])
        #expect(namesakes == [nil, "n1", nil])
    }

    @Test("A notification of another account than the one on the Watch opens and completes nothing")
    func otherAccountIsDropped() throws {
        let store = WatchTodayStore.inMemory(
            snapshot: TodaySnapshot(generatedAt: Date(), items: [], accountKey: "b"), calendar: .current)
        let router = WatchReminderRouter()
        var completed: [TaskID] = []
        router.start(
            opens: { store.opensReminderTask($0, accountKey: $1) },
            complete: { id, account, due, namesake in
                if store.completeFromReminder(id, accountKey: account, due: due, namesake: namesake) {
                    completed.append(id)
                }
            })
        let id = "opentodo.reminder.r.1796724000000"
        let info: [AnyHashable: Any] = ["opentodo.taskID": "t1", "opentodo.accountID": "a"]
        #expect(WatchReminderResponse.accountKey(fromUserInfo: info) == "a")

        // Account A's reminder, still on the Watch after the iPhone opened account B.
        router.handle(try #require(response(id, userInfo: info)), accountKey: "a")
        #expect(router.pendingTaskID == nil)
        router.handle(
            try #require(response(id, action: WatchReminderResponse.completeAction, tapped: false, userInfo: info)),
            accountKey: "a")
        #expect(completed.isEmpty)
        #expect(store.queue.changes.isEmpty)

        // The open account's own notification still shows its task.
        router.handle(try #require(response(id, userInfo: info)), accountKey: "b")
        #expect(router.take()?.id == "t1")
    }

    @Test("A pending notification is checked again after the phone changes accounts")
    func switchBeforeTake() {
        let router = WatchReminderRouter()
        var account = "a"
        router.start(opens: { _, key in key == account }, complete: { _, _, _, _ in })
        router.handle(.open("same"), accountKey: nil)
        #expect(router.pending == nil)
        router.handle(.open("same"), accountKey: "a")
        #expect(router.pendingTaskID == "same")
        account = "b"
        #expect(router.take() == nil)
        #expect(router.pending == nil)
    }

    @Test("In front, a reminder or location notification has its sound, a follow-up none, anything else is not shown")
    func presentation() {
        #expect(
            WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.reminder.r.1796724000000")
                == [.banner, .list, .sound])
        #expect(WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.followup.series") == [.banner, .list])
        #expect(
            WatchReminderRouter.presentationOptions(forIdentifier: "opentodo.location.r.1796724000000")
                == [.banner, .list, .sound])
        #expect(WatchReminderRouter.presentationOptions(forIdentifier: "other.1").isEmpty)
    }
}
