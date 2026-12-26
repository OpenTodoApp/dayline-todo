#if os(iOS)
import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo
@testable import OpenTodoFeatures

/// Move to Project that is open on iPhone or iPad during a server restore (issue #81), from a row's swipe and
/// for the open task (⇧⌘M). The sheet follows the window's projects, and its row for the user's project would
/// stand for the next owner's and look the same. ``LiveRestoreOpenMoveSheetTests`` in the package has the
/// selection too, with the real repository and sync. Invented data only.
@Suite("Move to Project that is open during a server restore", .serialized)
@MainActor
struct OpenMoveSheetTests {
    private static let projects = [Project(id: "reno", name: "Reno"), Project(id: "garden", name: "Garden")]

    enum Access: CaseIterable {
        case row, openTask
    }

    /// The sheets of the app, without the views.
    @MainActor
    private final class Sheets {
        let repository: FixtureRepository
        let lists: TaskLists
        private let task = TaskItem(id: "notary", title: "Call the notary", createdAt: .distantPast)
        private let access: Access
        private let rows: TaskRowActionsModel
        private let openTask: OpenTaskActions

        init(_ access: Access) {
            self.access = access
            repository = FixtureRepository(projects: OpenMoveSheetTests.projects, tasks: [task])
            lists = TaskLists(repository: repository)
            lists.projects.apply(OpenMoveSheetTests.projects)
            rows = TaskRowActionsModel(lists: lists)
            let continuity = TaskDetailContinuity()
            continuity.opened(task.id, model: lists.detailModel(task.id, initialTask: task))
            openTask = OpenTaskActions(continuity: continuity)
        }

        /// Opens the sheet and gives a tap on the row that it has for a project at that moment.
        func open() throws -> @MainActor (ProjectID) throws -> Void {
            let shown: ShownProjects
            let choose: @MainActor (ShownProject?) -> Void
            switch access {
            case .row:
                rows.openMoveSheet(for: task)
                let sheet = try #require(rows.moving)
                shown = sheet.shown
                choose = { [rows] in rows.move(in: sheet, to: $0) }
            case .openTask:
                openTask.move()
                let sheet = try #require(openTask.moving)
                shown = sheet.shown
                choose = { [openTask] in openTask.move(in: sheet, to: $0) }
            }
            return { [lists] project in
                let options = lists.moveOptions(current: SharedValue(nil), in: shown)
                choose(try #require(options.first { $0.projectID == project }).target)
            }
        }

        var isOpen: Bool { rows.moving != nil || openTask.moving != nil }

        /// Where the task is once the app has done what was tapped.
        func place() async throws -> ProjectID? {
            try await Task.sleep(for: .milliseconds(300))
            return try await repository.currentTask(task.id)?.projectID
        }
    }

    @Test(
        "A tap in the open sheet doesn't choose the next owner's project, and one in a new sheet does",
        arguments: Access.allCases)
    func restore(_ access: Access) async throws {
        let sheets = Sheets(access)
        let tap = try sheets.open()
        sheets.lists.projects.apply(Self.projects, at: try Self.restored())
        try tap("reno")
        #expect(!sheets.isOpen)
        #expect(try await sheets.place() == nil)
        #expect(sheets.lists.undo.latestUndo == nil && sheets.lists.undo.failure == nil)

        try sheets.open()("reno")
        #expect(try await sheets.place() == "reno")
    }

    @Test("Without a restore the open sheet moves the task, and only for the first tap", arguments: Access.allCases)
    func firstTap(_ access: Access) async throws {
        let sheets = Sheets(access)
        let tap = try sheets.open()
        sheets.lists.projects.apply(Self.projects)
        try tap("reno")
        try tap("garden")
        #expect(try await sheets.place() == "reno")
    }

    /// After a server restore that keeps the account's own "Reno" aside.
    private static func restored() throws -> RestoreMark {
        let json = #"{"value": {"generation": "later", "guarded": [], "withheld": {"reno": ["kept"]}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }
}
#endif
