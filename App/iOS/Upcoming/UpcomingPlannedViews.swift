#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The planned part of Upcoming on iPhone (issue #188), after the days: the tasks planned
/// by a time sector and no date (``UpcomingModel/planned``), under upstream's groups
/// (Carried over, This week, Next week, This month, Next month, This quarter, Next quarter,
/// Later), each heading with its count. Shown whether or not the account has time sectors
/// on: switching them off hides the controls, never a sector.
///
/// - Rows leave out a sector the heading names (`TaskRowContext.planned`); "Week 13" under
///   This month still says which week.
/// - Each row offers **Do Today** (first in the trailing swipe, after Complete in the
///   context menu, and a VoiceOver action) and **Schedule** for a date (the When sheet):
///   the existing When commands, which clear the sector in the same change, with Undo.
/// - Tasks that can't be worked on yet (Someday, or a start date after today) are
///   counted in a "2 waiting" row that switches the group to them, as upstream's footer
///   does.
struct UpcomingPlannedSections: View {
    let lists: TaskLists

    /// The groups switched to their waiting tasks.
    @Binding var showsWaiting: Set<SectorPlan.Group>
    /// Where the week strip ends, in the window (``SwiftUI/View/hiddenUnderBar(endingAt:)``).
    let barEdge: CGFloat

    private var model: UpcomingModel { lists.upcoming }

    var body: some View {
        if !model.planned.isEmpty {
            // The part's title as a plain row: a section header would stay pinned.
            Section {
                Text("Time sectors", tableName: "Upcoming")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(Self.titleID)
                    .padding(.top, 12)
                    .listRowSeparator(.hidden)
                    .id(Self.titleID)
            }
            // The screen's outline (``UpcomingScreen``), already worked out for this state.
            let outline = lists.upcomingOutline(showingWaiting: showsWaiting)
            ForEach(model.planned) { group in
                groupSection(group, rows: outline.rows(of: .planned(group.group)))
            }
        }
    }

    /// `group` with `outline`, its rows in Upcoming's outline: its available tasks, or its
    /// waiting ones.
    private func groupSection(_ group: SectorPlanGroup, rows outline: [TaskTree.Row]) -> some View {
        let waiting = group.showsWaiting(in: showsWaiting)
        return Section {
            ForEach(outline) { entry in
                let task = entry.task
                TaskOutlineRow(entry: entry, tree: lists.tree) {
                    TaskListRow(
                        task: task,
                        projectName: model.projectName(for: task),
                        projectColor: task.projectID.flatMap { lists.projects.project($0) }?.color,
                        labelNames: lists.labels.names(for: task),
                        context: entry.depth == 0 ? .planned(group.group) : .standard,
                        offersDoToday: true,
                        onToggleCompletion: { await model.toggleCompletion(of: task) },
                        onRetrySync: { await lists.status.retryFailedChanges() }
                    )
                }
            }
            if !group.waiting.isEmpty {
                UpcomingWaitingToggle(group: group.group, count: group.waiting.count, showsWaiting: waiting) {
                    if waiting {
                        showsWaiting.remove(group.group)
                    } else {
                        showsWaiting.insert(group.group)
                    }
                }
            }
        } header: {
            UpcomingPlannedHeading(group: group.group, count: group.tasks.count)
                .hiddenUnderBar(endingAt: barEdge)
        }
        .id(Self.sectionID(group.group))
    }

    static let titleID = "upcoming-planned"
    static func sectionID(_ group: SectorPlan.Group) -> String { "upcoming-planned-\(group.rawValue)" }
}

/// A planned group's heading: "This week  3 tasks", a header for VoiceOver.
struct UpcomingPlannedHeading: View {
    let group: SectorPlan.Group
    let count: Int

    @Environment(\.locale) private var locale

    var body: some View {
        ListHeading(
            Text(verbatim: SectorPresentation.groupName(group, locale: locale)),
            detail: Text("\(count) tasks", tableName: "Upcoming"))
            .accessibilityIdentifier(UpcomingPlannedSections.sectionID(group))
    }
}

/// "2 waiting" under a planned group: switches the group to its tasks that can't be
/// worked on yet, and back ("Show the available tasks").
struct UpcomingWaitingToggle: View {
    let group: SectorPlan.Group
    let count: Int
    let showsWaiting: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                if showsWaiting {
                    Text("Show the Available Tasks", tableName: "Upcoming")
                } else {
                    Text("\(count) Waiting", tableName: "Upcoming")
                }
            } icon: {
                Image(systemName: showsWaiting ? "list.bullet" : "hourglass")
            }
            .font(.subheadline)
        }
        .foregroundStyle(.tint)
        .accessibilityHint(
            showsWaiting
                ? Text("Lists the tasks you can work on now.", tableName: "Upcoming")
                : Text("Lists the tasks parked in Someday or starting later.", tableName: "Upcoming"))
        .accessibilityIdentifier("upcoming-waiting-\(group.rawValue)")
    }
}
#endif
