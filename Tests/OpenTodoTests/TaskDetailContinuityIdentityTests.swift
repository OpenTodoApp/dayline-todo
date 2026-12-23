#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Which editor the iPhone and iPad detail goes on with (issue #49): a window that changes its
/// layout builds a new screen for the open task, and ``TaskDetailContinuity`` hands it the
/// model with the typed text and the field in use. Another task gets neither. Invented data
/// only.
@MainActor
@Suite("The open task's editor across layouts and tasks")
struct TaskDetailContinuityIdentityTests {
    private let lists = TaskLists(
        repository: FixtureRepository(
            tasks: (["t", "u"] as [TaskID]).map { id in
                TaskItem(id: id, title: "Task \(id.rawValue)", createdAt: Date(timeIntervalSince1970: 0))
            }))

    /// The detail of "t" on screen, with text in its title.
    private func openWithTypedTitle(in continuity: TaskDetailContinuity) -> TaskDetailModel {
        let model = continuity.model(for: "t") { lists.detailModel("t") }
        continuity.opened("t", model: model)
        model.titleDraft = "Typed"
        continuity.edited(.title)
        return model
    }

    @Test("A new layout goes on with the same model, its typed text and the field in use, once")
    func layoutChange() {
        let continuity = TaskDetailContinuity()
        let model = openWithTypedTitle(in: continuity)

        continuity.layoutWillChange()
        let next = continuity.model(for: "t") {
            Issue.record("The open task got a second model")
            return lists.detailModel("t")
        }
        #expect(next === model)
        #expect(next.titleDraft == "Typed")
        #expect(continuity.takeRequestedField() == .title)
        #expect(continuity.takeRequestedField() == nil)
    }

    @Test("Another task takes over neither the model nor the field, and the first one starts afresh later")
    func anotherTask() {
        let continuity = TaskDetailContinuity()
        let model = openWithTypedTitle(in: continuity)
        continuity.layoutWillChange()

        continuity.follow("u")
        #expect(continuity.model == nil)
        #expect(continuity.editedField == nil)
        #expect(continuity.takeRequestedField() == nil)
        let other = continuity.model(for: "u") { lists.detailModel("u") }
        #expect(other !== model)
        #expect(other.taskID == "u")
        #expect(other.titleDraft != "Typed")
        continuity.opened("u", model: other)

        continuity.follow("t")
        let again = continuity.model(for: "t") { lists.detailModel("t") }
        #expect(again !== model)
        #expect(again.titleDraft != "Typed")
    }
}
#endif
