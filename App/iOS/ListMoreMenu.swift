#if os(iOS)
import OpenTodoFeatures
import SwiftUI

/// The "…" menu of Inbox, Today, Upcoming and Search: **Select** (issue #366), as in Mail
/// and Reminders, and on Today and Upcoming "Show tasks assigned to others" (issue #159,
/// owner decision Q4) while a shared project has another member
/// (``TeamModel/offersOthersTasksSwitch``). A project's own "…" menu has the same Select.
/// Today's also chooses between the list and the timeline (issue #68).
struct ListMoreMenu: View {
    /// The window's team, for the lists that offer the others' tasks switch.
    var team: TeamModel?
    /// Today's Plan Today (issue #45); `nil` on the other lists and while Today is empty.
    var planToday: (() -> Void)?
    /// Today's list or timeline; `nil` on the other lists.
    var layout: Binding<TodayLayout>?

    var body: some View {
        Menu {
            if let layout {
                TodayLayoutPicker(layout: layout)
            }
            if let planToday {
                PlanTodayButton(action: planToday)
            }
            // Select works on the rows of a list.
            if layout?.wrappedValue != .timeline {
                PhoneSelectTasksButton()
            }
            if let team {
                OthersTasksToggle(team: team)
            }
        } label: {
            Label {
                Text("More", tableName: "Projects")
            } icon: {
                Image(systemName: "ellipsis")
            }
        }
        .accessibilityIdentifier("list-more-menu")
    }
}
#endif
