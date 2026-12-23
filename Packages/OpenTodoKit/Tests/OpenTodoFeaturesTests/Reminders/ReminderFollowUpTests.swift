import Foundation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoFeatures

private let owner = AccountID(rawValue: "account-a")
private let other = AccountID(rawValue: "account-b")

/// The day of ``reminderNow`` in the test's calendar.
private let today = CalendarDay(reminderNow, in: .current)

/// A notification of `task`'s reminder "r" that fired a minute ago, scheduled for `account`.
private func notification(task: String = "series", account: AccountID? = owner) -> ReminderNotificationRequest {
    ReminderNotificationRequest(
        reminderID: "r", taskID: TaskID(task), fireAt: reminderNow.adding(minutes: -1), title: nil,
        accountID: account)
}

private func complete(_ request: ReminderNotificationRequest) -> ReminderNotificationResponse {
    ReminderNotificationResponse(identifier: request.identifier, action: .complete, request: request)
}

/// "Water the herbs", due today and repeating daily (the server's next date tomorrow), with
/// the relative reminder "r" at `fireAt`; "t" is a plain task.
@MainActor
private func seriesRepository(reminderAt fireAt: Date, title: String = "Water the herbs") async -> FixtureRepository {
    var series = reminderTask("series", title: title)
    series.serverFacts.recurrence = "every day"
    series.due = .allDay(today)
    let repository = FixtureRepository(
        tasks: [series, reminderTask("t")],
        reminders: [timeReminder("r", task: "series", kind: .relative, fireAt: fireAt, offset: 0)],
        now: { reminderNow })
    await repository.setOccurrenceDates([today.adding(days: 1)], of: "series")
    return repository
}

@MainActor
private func makeHandler(
    _ repository: (any Repository)?, account: AccountID? = owner, followUps: FakeFollowUpPoster,
    showsTitles: Bool = false
) -> ReminderResponseHandler {
    let handler = ReminderResponseHandler(
        center: FakeNotificationCenter(), followUps: followUps, showsTitles: { showsTitles }, now: { reminderNow })
    handler.follow(repository, account: account)
    return handler
}

/// What Done or Complete that wrote nothing tells the user (issue #239).
@Suite("Reminder follow-ups: which outcome gets one")
struct ReminderFollowUpDecisionTests {
    private var series: TaskItem {
        var task = reminderTask("series", title: "Water the herbs")
        task.serverFacts.recurrence = "every day"
        task.due = .allDay(today)
        return task
    }

