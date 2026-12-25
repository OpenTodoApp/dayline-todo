import Foundation
import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI
import Testing
@testable import OpenTodoWatch

// Issue #81: an encrypted account on the Watch, as the app connects it: the tasks come from the
// iPhone while the app is in front, a change counts once the iPhone confirmed it, and nothing is
// handed to the queued channel. The rules are tested in OpenTodoWatchBridgeTests.

@Suite("Watch Today model: an encrypted account (issue #81)")
@MainActor
struct WatchProtectedModelTests {
    @MainActor
    private final class Spoken {
        var announcements: [ActionAnnouncement] = []
    }

    private let clock = TestClock()
    private let outboxStorage = InMemoryWatchBridgeStorage()
    private let snapshotStorage = InMemoryWatchBridgeStorage()
    private let spoken = Spoken()

    private func makeModel() -> (WatchTodayModel, RecordingLink) {
        let link = RecordingLink()
        let store = WatchTodayStore(
            outbox: WatchCommandOutbox(storage: outboxStorage, now: clock.closure), snapshotStorage: snapshotStorage,
            calendar: referenceCalendar, now: clock.closure)
        let spoken = self.spoken
        let model = WatchTodayModel(
            store: store, link: link,
            protectedStore: ProtectedWatchStore(calendar: referenceCalendar, now: clock.closure),
            announce: { spoken.announcements.append($0) })
        return (model, link)
    }

    /// The iPhone says that its open account is encrypted.
    private func encrypt(_ link: RecordingLink, account: String = "fixtures") {
        clock.advance(by: 60)
        var snapshot = TodaySnapshot.withheld(at: clock.now, accountKey: account)
        snapshot.setProtected(true)
        link.receive(.snapshot(snapshot))
    }

    /// The iPhone answers with the fixture account's Today, and `outcome` to a change.
    private func serve(_ link: RecordingLink, _ outcome: ProtectedWatchReply.Outcome = .stored) {
        link.answer = { request in
            ProtectedWatchReply(
                request, content: .init(sessionID: "s1", validFor: 60, snapshot: fixtureSnapshot()),
                outcome: request.command == nil ? nil : outcome)
        }
    }

    /// A model that shows the encrypted account's tasks.
    private func makeOpenModel() async -> (WatchTodayModel, RecordingLink) {
        let (model, link) = makeModel()
        serve(link)
        encrypt(link)
        model.sceneChanged(to: .active)
        await waitUntil { model.protected.state == .open }
        return (model, link)
    }

    private var saved: String {
        [outboxStorage.data, snapshotStorage.data].compactMap { $0 }
            .map { String(decoding: $0, as: UTF8.self) }.joined()
    }

    @Test("Asks once the app is in front; the tasks are in memory only")
    func shows() async throws {
        let (model, link) = makeModel()
        serve(link)
        encrypt(link)
        #expect(model.content.isPhoneWithheld)
        #expect(link.asked.isEmpty)
        model.sceneChanged(to: .active)
        await waitUntil { model.protected.state == .open }
        let row = try #require(model.content.row(for: plumberID))
        #expect(!model.content.isPhoneWithheld)
        #expect(model.acceptsChanges)
        #expect(link.asked.map(\.accountKey) == ["fixtures"])
        #expect(model.snapshot.items.isEmpty, "What the complications and the file get")
        #expect(!saved.contains(row.item.title))
        #expect(link.deliveries.isEmpty)
    }

    @Test("Wrist down: nothing drawn, back at once; in the background the tasks are gone")
    func scenes() async {
        let (model, _) = await makeOpenModel()
        model.sceneChanged(to: .inactive)
        #expect(model.content.allRows.isEmpty)
        #expect(model.protected.hidesTasks)
        #expect(model.protected.state == .open)
        model.sceneChanged(to: .active)
        #expect(model.content.row(for: plumberID) != nil)
        model.sceneChanged(to: .background)
        #expect(model.content.allRows.isEmpty)
        #expect(model.protected.state == .asking)
        #expect(model.routeLists == nil)
    }

    @Test("Locked, out of reach, or another account: cleared at once")
    func clears() async {
        let (locked, lockedLink) = await makeOpenModel()
        lockedLink.noticeHandler?(ProtectedWatchNotice(accountKey: "fixtures", event: .ended))
        #expect(locked.content.allRows.isEmpty)
        #expect(locked.protected.state == .unavailable(.locked))
        #expect(!locked.acceptsChanges)

        let (distant, distantLink) = await makeOpenModel()
        distantLink.setPhoneReachable(false)
        #expect(distant.content.allRows.isEmpty)
        #expect(distant.protected.state == .unavailable(.phoneNotReachable))

        let (switched, switchedLink) = await makeOpenModel()
        switchedLink.answer = { ProtectedWatchReply($0, refusal: .locked) }
        encrypt(switchedLink, account: "other")
        #expect(switched.phoneAccount == .account("other"))
        #expect(switched.content.allRows.isEmpty)
    }

