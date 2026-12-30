#if os(macOS)
import Observation
import OpenTodoModel

/// The tasks a Mac window shows outside the lists of its own models (audit F-1): the rows of
/// the filter or label open in Filters & Labels, and the task in the inspector. The Task
/// menu acts on them as on the rows of any list: Reporting opens a task in the inspector,
/// and a subtask stays selected when its task collapses, without a row of either in a list.
/// Also which of Upcoming's planned groups show their waiting tasks, which the list column
/// switches and the window reads for its rows.
@MainActor
@Observable
final class MacShownTasks {
    /// The open filter's or label's rows, in display order; none elsewhere.
    var filterRows: [TaskItem] = []
    /// Upcoming's planned groups switched to their waiting tasks (issue #188). The list
    /// column shows them, and the window's Task menu, Services, inspector and selection after
    /// a removal take the same rows: both read Upcoming's outline for this set
    /// (``TaskLists/upcomingOutline(showingWaiting:)``), worked out once for both.
    var upcomingWaiting: Set<SectorPlan.Group> = []
    /// Navigation within Filters & Labels must respect the same search and sheet requests as the window.
    let listHandover = MacListHandover()
    @ObservationIgnored var filtersRequest: MacListHandover.Request?
    /// The task the inspector shows, as it loaded.
    var inspected: TaskItem?

    /// The rows the Task menu acts on: `rows`, and the inspected task when it is the one
    /// selected task and none of the rows.
    func menuRows(_ rows: [TaskItem], selection: Set<TaskID>) -> [TaskItem] {
        guard selection.count == 1, let id = selection.first, let inspected, inspected.id == id,
            !rows.contains(where: { $0.id == id })
        else { return rows }
        return rows + [inspected]
    }

    /// The inspector stopped showing `id`; a task it shows since then stays.
    func inspectorClosed(_ id: TaskID) {
        if inspected?.id == id { inspected = nil }
    }
}
#endif
