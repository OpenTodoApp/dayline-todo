import OpenTodoModel

/// The rows of one heading (``TaskLists/headingRows(of:in:)``), or of the Inbox
/// (``InboxModel/headingOrder``), with what Move Up and Move Down ask of all of them, worked
/// out once for the whole heading instead of for each row.
///
/// It says nothing about the user's rights: they can change while the rows stay the same, so
/// ``TaskLists/canReorder(_:in:_:)`` asks for them each time.
public struct HeadingOrder: Sendable {
    /// The heading's rows, in the order of the list they come from.
    public let rows: [TaskItem]
    private let ids: Set<TaskID>
    /// The first and the last row by `(position, id)`, the order a move works on
    /// (``ManualOrder/sorted(_:)``).
    let first: TaskID?
    let last: TaskID?
    /// Whether no row is completed or deleted. The rows are of one project, or of none in the
    /// Inbox, so the user may then write all of them or none.
    let isOpen: Bool

    /// - Parameter rows: All rows of one heading, or the Inbox's, whatever their section.
    init(_ rows: [TaskItem]) {
        self.rows = rows
        ids = Set(rows.lazy.map(\.id))
        isOpen = rows.allSatisfy { !$0.isCompleted && !$0.isDeleted }
        var (first, last) = (rows.startIndex, rows.startIndex)
        for index in rows.indices.dropFirst() {
            if Self.precedes(rows[index], rows[first]) { first = index }
            if Self.precedes(rows[last], rows[index]) { last = index }
        }
        self.first = rows.isEmpty ? nil : rows[first].id
        self.last = rows.isEmpty ? nil : rows[last].id
    }

    /// Whether `task` is one of ``rows``.
    public func contains(_ task: TaskID) -> Bool { ids.contains(task) }

    private static func precedes(_ lhs: TaskItem, _ rhs: TaskItem) -> Bool {
        lhs.position != rhs.position ? lhs.position < rhs.position : lhs.id.rawValue < rhs.id.rawValue
    }
}

/// The rows of a list by their heading (project and section): ``TaskLists/headingRows(of:in:)``
/// for every row at once. The Mac's project list asks for each row it builds, and going through
/// all rows each time took longer the more tasks the project has.
///
/// "No section" can hold several headings: a task whose section is deleted, or has not arrived
/// yet, is listed there and moves only among the tasks of that section.
public struct HeadingOrders: Sendable {
    private struct Heading: Hashable {
        let project: ProjectID?
        let section: SectionID?

        init(_ task: TaskItem) {
            project = task.projectID
            section = task.sectionID
        }
    }

    private let orders: [Heading: HeadingOrder]

    public init(_ rows: [TaskItem]) {
        if let heading = rows.first.map(Heading.init), rows.allSatisfy({ Heading($0) == heading }) {
            // The usual case. The rows stay the same array, which costs no copy and which
            // SwiftUI sees at once to be equal.
            orders = [heading: HeadingOrder(rows)]
        } else {
            orders = Dictionary(grouping: rows, by: Heading.init).mapValues(HeadingOrder.init)
        }
    }

    /// The rows under the same heading as `task`; without any when the list has none, as for
    /// a subtask shown under a parent in another section.
    public func order(of task: TaskItem) -> HeadingOrder {
        orders[Heading(task)] ?? HeadingOrder([])
    }
}

extension TaskLists {
    /// ``canReorder(_:in:_:)`` among the rows of `heading`, which is `task`'s
    /// (``HeadingOrders/order(of:)``) or the Inbox: the same answer without a plan of the move.
    ///
    /// Up and down in a heading of open tasks the user may write need none. Only the first row
    /// cannot go up and only the last one cannot go down, because ``ManualOrder`` can renumber
    /// every neighbour and so always finds a place.
    public func canReorder(_ task: TaskItem, in heading: HeadingOrder, _ step: ManualOrder.Step) -> Bool {
        guard canMove(task), heading.contains(task.id) else { return false }
        switch step {
        case .up where heading.isOpen: return heading.first != task.id
        case .down where heading.isOpen: return heading.last != task.id
        default: return canReorder(task, in: heading.rows, step)
        }
    }
}