    @Test("A completion counts, and is spoken, once the iPhone stored it")
    func complete() async {
        let (model, link) = await makeOpenModel()
        model.complete(plumberID)
        #expect(model.savedFeedback == 0)
        await waitUntil { model.savedFeedback == 1 }
        #expect(model.savedFeedback == 1)
        #expect(link.asked.last?.command?.kind == .complete)
        #expect(link.asked.last?.sessionID == "s1")
        #expect(spoken.announcements.count == 1)
        #expect(model.queue.changes.isEmpty)
        #expect(link.deliveries.isEmpty)
    }

    /// The iPhone answers with one project whose one task is completed until it is reopened.
    private func serveProject(_ link: RecordingLink) {
        link.answer = { request in
            let isOpen = request.command?.kind == .uncomplete
            let task = TodaySnapshot.Item(
                TaskItem(
                    id: "glaze", title: "Glaze the bowls", completedAt: isOpen ? nil : referenceNow,
                    projectID: "pottery", createdAt: referenceNow),
                isOverdue: false)
            var snapshot = fixtureSnapshot()
            snapshot.setLists(
                WatchLists(
                    tasks: [task],
                    lists: [
                        WatchLists.List(
                            id: .project("pottery"), name: "Pottery", groups: [WatchLists.Group(taskIDs: [task.id])],
                            openCount: isOpen ? 1 : 0)
                    ]))
            return ProtectedWatchReply(
                request, content: .init(sessionID: "s1", validFor: 60, snapshot: snapshot),
                outcome: request.command == nil ? nil : .stored)
        }
    }

    private func makeProjectModel() async -> (WatchTodayModel, RecordingLink) {
        let (model, link) = makeModel()
        serveProject(link)
        encrypt(link)
        model.sceneChanged(to: .active)
        await waitUntil { model.protected.state == .open }
        return (model, link)
    }

    @Test("A project: not drawn with the wrist down, its screens close with the lock, nothing saved")
    func project() async throws {
        let (model, link) = await makeProjectModel()
        let lists = try #require(model.lists)
        #expect(lists.list(.project("pottery"))?.name == "Pottery")
        let scope = WatchListScope(account: model.phoneAccount, lists: lists)
        let path: [WatchRoute] = [.lists(scope), .list(.project("pottery"), scope)]
        func openPath() -> [WatchRoute] {
            WatchRoute.valid(path, account: model.phoneAccount, lists: model.routeLists)
        }
        #expect(openPath() == path)
        model.sceneChanged(to: .inactive)
        #expect(model.lists == nil)
        #expect(openPath() == path, "There again when the wrist is raised")
        model.sceneChanged(to: .active)
        #expect(model.lists != nil)

        link.noticeHandler?(ProtectedWatchNotice(accountKey: "fixtures", event: .ended))
        #expect(model.lists == nil)
        #expect(openPath().isEmpty)
        #expect(model.snapshot.lists == nil, "What the complications and the file get")
        #expect(!saved.contains("Pottery"))
        #expect(!saved.contains("Glaze"))
        #expect(link.deliveries.isEmpty)
    }

    @Test("Mark as not done from a project: spoken once the iPhone stored it, never queued")
    func reopenFromAProject() async throws {
        let (model, link) = await makeProjectModel()
        let route = WatchTaskRoute(id: "glaze", account: model.phoneAccount, list: .project("pottery"))
        #expect(model.row(for: route)?.isCompleted == true)
        model.setCompletion(of: route, to: false)
        #expect(spoken.announcements.isEmpty)
        await waitUntil { !spoken.announcements.isEmpty }
        #expect(spoken.announcements.count == 1)
        #expect(model.row(for: route)?.isCompleted == false)
        #expect(model.row(for: route)?.change == nil)
        #expect(link.asked.last?.command?.kind == .uncomplete)
        #expect(link.asked.last?.sessionID == "s1")
        #expect(model.queue.changes.isEmpty)
        #expect(link.deliveries.isEmpty)
    }

    @Test("Another task has an earlier one's ID: a change takes the mark of its row along")
    func namesake() async {
        for (isCompleted, mark) in [(false, "n1"), (true, "n1"), (false, nil), (true, nil)] {
            let (model, link) = makeModel()
            link.answer = { request in
                let task = TaskItem(
                    id: "glaze", title: "Glaze the bowls", completedAt: isCompleted ? referenceNow : nil,
                    projectID: "pottery", createdAt: referenceNow)
                var snapshot = fixtureSnapshot()
                snapshot.setLists(
                    WatchLists(
                        tasks: [TodaySnapshot.Item(task, isOverdue: false)],
                        lists: [
                            WatchLists.List(
                                id: .project("pottery"), name: "Pottery",
                                groups: [WatchLists.Group(taskIDs: [task.id])], openCount: isCompleted ? 0 : 1)
                        ]))
                if let mark { snapshot.setNamesakes([task.id: TaskNamesake(mark: mark, task: task)]) }
                return ProtectedWatchReply(
                    request, content: .init(sessionID: "s1", validFor: 60, snapshot: snapshot),
                    outcome: request.command == nil ? nil : .stored)
            }
            encrypt(link)
            model.sceneChanged(to: .active)
            await waitUntil { model.protected.state == .open }
            let route = WatchTaskRoute(id: "glaze", account: model.phoneAccount, list: .project("pottery"))
            model.setCompletion(of: route, to: !isCompleted)
            await waitUntil { link.asked.last?.command != nil }
            #expect(link.asked.last?.command?.kind == (isCompleted ? .uncomplete : .complete))
            #expect(link.asked.last?.command?.namesake == mark)
            #expect(link.deliveries.isEmpty)
        }
    }