    @Test("Complete on a time reminder: only needs-a-connection and moved-on get a follow-up")
    func timeReminderOutcomes() {
        let expected: [ReminderResponseOutcome: ReminderFollowUpRequest.Reason?] = [
            .ignored(.needsConnection): .needsConnection,
            .ignored(.occurrenceMoved): .occurrenceMoved,
            .ignored(.notReminder): nil,
            .ignored(.signedOut): nil,
            // The handler posts that one itself: nothing of the task may be read for it.
            .ignored(.accountLocked): nil,
            .ignored(.otherAccount): nil,
            .ignored(.taskGone): nil,
            .ignored(.cannotComplete): nil,
            .ignored(.notStored): nil,
            .completed("series"): nil,
            .alreadyCompleted("series"): nil,
            .opened("series"): nil,
        ]
        for (outcome, reason) in expected {
            let followUp = ReminderFollowUpRequest(after: outcome, task: series, showsTitles: false, account: owner)
            #expect(followUp?.reason == reason, "\(outcome)")
            if let followUp {
                #expect(followUp.taskID == "series")
                #expect(followUp.accountID == owner)
            }
        }
        // Without the task there is nothing to name or open.
        #expect(
            ReminderFollowUpRequest(after: .ignored(.needsConnection), task: nil, showsTitles: true, account: owner)
                == nil)
    }

    @Test("Done on a location notification: only needs-a-connection and moved-on get a follow-up")
    func locationOutcomes() {
        let expected: [LocationReminderActionOutcome: ReminderFollowUpRequest.Reason?] = [
            .needsConnection: .needsConnection,
            .occurrenceMoved: .occurrenceMoved,
            .completed: nil,
            .dismissed: nil,
            .unchanged: nil,
            .notFound: nil,
            .repeats: nil,
            .notStored: nil,
        ]
        for (outcome, reason) in expected {
            let followUp = ReminderFollowUpRequest(after: outcome, task: series, showsTitles: false)
            #expect(followUp?.reason == reason, "\(outcome)")
            #expect(followUp?.accountID == nil, "a location notification names no account")
        }
        #expect(
            ReminderFollowUpRequest(after: LocationReminderActionOutcome.needsConnection, task: nil, showsTitles: true)
                == nil)
    }

    @Test("The title only with Show task titles on and a plaintext title; otherwise the generic text")
    func titles() {
        var encrypted = series
        encrypted.title = "enc:v1:QUJD"
        let cases: [(TaskItem, Bool, String?)] = [
            (series, true, "Water the herbs"),
            (series, false, nil),
            (encrypted, true, nil),
            (encrypted, false, nil),
        ]
        for (task, showsTitles, title) in cases {
            #expect(
                ReminderFollowUpRequest(
                    after: .ignored(.occurrenceMoved), task: task, showsTitles: showsTitles, account: owner)?.title
                    == title)
            #expect(
                ReminderFollowUpRequest(
                    after: LocationReminderActionOutcome.needsConnection, task: task, showsTitles: showsTitles)?.title
                    == title)
        }
    }

    @Test("One follow-up per task, with Open alone, never mistaken for a reminder or location notification")
    func identity() throws {
        let followUp = ReminderFollowUpRequest(
            reason: .needsConnection, taskID: "series", title: "Water the herbs", accountID: owner)
        #expect(followUp.identifier == "opentodo.followup.a1/YWNjb3VudC1h.series")
        #expect(ReminderFollowUpRequest.isFollowUpIdentifier(followUp.identifier))
        #expect(!ReminderNotificationRequest.isReminderIdentifier(followUp.identifier))
        #expect(!LocationNotificationRequest.isLocationIdentifier(followUp.identifier))
        #expect(!followUp.identifier.hasPrefix(WatchReminderResponse.identifierPrefix))
        #expect(!ReminderFollowUpRequest.isFollowUpIdentifier(notification().identifier))
        // The other reason for the same task replaces it.
        var moved = followUp
        moved.reason = .occurrenceMoved
        #expect(moved.identifier == followUp.identifier)
        #expect(followUp.category == .openOnly)
        #expect(followUp.category.actions == [.open])

        // The user info names the task and the account, not the title.
        #expect(!followUp.userInfo.values.contains("Water the herbs"))
        let target = try #require(ReminderFollowUpRequest.target(fromUserInfo: followUp.userInfo))
        #expect(target.taskID == "series")
        #expect(target.accountID == owner)
        let location = ReminderFollowUpRequest(reason: .occurrenceMoved, taskID: "series", title: nil)
        #expect(ReminderFollowUpRequest.target(fromUserInfo: location.userInfo)?.accountID == nil)
        // A reminder's user info is not a follow-up's.
        #expect(ReminderFollowUpRequest.target(fromUserInfo: notification().userInfo) == nil)

        #expect(ReminderFollowUpRequest.opensTask(actionIdentifier: "", isDefaultAction: true))
        #expect(
            ReminderFollowUpRequest.opensTask(
                actionIdentifier: ReminderNotificationAction.open.rawValue, isDefaultAction: false))
        #expect(!ReminderFollowUpRequest.opensTask(actionIdentifier: "dismiss", isDefaultAction: false))
    }
}

@Suite("Reminder follow-ups on the Watch")
struct ReminderFollowUpWatchTests {
    @Test("The Watch reads the follow-up the iPhone posts: a tap or Open shows the task (issue #248)")
    func watchOpensTheTask() {
        #expect(WatchReminderResponse.followUpIdentifierPrefix == ReminderFollowUpRequest.identifierPrefix)
        #expect(ReminderFollowUpRequest.UserInfoKey.taskID == WatchReminderResponse.taskIDKey)
        for reason in ReminderFollowUpRequest.Reason.allCases {
            for account in [owner, nil] {
                let followUp = ReminderFollowUpRequest(
                    reason: reason, taskID: "series", title: "Water the herbs", accountID: account)
                #expect(WatchReminderResponse.Kind(identifier: followUp.identifier) == .followUp)
                #expect(
                    WatchReminderResponse(
                        identifier: followUp.identifier, actionIdentifier: "", isDefaultAction: true,
                        userInfo: followUp.userInfo) == .open("series"))
                // Every button of its category: Open alone, which shows the task.
                for action in followUp.category.actions {
                    #expect(
                        WatchReminderResponse(
                            identifier: followUp.identifier, actionIdentifier: action.rawValue,
                            isDefaultAction: false, userInfo: followUp.userInfo) == .open("series"))
                }
            }
        }
    }
}

@Suite("Reminder follow-ups: posting and opening")
@MainActor
struct ReminderFollowUpHandlerTests {
    @Test("Complete on a repeating task offline writes nothing and posts a follow-up; online it completes")
    func needsConnection() async {
        let request = notification()
        let repository = await seriesRepository(reminderAt: request.fireAt)
        let followUps = FakeFollowUpPoster()
        let handler = makeHandler(repository, followUps: followUps, showsTitles: true)

        await repository.setOffline(true)
        #expect(await handler.handle(complete(request)) == .ignored(.needsConnection))
        #expect(await repository.task("series")?.due == .allDay(today))
        #expect(await repository.pendingCommands().isEmpty, "nothing queued: the client never plans the next date")
        #expect(
            followUps.posted == [
                ReminderFollowUpRequest(
                    reason: .needsConnection, taskID: "series", title: "Water the herbs", accountID: owner)
            ])

