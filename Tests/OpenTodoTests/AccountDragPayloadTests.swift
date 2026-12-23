import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Check the app's transfer payload, before TaskLists looks up any task in the store.
@MainActor
struct AccountDragPayloadTests {
    @Test("The same task ID dragged from two accounts retains both owners and no task text")
    func roundTrip() throws {
        let home = RouteOwner.account(AccountID(rawValue: "home"))
        let work = RouteOwner.account(AccountID(rawValue: "work"))
        let task = TaskItem(id: "same", title: "Private title", createdAt: .distantPast)
        let items = [home, work].map { TaskDragItem(task, owner: $0) }
        let data = try JSONEncoder().encode(items)
        #expect(!String(decoding: data, as: UTF8.self).contains(task.title))
        let decoded = try JSONDecoder().decode([TaskDragItem].self, from: data)
        #expect(decoded == items)
        let refs = decoded.flatMap(\.refs)
        #expect(DropRouting.task(of: refs, droppedInto: home) == .failure(.mixedOwners))
        #expect(DropRouting.tasks(of: refs, droppedInto: work) == .failure(.mixedOwners))
        let first = try #require(decoded.first)
        #expect(DropRouting.task(of: first.refs, droppedInto: work) == .failure(.otherOwner))
        #expect(DropRouting.task(of: first.refs, droppedInto: home) == .success(task.id))
    }

    @Test("Dropped into another account's window, one task or several run no drop and only say so")
    func refusedDrop() async {
        let home = RouteOwner.account(AccountID(rawValue: "home"))
        let work = RouteOwner.account(AccountID(rawValue: "work"))
        // The target window has a task of its own with the dragged ID.
        let task = TaskItem(id: "same", title: "Synthetic task", createdAt: .distantPast)
        let lists = TaskLists(repository: FixtureRepository(tasks: [task]), owner: work)
        let foreign = TaskDragItem(task, owner: home)

        lists.performDrop([foreign]) { _ in Issue.record("The drop ran") }
        #expect(await isShown(lists.refusedDrop))

        lists.refusedDrop.isShown = false
        lists.performDropOfAll([TaskDragItem(task, owner: work), foreign]) { _ in Issue.record("The drop ran") }
        #expect(await isShown(lists.refusedDrop))
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure == nil)
    }

    private func isShown(_ notice: RefusedDropNotice) async -> Bool {
        let end = ContinuousClock.now.advanced(by: .seconds(20))
        while !notice.isShown && ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return notice.isShown
    }

    @Test("A drag without a valid owner never inherits the current account")
    func noFallback() {
        for text in [#"{"taskIDs":["same"]}"#, #"{"taskIDs":["same"],"owner":"account:"}"#] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(TaskDragItem.self, from: Data(text.utf8))
            }
        }
    }
}
