import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoWatchBridge

@Suite("Reminder notifications on the Watch")
@MainActor
struct WatchReminderResponseTests {
    let clock = TestClock()

    @Test("The account on a mirrored notification must agree with the one in its user info")
    func mirroredAccount() {
        for prefix in ["opentodo.reminder.", "opentodo.snooze.", "opentodo.location.", "opentodo.followup."] {
            let identifier = prefix + "a1/YQ==.t1"
            let info = ["opentodo.taskID": "t1", "opentodo.accountID": "a"]
            func response(_ id: String, _ payload: [String: String], complete: Bool = false) -> WatchReminderResponse? {
                WatchReminderResponse(
                    identifier: id, actionIdentifier: WatchReminderResponse.completeAction,
                    isDefaultAction: !complete, userInfo: payload)
            }
            #expect(response(identifier, info) == .open(TaskID("t1")))
            #expect(response(prefix + "t1", info) == .open(TaskID("t1")))
            #expect(response(identifier, ["opentodo.taskID": "t1"]) == nil)
            #expect(response(prefix + "a1/YQ==.", info) == nil)
            #expect(response(prefix + "a1/YQ==.a1/Yg==.item", info) == nil)
            let other = ["opentodo.taskID": "t1", "opentodo.accountID": "b"]
            #expect(response(identifier, other) == nil)
            #expect(response(identifier, other, complete: true) == nil)
            let canComplete = prefix == "opentodo.reminder." || prefix == "opentodo.snooze."
            #expect(response(identifier, info, complete: true) == (canComplete ? .complete(TaskID("t1")) : nil))
        }
    }

    @Test(
        "A mirrored reminder with a conflicting ID never opens or completes a task",
        arguments: [
            "opentodo.reminder.r.1.123", "opentodo.snooze.r.1", "opentodo.location.r.1.123",
        ])
    func reminderMismatch(identifier: String) {
        func response(_ reminder: String, tap: Bool) -> WatchReminderResponse? {
            WatchReminderResponse(
                identifier: identifier, actionIdentifier: WatchReminderResponse.completeAction,
                isDefaultAction: tap, userInfo: ["opentodo.taskID": "t1", "opentodo.reminderID": reminder])
        }
        #expect(response("r.1", tap: true) == .open("t1"))
        #expect(response("r", tap: true) == nil)
        #expect(response("r", tap: false) == nil)
    }

    private let info: [AnyHashable: Any] = ["opentodo.taskID": "t1", "opentodo.reminderID": "r"]

