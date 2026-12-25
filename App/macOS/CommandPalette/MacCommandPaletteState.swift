#if os(macOS)
import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel

/// The tasks the command palette was opened for (Edit › Command Palette…, ⌘K). The window
/// keeps it while the palette is open and compares it with its selection when a command runs.
struct MacCommandPaletteRequest: Identifiable {
    let id = UUID()
    let taskIDs: Set<TaskID>
}

/// What the palette can act on now, worked out from the window's state on every update and
/// again when a command runs, so it never acts on a selection the user no longer sees.
struct MacCommandPaletteState: Equatable {
    enum Status: Equatable {
        case ready
        /// The list has no selected task.
        case noSelection
        /// A selected task is in a project the user may only view, or an archived one.
        case readOnly
        /// The selection is not the one the palette was opened for: a sync removed a task, or
        /// a notification opened another one.
        case selectionChanged
    }

    let status: Status
    /// The selected tasks, in display order.
    let tasks: [TaskItem]
    /// What the Task menu offers for them; `nil` unless ``status`` is ready.
    let menu: MacSelectionMenu?

    /// - Parameters:
    ///   - opened: The tasks the palette was opened for.
    ///   - selection: The window's selection now, among the rows it shows.
    ///   - commands: The Task menu's commands for tasks (``MacShell``).
    @MainActor
    init(
        opened: Set<TaskID>, selection: BulkSelection, team: Team,
        commands: @MainActor ([TaskItem]) -> MacSelectionCommands
    ) {
        tasks = selection.tasks
        if Set(selection.tasks.map(\.id)) != opened {
            status = .selectionChanged
        } else if selection.tasks.isEmpty {
            status = .noSelection
        } else if !selection.isWritable(in: team) {
            status = .readOnly
        } else {
            status = .ready
        }
        menu = status == .ready ? MacSelectionMenu(commands(selection.tasks)) : nil
    }

    /// Whether `command` can run now. Moving needs a project that is still offered, and still the one
    /// that was shown (``ShownProject``).
    func allows(_ command: MacTaskCommand) -> Bool {
        guard let menu, menu.allows(command) else { return false }
        if case let .move(target?) = command {
            return menu.projectOptions.contains { $0.shown == target }
        }
        return true
    }
}

/// What a row of the palette does.
enum MacPaletteCommand: Hashable {
    /// A command of the Task menu, on the selection.
    case task(MacTaskCommand)
    /// Searches the tasks for what was typed, as the toolbar's search field does.
    case search
}

/// A row of the palette.
struct MacPaletteEntry: Identifiable, Equatable {
    enum Group: CaseIterable {
        case schedule
        case priority
        case move
        case search
    }

    let id: MacPaletteCommand
    let group: Group
    let title: String
    var isEnabled: Bool
    /// The selected tasks have this priority or are in this project.
    var isCurrent = false
    /// The project a move goes to; `nil` for every other row and for No Project.
    var project: ProjectRow?

