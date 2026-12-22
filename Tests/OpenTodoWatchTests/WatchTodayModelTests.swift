import Foundation
import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoWatch

// The Watch Today model: what it hands the link and when, and how messages from the
// iPhone reach the observed state. The rules themselves (resend policy, state machine,
// rows) are tested on Linux in OpenTodoWatchBridgeTests.

@Suite("Watch Today model")
@MainActor
struct WatchTodayModelTests {
    let clock = TestClock()
    let outboxStorage = InMemoryWatchBridgeStorage()
    let snapshotStorage = InMemoryWatchBridgeStorage()

    /// A store on the shared storages, the way the app keeps them on disk; a second call
    /// is a restarted Watch app.
    func makeStore() -> WatchTodayStore {
        WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure),
            snapshotStorage: snapshotStorage, calendar: referenceCalendar, now: clock.closure)
    }

    /// A model that has received the fixture snapshot from the iPhone.
    func makeModel(reachable: Bool = true) -> (WatchTodayModel, RecordingLink) {
        let link = RecordingLink(isPhoneReachable: reachable)
        let model = WatchTodayModel(store: makeStore(), link: link)
        link.receive(.snapshot(fixtureSnapshot()))
        return (model, link)
    }

    @Test("Waiting for iPhone until the first snapshot; nothing to send at launch")
    func waitingForPhone() {
        let link = RecordingLink()
        let model = WatchTodayModel(store: makeStore(), link: link)
        #expect(model.content.isWaitingForPhone)
        #expect(link.deliveries.isEmpty)
        link.receive(.snapshot(fixtureSnapshot()))
        #expect(!model.content.isWaitingForPhone)
        #expect(model.snapshot == fixtureSnapshot())
        #expect(model.content.today.first?.id == plumberID)
        #expect(model.content.allRows.allSatisfy { $0.change == nil })
    }

    @Test("A stale detail or rotor action cannot edit the same ID in a new account")
    func staleTaskRoute() {
        let (model, link) = makeModel(reachable: false)
        let old = WatchTaskRoute(id: plumberID, account: model.phoneAccount)
        var next = fixtureSnapshot(at: referenceNow.addingTimeInterval(60))
        next.accountKey = "other"
        link.receive(.snapshot(next))
        #expect(model.phoneAccount == .account("other"))
        model.setCompletion(of: old, to: true)
        #expect(model.queue.changes.isEmpty)
        let current = WatchTaskRoute(id: plumberID, account: model.phoneAccount)
        model.setCompletion(of: current, to: true)
        model.setCompletion(of: old, to: false)
        #expect(model.queue.changes.map(\.command.accountKey) == ["other"])
        #expect(model.content.row(for: plumberID)?.isCompleted == true)
    }

    @Test("A tap on a row drawn before a repeating task moved on completes nothing (#10)")
    func tapOnAnEarlierOccurrence() throws {
        let (model, link) = makeModel(reachable: false)
        func show(_ due: CalendarDay, at seconds: TimeInterval) throws -> WatchTodayContent.Row {
            let date = referenceNow.addingTimeInterval(seconds)
            let item = TodaySnapshot.Item(
                id: "series", title: "Water the plants", due: .allDay(due), isOverdue: true, isRepeating: true)
            link.receive(.snapshot(TodaySnapshot(generatedAt: date, items: [item], accountKey: "fixtures")))
            return try #require(model.content.row(for: "series"))
        }
        let today = CalendarDay(referenceNow, in: referenceCalendar)
        let route = WatchTaskRoute(id: "series", account: .account("fixtures"))
        let earlier = try show(today.adding(days: -1), at: 60)
        // Another device completed it; the view has not redrawn yet.
        let next = try show(today, at: 120)
        model.setCompletion(of: route, shown: earlier, to: true)
        #expect(model.queue.changes.isEmpty)
        #expect(model.savedFeedback == 0)

        model.setCompletion(of: route, shown: next, to: true)
        #expect(model.queue.changes.map(\.command.shown) == [.init(due: today, isRepeating: true)])
        #expect(model.content.row(for: "series")?.isCompleted == true)
    }

    @Test("Every change is sent at once, together with every change not yet confirmed")
    func changesAreSentAtOnce() {
        let (model, link) = makeModel()
        model.complete(plumberID)
        #expect(model.content.row(for: plumberID)?.isCompleted == true)
        #expect(model.content.row(for: plumberID)?.change == .savedOnWatch)
        #expect(model.addFromDictation("Buy stamps"))
        let ids = model.queue.changes.map(\.id)
        #expect(ids.count == 2)
        #expect(link.sentIDs == [[ids[0]], ids])
        #expect(link.deliveries.allSatisfy { $0.needsGuaranteedDelivery })
    }

    @Test("Acks from the iPhone move the row to Sent to iPhone, then Synced")
    func acksUpdateTheRow() throws {
        let (model, link) = makeModel()
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        link.receive(.ack(.received(id)))
        #expect(model.content.row(for: plumberID)?.change == .sentToPhone)
        link.receive(.ack(.synced(id)))
        #expect(model.content.row(for: plumberID)?.change == .synced)
        #expect(model.queue.unconfirmed.isEmpty)
    }

    @Test("Out of range: the queue is handed over again when the iPhone comes back")
    func resendWhenReachable() throws {
        let (model, link) = makeModel(reachable: false)
        #expect(!model.isPhoneReachable)
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        #expect(link.sentIDs == [[id]])
        link.setPhoneReachable(true)
        #expect(model.isPhoneReachable)
        #expect(link.sentIDs == [[id], [id]])
        // Once the iPhone confirmed it, coming back into range sends nothing new.
        link.receive(.ack(.received(id)))
        link.setPhoneReachable(false)
        link.setPhoneReachable(true)
        #expect(link.deliveries.count == 2)
    }

    @Test("A change still queued when the app stopped is sent again at the next launch")
    func restoredQueueIsSentAtLaunch() throws {
        let (model, _) = makeModel(reachable: false)
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)

        let link = RecordingLink()
        let restarted = WatchTodayModel(store: makeStore(), link: link)
        #expect(link.sentIDs == [[id]])
        #expect(restarted.content.row(for: plumberID)?.change == .savedOnWatch)
        #expect(restarted.content.row(for: plumberID)?.isCompleted == true)
    }

    @Test("Refresh resends only when the retry is due, and says how long to sleep")
    func refreshFollowsTheResendPolicy() throws {
        let (model, link) = makeModel()
        #expect(model.refresh() == 60)
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        #expect(model.refresh() == WatchResendPolicy.standard.firstRetry)
        #expect(link.deliveries.count == 1)
        clock.advance(by: WatchResendPolicy.standard.firstRetry + 1)
        let wait = model.refresh()
        #expect(link.sentIDs == [[id], [id]])
        #expect(wait >= 1 && wait <= 60)
    }

    @Test("Undo after completing: the row is open again, both changes are queued")
    func undoAfterComplete() {
        let (model, link) = makeModel()
        model.complete(plumberID)
        model.uncomplete(plumberID)
        #expect(model.content.row(for: plumberID)?.isCompleted == false)
        #expect(model.queue.changes.count == 2)
        #expect(link.deliveries.count == 2)
    }

    @Test("Offline completion and reopening each announce the saved local change once")
    func completionAnnouncements() throws {
        let link = RecordingLink(isPhoneReachable: false)
        var announcements: [ActionAnnouncement] = []
        let model = WatchTodayModel(store: makeStore(), link: link) { announcements.append($0) }
        link.receive(.snapshot(fixtureSnapshot()))
        let title = try #require(model.content.row(for: plumberID)?.item.title)

        model.complete(plumberID)
        model.complete(plumberID)
        model.uncomplete(plumberID)
        model.uncomplete(plumberID)

        let locale = TaskActionFeedback.appLocale
        #expect(announcements == [
            TaskActionFeedback.watchCompletion(title: title, isCompleted: true, isPersisted: true, locale: locale),
            TaskActionFeedback.watchCompletion(title: title, isCompleted: false, isPersisted: true, locale: locale),
        ])
        #expect(model.queue.changes.count == 2)
    }

    @Test("An unwritable offline queue announces failure without claiming it was saved")
    func queueSaveFailureAnnouncement() throws {
        let link = RecordingLink(isPhoneReachable: false)
        var announcements: [ActionAnnouncement] = []
        let model = WatchTodayModel(store: makeStore(), link: link) { announcements.append($0) }
        link.receive(.snapshot(fixtureSnapshot()))
        let title = try #require(model.content.row(for: plumberID)?.item.title)
        outboxStorage.setSaveFailure(CocoaError(.fileWriteUnknown))

        model.complete(plumberID)

        #expect(announcements == [TaskActionFeedback.watchCompletion(
            title: title, isCompleted: true, isPersisted: false, locale: TaskActionFeedback.appLocale)])
    }

    @Test("A dictated task that cannot be saved: not sent, no success, the failure said; a retry is one task (audit 3)")
    func captureNotSaved() throws {
        let link = RecordingLink()
        var announcements: [ActionAnnouncement] = []
        let model = WatchTodayModel(store: makeStore(), link: link) { announcements.append($0) }
        link.receive(.snapshot(fixtureSnapshot()))
        outboxStorage.setSaveFailure(CocoaError(.fileWriteUnknown))

        #expect(model.capture(WatchDictation(line: "Buy stamps"), startedFor: model.phoneAccount) == .notSaved)
        #expect(link.deliveries.isEmpty, "Nothing sent while it could be lost")
        #expect(model.savedFeedback == 0, "No success haptic")
        #expect(model.failureFeedback == 1)
        #expect(announcements == [WatchTodayModel.notSavedAnnouncement])
        #expect(announcements.first?.speechPriority == .high)
        #expect(model.content.addedToInbox.isEmpty)

        outboxStorage.setSaveFailure(nil)
        #expect(model.capture(WatchDictation(line: "Buy stamps"), startedFor: model.phoneAccount) == nil)
        #expect(model.savedFeedback == 1)
        let id = try #require(link.deliveries.first?.commands.first?.id)
        #expect(link.sentIDs == [[id]])
        #expect(model.content.addedToInbox.map(\.item.title) == ["Buy stamps"])

        let relaunched = RecordingLink()
        let restarted = WatchTodayModel(store: makeStore(), link: relaunched)
        #expect(restarted.content.addedToInbox.map(\.item.title) == ["Buy stamps"])
        #expect(relaunched.sentIDs == [[id]], "Sent again under the same ID, once")
    }

    @Test("Offline before the first snapshot, the write fails: listed only once a retry saves it (audit 3)")
    func captureNotSavedBeforeFirstSnapshot() {
        let link = RecordingLink(isPhoneReachable: false)
        let model = WatchTodayModel(store: makeStore(), link: link) { _ in }
        outboxStorage.setSaveFailure(CocoaError(.fileWriteUnknown))
        #expect(!model.addFromDictation("Buy stamps"))
        #expect(model.content.unassigned.isEmpty)
        #expect(model.savedFeedback == 0)
        outboxStorage.setSaveFailure(nil)
        #expect(model.addFromDictation("Buy stamps"))
        #expect(model.content.unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(model.savedFeedback == 1)
        #expect(link.deliveries.isEmpty, "For no account: never sent unasked")
    }

    @Test("Dictation is trimmed; a blank title is refused and nothing is sent")
    func dictationTrimsAndRejectsBlank() {
        let (model, link) = makeModel()
        #expect(!model.addFromDictation("   \n"))
        #expect(link.deliveries.isEmpty)
        #expect(model.addFromDictation("  Buy stamps \n"))
        #expect(model.content.addedToInbox.map(\.item.title) == ["Buy stamps"])
        #expect(model.content.addedToInbox.first?.change == .savedOnWatch)
        #expect(link.deliveries.count == 1)
    }

    @Test("Feedback follows accepted local actions and new failures, including a refusal after capture")
    func feedbackEvents() throws {
        let (model, link) = makeModel()
        #expect(!model.addFromDictation(" "))
        #expect(model.savedFeedback == 0)
        model.complete(plumberID)
        #expect(model.savedFeedback == 1)
        #expect(model.addFromDictation("Buy stamps"))
        #expect(model.savedFeedback == 2)
        let id = try #require(model.queue.changes.last?.id)
        link.receive(.ack(.received(id)))
        #expect(model.failureFeedback == 0)
        link.receive(.ack(.failed(id, .offline)))
        link.receive(.ack(.failed(id, .offline)))
        #expect(model.failureFeedback == 1)
        link.receive(.ack(.rejected(id, reason: "invalid")))
        link.receive(.ack(.rejected(id, reason: "invalid")))
        link.receive(.ack(.synced(id)))
        #expect(model.failureFeedback == 2)
        #expect(model.savedFeedback == 2)
    }

    @Test("An older snapshot (a delayed delivery) is ignored, a newer one replaces Today")
    func olderSnapshotIgnored() {
        let (model, link) = makeModel()
        link.receive(.snapshot(TodaySnapshot(generatedAt: referenceNow.addingTimeInterval(-60), items: [])))
        #expect(!model.content.isTodayEmpty)
        link.receive(.snapshot(TodaySnapshot(generatedAt: referenceNow.addingTimeInterval(60), items: [])))
        #expect(model.content.isTodayEmpty)
        #expect(model.content.updatedAt == referenceNow.addingTimeInterval(60))
    }

    @Test("A message of another schema version asks for the update and keeps Today")
    func updateNotice() {
        let (model, link) = makeModel()
        #expect(model.updateNotice == nil)
        link.receive(.incompatible(peerVersion: WatchSchema.version + 1))
        #expect(model.updateNotice == .updateWatch)
        #expect(!model.content.isTodayEmpty)
        link.receive(.snapshot(fixtureSnapshot(at: referenceNow.addingTimeInterval(60))))
        #expect(model.updateNotice == nil)
    }

    @Test("Out of range, an overdue status query does not wake the app every second")
    func noWakeLoopWhileUnreachable() throws {
        let (model, link) = makeModel()
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        link.receive(.ack(.received(id)))
        link.setPhoneReachable(false)
        clock.advance(by: WatchResendPolicy.standard.statusQueryInterval + 1)
        #expect(model.refresh() == 60)
    }

    @Test("An old snapshot is asked for once the iPhone is reachable, and not at every wake-up")
    func requestsSnapshot() {
        let (model, link) = makeModel(reachable: false)
        clock.advance(by: 31 * 60)
        model.refresh()
        #expect(link.snapshotRequests.isEmpty)
        link.setPhoneReachable(true)
        model.refresh()
        #expect(link.snapshotRequests.count == 1)
    }

    @Test("Dictated before an account was known: sent only after the user adds it, or deleted")
    func unassigned() throws {
        let link = RecordingLink()
        let model = WatchTodayModel(store: makeStore(), link: link)
        #expect(model.addFromDictation("Buy stamps"))
        #expect(model.addFromDictation("Call the plumber"))
        link.receive(.snapshot(fixtureSnapshot()))
        #expect(link.deliveries.isEmpty)
        model.deleteUnassigned(try #require(model.content.unassigned.first?.unassignedCommandID))
        #expect(model.content.unassigned.map(\.item.title) == ["Call the plumber"])
        model.assign(try #require(model.content.assignmentOffer))
        #expect(link.sentIDs == [model.queue.changes.map(\.id)])
        #expect(model.content.unassigned.isEmpty)
    }

    @Test("Signed out on the iPhone while the user dictated: the task is kept on the Watch, not lost (audit G-12)")
    func captureAcrossSignOut() {
        let (model, link) = makeModel()
        let account = model.phoneAccount
        link.receive(.snapshot(.signedOut(at: referenceNow.addingTimeInterval(60))))
        #expect(model.capture(WatchDictation(line: "Buy stamps"), startedFor: account) == nil)
        #expect(model.content.unassigned.map(\.item.title) == ["Buy stamps"])
        #expect(link.deliveries.isEmpty, "Never sent unasked")
    }

    @Test("Signed out on the iPhone from the start: a capture says why it was not added")
    func captureRefused() {
        let (model, link) = makeModel()
        link.receive(.snapshot(.signedOut(at: referenceNow.addingTimeInterval(60))))
        #expect(model.capture(WatchDictation(line: "Buy stamps"), startedFor: model.phoneAccount) == .signedOut)
        #expect(link.deliveries.isEmpty)
    }

    @Test("Another account is open meanwhile: a change waits, and goes out as soon as its own account is back")
    func changeWaitsForItsAccount() throws {
        let (model, link) = makeModel(reachable: false)
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        #expect(link.sentIDs == [[id]])

        var other = fixtureSnapshot(at: referenceNow.addingTimeInterval(60))
        other.accountKey = "other"
        other.setEnrolledAccounts(["fixtures", "other"])
        link.receive(.snapshot(other))
        #expect(model.content.row(for: plumberID)?.isCompleted == false, "The other account's task")
        #expect(model.content.discarded == nil)
        #expect(link.sentIDs == [[id]])

        var withheld = TodaySnapshot.withheld(at: referenceNow.addingTimeInterval(120), accountKey: "fixtures")
        withheld.setEnrolledAccounts(["fixtures", "other"])
        link.receive(.snapshot(withheld))
        #expect(link.sentIDs == [[id]], "The iPhone would not take it in yet")

        var back = fixtureSnapshot(at: referenceNow.addingTimeInterval(180))
        back.setEnrolledAccounts(["fixtures", "other"])
        link.receive(.snapshot(back))
        #expect(link.sentIDs == [[id], [id]])
        #expect(model.content.row(for: plumberID)?.isCompleted == true)
    }

    @Test("At midnight the list re-buckets without new data")
    func dayTurns() {
        let (model, _) = makeModel()
        #expect(model.day == CalendarDay(year: 2026, month: 3, day: 11))
        #expect(model.content.today.contains { $0.id == plumberID })
        // 11:00 → 01:00 the next day.
        clock.advance(by: 14 * 3_600)
        model.refresh()
        #expect(model.day == CalendarDay(year: 2026, month: 3, day: 12))
        #expect(model.content.overdue.first { $0.id == plumberID }?.due == .overdue(days: 1))
    }
}
