#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// A day heading in Upcoming (``UpcomingDayTitle``): "Tomorrow  12 Mar",
/// "Friday  13 Mar", and for later days "21 March  Sat". A header for VoiceOver,
/// which reads the short date and weekday in full.
struct UpcomingDayHeading: View {
    let day: CalendarDay
    let title: UpcomingDayTitle

    @Environment(\.calendar) private var calendar

    var body: some View {
        if let date = day.start(in: calendar) {
            ListHeading(titleText(date), detail: detailText(date))
                .accessibilityIdentifier(UpcomingScreen.sectionID(day))
        }
    }

    private func titleText(_ date: Date) -> Text {
        switch title {
        case .tomorrow:
            Text("Tomorrow", tableName: "Upcoming")
        case .weekday:
            Text(date, format: .dateTime.weekday(.wide))
        case let .date(showsYear):
            showsYear
                ? Text(date, format: .dateTime.day().month(.wide).year())
                : Text(date, format: .dateTime.day().month(.wide))
        }
    }

    private func detailText(_ date: Date) -> Text {
        switch title {
        case .tomorrow, .weekday:
            Text(date, format: .dateTime.day().month(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.day().month(.wide)))
        case .date:
            Text(date, format: .dateTime.weekday(.abbreviated))
                .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide)))
        }
    }
}

extension View {
    /// Hides a section's heading while it is under the bar that ends at `edge` in the window.
    ///
    /// A plain list keeps a heading below its bar until the next one has pushed it out, then
    /// puts it back in its place in the list. A free day is shorter than Upcoming's bar with
    /// the week strip is tall, so that place is still on the screen, and the list draws its
    /// headings above the scroll edge effect that keeps the rows there from showing: the
    /// heading stood over the time in the status bar (issue #132).
    func hiddenUnderBar(endingAt edge: CGFloat) -> some View {
        visualEffect { content, heading in
            content.opacity(heading.isBelowBar(endingAt: edge) ? 1 : 0)
        }
    }
}

extension GeometryProxy {
    /// Whether some of this view is below the bar that ends at `edge` in the window. A pinned
    /// heading is, and so is one that the next heading is pushing out.
    nonisolated func isBelowBar(endingAt edge: CGFloat) -> Bool {
        frame(in: .global).maxY > edge + 0.5
    }
}

/// "Add Task" at the end of a day: opens Quick Add due that day. VoiceOver names the
/// day ("Add Task on Friday, 13 March").
struct UpcomingAddTaskRow: View {
    let day: CalendarDay
    let action: () -> Void

    @Environment(\.calendar) private var calendar

    var body: some View {
        Button(action: action) {
            // The plus where the rows have their circle, the text where their titles
            // start (design review L-2).
            HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
                Image(systemName: "plus")
                    .frame(width: CompletionButton.circleSize)
                    .accessibilityHidden(true)
                Text("Add Task", tableName: "Upcoming")
            }
            .font(.subheadline)
        }
        .foregroundStyle(.tint)
        .accessibilityLabel(accessibilityLabel)
        // Voice Control: "Add Task", as shown; the days' rows are told apart by number.
        .accessibilityInputLabels([Text("Add Task", tableName: "Upcoming")])
        .accessibilityIdentifier("upcoming-add-\(day)")
    }

    private var accessibilityLabel: Text {
        guard let date = day.start(in: calendar) else { return Text("Add Task", tableName: "Upcoming") }
        let dayText = Text(date, format: .dateTime.weekday(.wide).day().month(.wide))
        return Text("Add Task on \(dayText)", tableName: "Upcoming")
    }
}
#endif