    /// The rows for `state` that match `query`, in display order. The commands are always
    /// listed, dimmed when they can't run.
    static func entries(for state: MacCommandPaletteState, query: String, locale: Locale) -> [MacPaletteEntry] {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = filter.split(whereSeparator: \.isWhitespace)
        var entries = commands(for: state, locale: locale).filter { entry in
            guard entry.isEnabled else { return false }
            // Every word is in the group's name or the row's: "priority 1", "move garden".
            let text = entry.group.title(locale: locale) + " " + entry.title
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        if !filter.isEmpty {
            entries.append(
                MacPaletteEntry(
                    id: .search, group: .search,
                    title: String(localized: "Search for “\(filter)”", table: "MacCommandPalette", locale: locale),
                    isEnabled: true))
        }
        return entries
    }

    private static func commands(for state: MacCommandPaletteState, locale: Locale) -> [MacPaletteEntry] {
        func entry(_ command: MacTaskCommand, _ group: Group, _ title: String) -> MacPaletteEntry {
            MacPaletteEntry(id: .task(command), group: group, title: title, isEnabled: state.allows(command))
        }
        let menu = state.menu
        var entries: [MacPaletteEntry]
        if menu?.offersWhenChoices == true {
            entries = (WhenChoice.taskQuickChoices + [.noDate]).map {
                entry(.applyWhen($0), .schedule, $0.localizedTitle(locale: locale))
            }
        } else {
            entries = [
                entry(.schedule(.today), .schedule, String(localized: "Today", table: "Mac", locale: locale)),
                entry(.schedule(.tomorrow), .schedule, String(localized: "Tomorrow", table: "Mac", locale: locale)),
                entry(.schedule(.nextWeek), .schedule, String(localized: "Next Week", table: "Mac", locale: locale)),
                entry(.schedule(.noDate), .schedule, String(localized: "No Date", table: "Mac", locale: locale)),
            ]
        }
        for level in 1...TaskItem.defaultPriority {
            let title =
                level == TaskItem.defaultPriority
                ? String(localized: "No Priority", table: "Mac", locale: locale)
                : String(localized: "Priority \(level)", table: "Mac", locale: locale)
            var row = entry(.setPriority(level), .priority, title)
            row.isCurrent = menu?.priority == level
            entries.append(row)
        }
        let current = menu?.sharedProject
        var noProject = entry(.move(nil), .move, String(localized: "No Project", table: "Mac", locale: locale))
        noProject.isCurrent = current.map { $0.value == nil } ?? false
        entries.append(noProject)
        for project in menu?.projectOptions ?? [] {
            // The name as shown: an encrypted one is only its placeholder, also to the filter.
            let name = StructureNamePresentation.text(.project, project.project.name, locale: locale)
            var row = entry(.move(project.shown), .move, name)
            row.isCurrent = current.map { $0.value == project.id } ?? false
            row.project = project
            entries.append(row)
        }
        return entries
    }

    /// The row that typing picks: the first match that can run. `nil` while nothing is typed,
    /// so Return right after ⌘K runs no command.
    static func firstMatch(for query: String, in entries: [MacPaletteEntry]) -> MacPaletteEntry? {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return entries.first(where: \.isEnabled)
    }

    /// The row that is picked after the window's state changed: the same one while it can run, else
    /// typing's first match. Never a move, though, as in Move to Project…: Return would take the tasks to
    /// a project the user didn't pick, such as another owner's in place of the picked one (issue #81).
    static func highlight(
        afterUpdateOf current: MacPaletteCommand?, for query: String, in entries: [MacPaletteEntry]
    ) -> MacPaletteCommand? {
        if entries.contains(where: { $0.id == current && $0.isEnabled }) { return current }
        guard let match = firstMatch(for: query, in: entries), match.group != .move else { return nil }
        return match.id
    }

    /// The row ↑ or ↓ goes to: the next one that can run, or the same one at the end. With
    /// no row picked, ↓ goes to the first one and ↑ to the last.
    static func highlight(
        after current: MacPaletteCommand?, by offset: Int, in entries: [MacPaletteEntry]
    ) -> MacPaletteCommand? {
        let enabled = entries.filter(\.isEnabled).map(\.id)
        guard !enabled.isEmpty else { return nil }
        let index = current.flatMap { enabled.firstIndex(of: $0) } ?? (offset > 0 ? -1 : enabled.count)
        return enabled[min(max(index + offset, 0), enabled.count - 1)]
    }
}

extension MacPaletteEntry.Group {
    /// The heading, in the Task menu's words; empty for the search row, which has none.
    func title(locale: Locale) -> String {
        switch self {
        case .schedule: String(localized: "Schedule", table: "Mac", locale: locale)
        case .priority: String(localized: "Priority", table: "Mac", locale: locale)
        case .move: String(localized: "Move to Project", table: "Mac", locale: locale)
        case .search: ""
        }
    }
}

/// Tells a Return that runs a command from one that belongs to an input method (Japanese,
/// Chinese, Korean). While text is composed, Return only accepts it, also when the input
/// method accepts the text and then passes the same key press on to the field.
struct MacPaletteReturnKey {
    /// When Return was pressed while text was composed.
    private var composingPress: TimeInterval?

    /// Notes a Return before the input method and the field handle it.
    ///
    /// - Parameter press: The key press's event timestamp.
    mutating func willHandle(press: TimeInterval?, isComposing: Bool) {
        composingPress = isComposing ? press : nil
    }

    /// Whether the picked command may run now.
    ///
    /// - Parameter press: The event timestamp of the key press being handled; `nil` for a
    ///   click or VoiceOver's press, which always run it.
    func runsCommand(press: TimeInterval?, isComposing: Bool) -> Bool {
        guard let press else { return true }
        return !isComposing && press != composingPress
    }
}

/// Has VoiceOver say which row Return runs once typing pauses. Said at every letter, it
/// would talk over the typed text and name rows that are already filtered out.
@MainActor
final class MacPaletteAnnouncer {
    static let pause = Duration.milliseconds(500)

    /// The announcement waiting for the pause, or the last one made.
    private(set) var pending: Task<Void, Never>?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let post: @MainActor (String) -> Void

    init(
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        post: @escaping @MainActor (String) -> Void = { ActionAnnouncement.success($0).post() }
    ) {
        self.sleep = sleep
        self.post = post
    }

    /// Replaces the waiting announcement with `text`; `nil` only drops it.
    func announceAfterPause(_ text: String?) {
        cancel()
        guard let text else { return }
        pending = Task { [sleep, post] in
            do { try await sleep(Self.pause) } catch { return }
            guard !Task.isCancelled else { return }
            post(text)
        }
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}
#endif