    @Test("A tap or Open shows the task; Complete completes it; anything else is ignored")
    func parsing() {
        let id = "opentodo.reminder.r.1796724000000"
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.completeAction, isDefaultAction: false,
                userInfo: info)?.taskID == "t1")
        // Dismissed, another app's notification, or no task.
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: "other.1", actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
    }

    @Test("A tap or Open on a follow-up shows its task; nothing else does (issue #248)")
    func followUp() {
        let id = "opentodo.followup.t1"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "t1", "opentodo.accountID": "a", "opentodo.followUpReason": "needs-connection",
        ]
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        // A follow-up has no Complete: even a Complete action never completes from it.
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.completeAction, isDefaultAction: false,
                userInfo: info) == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: ["opentodo.taskID": ""])
                == nil)
    }

    @Test("A tap or Open on a location notification shows its task; Done and Dismiss are never read (issue #263)")
    func location() {
        let id = "opentodo.location.r.1796724000000"
        let info: [AnyHashable: Any] = [
            "opentodo.taskID": "t1", "opentodo.reminderID": "r", "opentodo.direction": "arrive",
            "opentodo.occurrence": "2026-12-09",
        ]
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: info)
                == .open("t1"))
        // Open of the category without Done.
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: WatchReminderResponse.openAction, isDefaultAction: false,
                userInfo: info) == .open("t1"))
        // Done and Dismiss are background actions, which run on the iPhone; on the Watch
        // they are nothing, and so is a Complete the notification never offers.
        for action in ["opentodo.location.done", "opentodo.location.dismiss", WatchReminderResponse.completeAction] {
            #expect(
                WatchReminderResponse(identifier: id, actionIdentifier: action, isDefaultAction: false, userInfo: info)
                    == nil)
        }
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "dismiss", isDefaultAction: false, userInfo: info)
                == nil)
        #expect(
            WatchReminderResponse(identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: [:]) == nil)
        #expect(
            WatchReminderResponse(
                identifier: id, actionIdentifier: "tap", isDefaultAction: true, userInfo: ["opentodo.taskID": ""])
                == nil)
    }

    @Test("The Watch reads reminders, follow-ups and location notifications; a follow-up alone plays no sound")
    func kinds() {
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.reminder.r.1796724000000") == .reminder)
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.followup.t1") == .followUp)
        #expect(WatchReminderResponse.Kind(identifier: "opentodo.location.r.1796724000000") == .location)
        #expect(WatchReminderResponse.Kind(identifier: "other.1") == nil)
        #expect(WatchReminderResponse.Kind.reminder.playsSound)
        #expect(!WatchReminderResponse.Kind.followUp.playsSound)
        #expect(WatchReminderResponse.Kind.location.playsSound)
    }

    @Test("Complete from a notification queues a change only for a task the Watch shows open, of its account")
    func completeFromReminder() {
        let store = WatchTodayStore(
            outbox: .inMemory(now: clock.closure), snapshotStorage: InMemoryWatchBridgeStorage(),
            calendar: Times.calendar, now: clock.closure)
        // Before the first snapshot nothing is known.
        #expect(!store.completeFromReminder(Tasks.today.id, accountKey: fixtureAccountKey))
        store.receive(.snapshot(TodaySnapshot(
            generatedAt: Times.now, buckets: Tasks.buckets, accountKey: fixtureAccountKey)))
        // Not in the iPhone's Today (not due today): nothing.
        #expect(!store.completeFromReminder("unknown", accountKey: fixtureAccountKey))
        #expect(store.completeFromReminder(Tasks.today.id, accountKey: fixtureAccountKey))
        #expect(store.queue.changes.map(\.state) == [.savedOnWatch])
        #expect(store.queue.changes.map(\.command.accountKey) == [fixtureAccountKey])
        // Completed already: not queued twice.
        #expect(!store.completeFromReminder(Tasks.today.id, accountKey: fixtureAccountKey))
        #expect(store.queue.changes.count == 1)
    }

    @Test("Complete from a notification is for the occurrence it reminded of, never for the next one (#10)")
    func completeFromReminderOfAnOccurrence() {
        func store(showing day: CalendarDay) -> WatchTodayStore {
            var series = Tasks.task("series", due: .allDay(day))
            series.serverFacts.recurrence = "every day"
            let buckets = TodayBucketing.buckets(for: [series], now: Times.now, calendar: Times.calendar)
            return .inMemory(
                snapshot: TodaySnapshot(generatedAt: Times.now, buckets: buckets, accountKey: fixtureAccountKey),
                calendar: Times.calendar, now: clock.closure)
        }
        let yesterday = Times.today.adding(days: -1)
        // The series moved on since the reminder: nothing is queued.
        let moved = store(showing: Times.today)
        #expect(!moved.completeFromReminder("task-series", accountKey: fixtureAccountKey, due: yesterday))
        #expect(moved.queue.changes.isEmpty)
        #expect(moved.completeFromReminder("task-series", accountKey: fixtureAccountKey, due: Times.today))
        #expect(moved.queue.changes.map(\.command.shown) == [.init(due: Times.today, isRepeating: true)])
        // The Watch missed the snapshot that moved it: the change names the reminder's date.
        let behind = store(showing: yesterday)
        #expect(behind.completeFromReminder("task-series", accountKey: fixtureAccountKey, due: Times.today))
        #expect(behind.queue.changes.map(\.command.shown) == [.init(due: Times.today, isRepeating: true)])
        #expect(behind.content().row(for: "task-series")?.isCompleted == false, "its row is another occurrence")
        // A notification without a due date: the row's.
        let older = store(showing: Times.today)
        #expect(older.completeFromReminder("task-series", accountKey: fixtureAccountKey))
        #expect(older.queue.changes.map(\.command.shown?.due) == [Times.today])
    }

    @Test("The due date a notification names is read from its user info")
    func due() {
        #expect(WatchReminderResponse.due(fromUserInfo: ["opentodo.dueDate": "2026-03-11"]) == Times.today)
        #expect(WatchReminderResponse.due(fromUserInfo: ["opentodo.dueDate": "11.03.2026"]) == nil)
        #expect(WatchReminderResponse.due(fromUserInfo: ["opentodo.dueDate": 7]) == nil)
        #expect(WatchReminderResponse.due(fromUserInfo: ["opentodo.taskID": "t1"]) == nil)
    }

    @Test("The account a notification names is read from its user info")
    func accountKey() {
        #expect(WatchReminderResponse.accountKey(fromUserInfo: ["opentodo.accountID": "account-a"]) == "account-a")
        #expect(WatchReminderResponse.accountKey(fromUserInfo: ["opentodo.accountID": ""]) == nil)
        #expect(WatchReminderResponse.accountKey(fromUserInfo: ["opentodo.accountID": 7]) == nil)
        #expect(WatchReminderResponse.accountKey(fromUserInfo: ["opentodo.taskID": "t1"]) == nil)
    }

    @Test("Open and Complete both require the account shown on the Watch")
    func allowed() {
        let (open, complete) = (WatchReminderResponse.open("t1"), WatchReminderResponse.complete("t1"))
        let shown = WatchPhoneAccount.account("account-a")
        #expect(complete.isAllowed(notificationAccount: "account-a", phoneAccount: shown))
        #expect(!complete.isAllowed(notificationAccount: "account-b", phoneAccount: shown))
        #expect(!complete.isAllowed(notificationAccount: nil, phoneAccount: shown), "Nothing says whose task it is")
        #expect(open.isAllowed(notificationAccount: "account-a", phoneAccount: shown))
        #expect(!open.isAllowed(notificationAccount: "account-b", phoneAccount: shown))
        #expect(!open.isAllowed(notificationAccount: nil, phoneAccount: shown))
        // Signed out, or an iPhone that does not say which account is open: nothing.
        for phone in [WatchPhoneAccount.signedOut, .unknown] {
            for account in ["account-a", nil] as [String?] {
                #expect(!open.isAllowed(notificationAccount: account, phoneAccount: phone))
                #expect(!complete.isAllowed(notificationAccount: account, phoneAccount: phone))
            }
        }
    }

    @Test("A's reminder, still on the Watch after the iPhone switched to B, completes and opens nothing in B")
    func staleReminderAfterSwitch() {
        let store = WatchTodayStore(
            outbox: .inMemory(now: clock.closure), snapshotStorage: InMemoryWatchBridgeStorage(),
            calendar: Times.calendar, now: clock.closure)
        store.receive(.snapshot(TodaySnapshot(generatedAt: Times.now, buckets: Tasks.buckets, accountKey: "account-a")))
        #expect(store.opensReminderTask(Tasks.today.id, accountKey: "account-a"))
        // B has a task with the same ID in its Today.
        clock.advance(by: 60)
        store.receive(.snapshot(TodaySnapshot(generatedAt: clock.now, buckets: Tasks.buckets, accountKey: "account-b")))
        #expect(!store.completeFromReminder(Tasks.today.id, accountKey: "account-a"))
        #expect(!store.completeFromReminder(Tasks.today.id, accountKey: nil))
        #expect(!store.opensReminderTask(Tasks.today.id, accountKey: "account-a"))
        #expect(store.queue.changes.isEmpty)
        // B's own reminder still works, and is tagged for B.
        #expect(store.completeFromReminder(Tasks.today.id, accountKey: "account-b"))
        #expect(store.queue.changes.map(\.command.accountKey) == ["account-b"])
    }
}
