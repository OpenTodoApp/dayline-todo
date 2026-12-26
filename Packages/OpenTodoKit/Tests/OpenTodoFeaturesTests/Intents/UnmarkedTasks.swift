import Foundation
import OpenTodoModel
import OpenTodoRepository
@testable import OpenTodoFeatures

// Most tests of the intents have no server restore, so their tasks carry no mark (`ShownTask`, issue #81)
// and are named by the ID alone. The app always passes what the identifier says (`IntentRouting`).

extension CompleteTaskAction {
    static func complete(
        _ id: TaskID, in repository: any Repository, at date: Date = Date(), refusesShared: Bool = false,
        mayWrite: @MainActor () -> Bool = { true }
    ) async -> CompleteTaskOutcome {
        await complete(ShownTask(id), in: repository, at: date, refusesShared: refusesShared, mayWrite: mayWrite)
    }
}

extension TaskShortcutQuery {
    static func tasks(for ids: [TaskID], in repository: any Repository) async -> [TaskSummary] {
        await tasks(for: ids.map { ShownTask($0) }, in: repository)
    }
}
