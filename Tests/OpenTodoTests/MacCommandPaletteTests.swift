#if os(macOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Testing
@testable import OpenTodo

/// The command palette's rows and what they act on (⌘K, issue #47). Invented data only.
@Suite("Mac command palette")
@MainActor
struct MacCommandPaletteTests {
    private static let english = Locale(identifier: "en")
    private static let garden = ProjectRow(project: Project(id: "garden", name: "Garden"), depth: 0)
    private static let kitchen = ProjectRow(project: Project(id: "kitchen", name: "Kitchen"), depth: 0)

    private static func task(_ id: String, project: ProjectID? = nil, priority: Int = 4) -> TaskItem {
        var task = TaskItem(id: TaskID(rawValue: id), title: id, createdAt: .distantPast)
        task.projectID = project
        task.priority = priority
        return task
    }

    /// What the window offers for `tasks`: one task's Schedule items, or several tasks' When
    /// choices.
    private static func commands(for tasks: [TaskItem]) -> MacSelectionCommands {
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks)
        return MacSelectionCommands(
            isCompleted: selection.isAllCompleted, sharedProject: selection.sharedProject,
            projectOptions: [garden, kitchen], toggleCompletion: {},
            schedule: tasks.count == 1 ? { _ in } : nil,
            applyWhen: tasks.count > 1 && !selection.openTasks.isEmpty ? { _ in } : nil,
            move: { _ in }, pickProject: {}, priority: selection.sharedPriority, setPriority: { _ in })
    }

    private static func state(
        opened: Set<TaskID>, selected: Set<TaskID>? = nil, rows: [TaskItem], team: Team = .none
    ) -> MacCommandPaletteState {
        MacCommandPaletteState(
            opened: opened, selection: BulkSelection(selected ?? opened, in: rows), team: team,
            commands: { commands(for: $0) })
    }

    private static func entries(_ state: MacCommandPaletteState, _ query: String = "") -> [MacPaletteEntry] {
        MacPaletteEntry.entries(for: state, query: query, locale: english)
    }

    @Test("One task: its Schedule items, the priorities and the projects, the current ones checked")
    func oneTask() {
        let state = Self.state(opened: ["a"], rows: [Self.task("a", project: "garden", priority: 2)])
        #expect(state.status == .ready)
        let entries = Self.entries(state)
        #expect(
            entries.map(\.id) == [
                .task(.schedule(.today)), .task(.schedule(.tomorrow)), .task(.schedule(.nextWeek)),
                .task(.schedule(.noDate)), .task(.setPriority(1)), .task(.setPriority(2)), .task(.setPriority(3)),
                .task(.setPriority(4)), .task(.move(nil)), .task(.move("garden")), .task(.move("kitchen")),
            ])
        #expect(entries.allSatisfy(\.isEnabled))
        #expect(entries.filter(\.isCurrent).map(\.id) == [.task(.setPriority(2)), .task(.move("garden"))])
    }

    @Test("Several tasks: the When choices; nothing is checked where the tasks differ")
    func severalTasks() {
        let rows = [Self.task("a", project: "garden", priority: 1), Self.task("b", priority: 2)]
        let entries = Self.entries(Self.state(opened: ["a", "b"], rows: rows))
        #expect(entries.contains { $0.id == .task(.applyWhen(.thisEvening)) && $0.isEnabled })
        #expect(entries.contains { $0.id == .task(.applyWhen(.noDate)) && $0.isEnabled })
        #expect(!entries.contains { $0.id == .task(.schedule(.today)) })
        #expect(!entries.contains(where: \.isCurrent))
    }

    @Test("Several completed tasks: scheduling is dimmed, the rest is not")
    func completedTasks() {
        let rows = ["a", "b"].map { id in
            var task = Self.task(id)
            task.completedAt = .distantPast
            return task
        }
        let entries = Self.entries(Self.state(opened: ["a", "b"], rows: rows))
        #expect(entries.filter { $0.group == .schedule }.allSatisfy { !$0.isEnabled })
        #expect(entries.filter { $0.group != .schedule }.allSatisfy(\.isEnabled))
    }

    @Test("Without a selection every command is shown dimmed; searching still works")
    func noSelection() {
        let state = Self.state(opened: [], rows: [Self.task("a")])
        #expect(state.status == .noSelection)
        #expect(!Self.entries(state).isEmpty)
        #expect(Self.entries(state).allSatisfy { !$0.isEnabled })
        #expect(Self.entries(state, "today").filter(\.isEnabled).map(\.id) == [.search])
    }

    @Test("A task in a project the user can't change dims every command")
    func readOnly() {
        let state = Self.state(
            opened: ["a"], rows: [Self.task("a", project: "attic")], team: Team(me: nil, archivedProjects: ["attic"]))
        #expect(state.status == .readOnly)
        #expect(!state.allows(.setPriority(1)))
    }

    /// A sync completes the task elsewhere, or a notification opens another one, while the
    /// palette is open: no command reaches the new selection.
    @Test("A selection that changed under the palette is never acted on")
    func staleSelection() {
        let rows = [Self.task("a"), Self.task("b")]
        for state in [
            Self.state(opened: ["a"], selected: ["b"], rows: rows),
            Self.state(opened: ["a"], rows: [Self.task("b")]),
            Self.state(opened: ["a", "b"], rows: [Self.task("a")]),
            Self.state(opened: [], selected: ["a"], rows: rows),
        ] {
            #expect(state.status == .selectionChanged)
            #expect(!state.allows(.schedule(.today)))
            #expect(!state.allows(.setPriority(1)))
            #expect(!state.allows(.move(nil)))
        }
    }

    @Test("A project that is no longer offered can't be moved to")
    func staleProject() {
        let state = Self.state(opened: ["a"], rows: [Self.task("a")])
        #expect(state.allows(.move("garden")))
        #expect(state.allows(.move(nil)))
        #expect(!state.allows(.move("gone")))
    }

    @Test("Every typed word filters by heading and name; the search row comes last")
    func filter() {
        let state = Self.state(opened: ["a"], rows: [Self.task("a")])
        #expect(Self.entries(state, "  ").count == Self.entries(state).count)
        // The headings are in the test host's language.
        let move = MacPaletteEntry.Group.move.title(locale: Self.english)
        let priority = MacPaletteEntry.Group.priority.title(locale: Self.english)
        #expect(Self.entries(state, move + " gard").map(\.id) == [.task(.move("garden")), .search])
        #expect(Self.entries(state, priority.uppercased() + " 1").map(\.id) == [.task(.setPriority(1)), .search])
        #expect(Self.entries(state, "herbs").map(\.id) == [.search])
    }

    @Test("An encrypted project name is neither shown nor found by its stored value")
    func encryptedName() {
        let sealed = ProjectRow(project: Project(id: "sealed", name: "enc:v1:abcdef"), depth: 0)
        let state = MacCommandPaletteState(
            opened: ["a"], selection: BulkSelection(["a"], in: [Self.task("a")]), team: .none
        ) { tasks in
            var commands = Self.commands(for: tasks)
            commands.projectOptions = [sealed]
            return commands
        }
        let entries = Self.entries(state)
        #expect(entries.contains { $0.id == .task(.move("sealed")) })
        #expect(!entries.contains { $0.title.contains("enc:v1") })
        #expect(Self.entries(state, "abcdef").map(\.id) == [.search])
    }

    @Test("↑ and ↓ skip dimmed rows and stop at the ends")
    func arrows() {
        let rows = [
            MacPaletteEntry(id: .task(.setPriority(1)), group: .priority, title: "1", isEnabled: true),
            MacPaletteEntry(id: .task(.setPriority(2)), group: .priority, title: "2", isEnabled: false),
            MacPaletteEntry(id: .task(.setPriority(3)), group: .priority, title: "3", isEnabled: true),
        ]
        func next(_ level: Int?, _ offset: Int) -> MacPaletteCommand? {
            MacPaletteEntry.highlight(after: level.map { .task(.setPriority($0)) }, by: offset, in: rows)
        }
        #expect(next(1, 1) == .task(.setPriority(3)))
        #expect(next(3, 1) == .task(.setPriority(3)))
        #expect(next(3, -1) == .task(.setPriority(1)))
        #expect(next(nil, 1) == .task(.setPriority(1)))
        #expect(MacPaletteEntry.highlight(after: nil, by: 1, in: [rows[1]]) == nil)
    }
}
#endif
