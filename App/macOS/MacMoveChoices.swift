#if os(macOS)
import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel

/// The rows of Move to Project… (``MacMoveToProjectSheet``) for what was typed, and the rules
/// for which one Return moves to. Worked out from the window's projects on every update and
/// again when the move runs, so a project that is no longer offered is never moved to. Neither is
/// another owner's project that took the place of the picked one after a server restore, also when
/// both changes come with one update (issue #81).
struct MacMoveChoices: Equatable {
    /// Where the tasks can go.
    enum Choice: Hashable {
        case noProject
        case project(ShownProject)
    }

    struct Row: Identifiable, Equatable {
        let id: Choice
        /// The name as shown and read out: an encrypted one is only its placeholder.
        let title: String
        /// The project; `nil` for No Project.
        var project: ProjectRow?
    }

    let rows: [Row]
    /// Something is typed: the rows are matches, not the whole outline.
    let isFiltered: Bool

    /// Without a filter, No Project and every project. With one, the projects whose name
    /// contains it, then No Project if its name does.
    init(projects: [ProjectRow], query: String, locale: Locale) {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let noProject = Row(id: .noProject, title: String(localized: "No Project", table: "Mac", locale: locale))
        let all = projects.map { row in
            Row(
                id: .project(row.shown),
                title: StructureNamePresentation.text(.project, row.project.name, locale: locale), project: row)
        }
        isFiltered = !filter.isEmpty
        if filter.isEmpty {
            rows = [noProject] + all
        } else {
            // An encrypted name never matches: its stored value is not what the row shows.
            let matches = all.filter { row in
                !StructureNamePresentation.isEncrypted(row.project?.project.name)
                    && row.title.localizedStandardContains(filter)
            }
            rows = matches + (noProject.title.localizedStandardContains(filter) ? [noProject] : [])
        }
    }

    /// The row that typing picks: the first project that matches. `nil` while nothing is
    /// typed, so Return right after ⇧⌘M moves nothing. Never No Project: part of a project's
    /// name can match it too, and leaving every project takes an arrow key or a click.
    var typedMatch: Row? {
        isFiltered ? rows.first { $0.id != .noProject } : nil
    }

    /// The row ↑ or ↓ goes to: the next one, or the same one at the end. With no row picked,
    /// ↓ goes to the first one and ↑ to the last.
    func row(after picked: Choice?, by offset: Int) -> Row? {
        guard !rows.isEmpty else { return nil }
        let index = rows.firstIndex { $0.id == picked } ?? (offset > 0 ? -1 : rows.count)
        return rows[min(max(index + offset, 0), rows.count - 1)]
    }

    /// Whether the tasks can be moved to `picked` now: something is picked, and it is still
    /// among the rows.
    func offers(_ picked: Choice?) -> Bool {
        rows.contains { $0.id == picked }
    }
}
#endif