    @Test("Refused, or not confirmed: said so, and the task is open again")
    func failedChanges() async {
        for (outcome, failure) in [
            (ProtectedWatchReply.Outcome.refused, WatchProtectedModel.Failure.refused), (.notStored, .notSent),
        ] {
            let (model, link) = await makeOpenModel()
            serve(link, outcome)
            model.complete(plumberID)
            await waitUntil { model.protected.failure != nil }
            #expect(model.protected.failure == failure)
            #expect(model.failureFeedback == 1)
            #expect(model.savedFeedback == 0)
            #expect(model.content.row(for: plumberID)?.isCompleted == false)
            #expect(model.queue.changes.isEmpty)
        }
        #expect(spoken.announcements.isEmpty)
    }

    @Test("A dictated task: not confirmed, the words are kept nowhere; tried again, it is the same task")
    func capture() async {
        let (model, link) = await makeOpenModel()
        let tasks = link.answer
        link.answer = { request in
            guard request.command == nil else { return nil }
            return await tasks(request)
        }
        let account = model.phoneAccount
        let words = model.dictation("Buy stamps")
        #expect(await model.captureProtected(words, startedFor: account) == .notSent)
        #expect(model.failureFeedback == 1)
        #expect(!saved.contains("Buy stamps"))

        serve(link)
        #expect(await model.captureProtected(words, startedFor: account) == nil)
        #expect(model.savedFeedback == 1)
        let sent = link.asked.compactMap(\.command)
        #expect(sent.count == 2)
        #expect(Set(sent.map(\.taskID)).count == 1)
        #expect(Set(sent.map(\.id)).count == 1)
        #expect(!saved.contains("Buy stamps"))
        #expect(link.deliveries.isEmpty)
    }

    @Test("Back from the background, a dictated task asks for the account first")
    func captureAfterBackground() async {
        let (model, link) = await makeOpenModel()
        let account = model.phoneAccount
        model.sceneChanged(to: .background)
        model.sceneChanged(to: .active)
        #expect(await model.captureProtected(model.dictation("Buy stamps"), startedFor: account) == nil)
        #expect(link.asked.last?.sessionID == "s1")
    }

    @Test("Another account opened while the user spoke: the words go into neither")
    func captureAcrossASwitch() async {
        let (model, link) = await makeOpenModel()
        let account = model.phoneAccount
        encrypt(link, account: "other")
        #expect(await model.captureProtected(model.dictation("Buy stamps"), startedFor: account) == .notSent)
        #expect(link.asked.allSatisfy { $0.command == nil })
        #expect(!saved.contains("Buy stamps"))
        #expect(model.content.unassigned.isEmpty)
    }

    @Test("Changes from before the account was encrypted leave the system's queue and go live")
    func backlog() async throws {
        let (model, link) = makeModel()
        link.receive(.snapshot(fixtureSnapshot()))
        model.complete(plumberID)
        let id = try #require(model.queue.changes.first?.id)
        #expect(link.sentIDs == [[id]])
        let cancelled = link.cancelCount

        serve(link)
        encrypt(link)
        #expect(link.cancelCount > cancelled)
        #expect(model.queue.changes.map(\.id) == [id])
        model.sceneChanged(to: .active)
        await waitUntil { model.queue.changes.isEmpty }
        #expect(model.queue.changes.isEmpty)
        #expect(link.asked.compactMap(\.command).map(\.id) == [id])
        #expect(link.sentIDs == [[id]], "Never handed over again")
        #expect(model.protected.failure == nil)
    }

    @Test("An ordinary account asks for nothing this way")
    func ordinary() {
        let (model, link) = makeModel()
        link.receive(.snapshot(fixtureSnapshot()))
        model.sceneChanged(to: .inactive)
        #expect(model.content.row(for: plumberID) != nil)
        #expect(!model.protected.isActive)
        #expect(!model.protected.hidesTasks)
        model.sceneChanged(to: .active)
        model.complete(plumberID)
        #expect(link.asked.isEmpty)
        #expect(link.deliveries.count == 1)
        #expect(link.cancelCount == 0)
    }
}