        // Online again: the same notification completes the occurrence, and nothing more is posted.
        await repository.setOffline(false)
        #expect(await handler.handle(complete(request)) == .completed("series"))
        #expect(followUps.posted.count == 1)
    }

    @Test("Complete for an occurrence that moved on posts a follow-up, generic without titles")
    func occurrenceMoved() async {
        let request = notification()
        let repository = await seriesRepository(reminderAt: request.fireAt.adding(days: 1))
        let followUps = FakeFollowUpPoster()
        let handler = makeHandler(repository, followUps: followUps)

        #expect(await handler.handle(complete(request)) == .ignored(.occurrenceMoved))
        #expect(
            followUps.posted == [
                ReminderFollowUpRequest(reason: .occurrenceMoved, taskID: "series", title: nil, accountID: owner)
            ])
    }

    @Test("A task that is not repeating and cannot be stored posts nothing; nor does a completion or Open")
    func noFollowUp() async {
        let request = notification()
        let repository = await seriesRepository(reminderAt: request.fireAt)
        let followUps = FakeFollowUpPoster()
        let handler = makeHandler(repository, followUps: followUps)

        #expect(await handler.handle(complete(request)) == .completed("series"))
        let open = ReminderNotificationResponse(identifier: request.identifier, action: .open, request: request)
        #expect(await handler.handle(open) == .opened("series"))
        await repository.setFailure(.throwing(.offline))
        #expect(await handler.handle(complete(notification(task: "t"))) == .ignored(.notStored))
        #expect(await handler.handle(complete(notification(task: "gone"))) == .ignored(.taskGone))
        #expect(await handler.handle(complete(notification(account: other))) == .ignored(.otherAccount))
        #expect(followUps.posted.isEmpty)
    }

    @Test("Tapping a follow-up, or its Open, opens the task of the open account only")
    func openFollowUp() async {
        let repository = await seriesRepository(reminderAt: reminderNow)
        let followUps = FakeFollowUpPoster()
        let handler = makeHandler(repository, followUps: followUps)
        let followUp = ReminderFollowUpRequest(reason: .needsConnection, taskID: "series", title: nil, accountID: owner)

        #expect(
            await handler.openFollowUp(
                identifier: followUp.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: followUp.userInfo)
            )
                == .opened("series"))
        #expect(handler.router.take(for: .account(owner)) == "series")
        // A legacy location follow-up cannot safely identify its owner.
        let location = ReminderFollowUpRequest(reason: .occurrenceMoved, taskID: "series", title: nil)
        #expect(
            await handler.openFollowUp(
                identifier: location.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: location.userInfo)
            )
                == .ignored(.otherAccount))
        #expect(handler.router.pending == nil)
        // Another account's, a reminder's identifier, or unreadable: nothing opens.
        var others = followUp
        others.accountID = other
        #expect(
            await handler.openFollowUp(
                identifier: others.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: others.userInfo))
                == .ignored(.otherAccount))
        #expect(
            await handler.openFollowUp(
                identifier: notification().identifier,
                target: ReminderFollowUpRequest.target(fromUserInfo: followUp.userInfo))
                == .ignored(.notReminder))
        #expect(
            await handler.openFollowUp(
                identifier: followUp.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: [:]))
                == .ignored(.notReminder))
        #expect(handler.router.pendingTaskID == nil)

        let signedOut = makeHandler(nil, account: nil, followUps: followUps)
        #expect(
            await signedOut.openFollowUp(
                identifier: followUp.identifier, target: ReminderFollowUpRequest.target(fromUserInfo: followUp.userInfo)
            )
                == .ignored(.signedOut))
    }

    @Test("Another account, or sign-out, removes the delivered follow-ups; the launch and the same account don't")
    func accountChangeRemovesFollowUps() async {
        let repository = await seriesRepository(reminderAt: reminderNow)
        let followUps = FakeFollowUpPoster()
        let handler = makeHandler(repository, followUps: followUps)
        let followUp = ReminderFollowUpRequest(reason: .needsConnection, taskID: "series", title: nil, accountID: owner)

        await handler.postFollowUp(followUp, for: owner)
        #expect(followUps.removals == 0, "the first follow at launch removes nothing")
        handler.follow(repository, account: owner)
        await handler.postFollowUp(nil)
        await handler.postFollowUp(followUp, for: owner)
        #expect(followUps.removals == 0)
        #expect(followUps.posted.count == 2)

        handler.follow(nil, account: nil)
        // Signed out: nothing is posted, and the removal has run before.
        await handler.postFollowUp(followUp)
        #expect(followUps.removals == 1)
        #expect(followUps.posted.count == 2)

        handler.follow(FixtureRepository(), account: other)
        await handler.postFollowUp(followUp, for: owner)
        #expect(followUps.removals == 2)
        #expect(followUps.posted.count == 2, "the previous account's follow-up is not posted for another account")
        await handler.postFollowUp(followUp)
        #expect(followUps.posted.count == 2, "Omitting the argument cannot override the payload's owner")
        var current = followUp
        current.accountID = other
        await handler.postFollowUp(current)
        #expect(followUps.posted.last == current)
    }
}
