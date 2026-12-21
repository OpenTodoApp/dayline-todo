#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import UIKit

/// The **Deadline** sheet of the task detail (WP-37, issue #66): Today, Tomorrow and Next
/// Week with their dates, a graphical calendar and, when the task has a deadline, No
/// Deadline. As in the When sheet, a choice or a day in the calendar applies at once and
/// closes the sheet; the deadline is a day, so there is no time and no Done.
///
/// VoiceOver reads each choice with the date it means ("Tomorrow, Thursday 12 March"); the
/// current deadline has the Selected trait. At accessibility text sizes the sheet scrolls.
struct TaskDetailDeadlineSheet: View {
    /// The task's deadline now, `nil` for none.
    let deadline: CalendarDay?
    /// Applies a day, or `nil` to remove the deadline. The presenter closes the sheet.
    let onPick: (CalendarDay?) -> Void
    let onCancel: () -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// The account's day start and week start: Today, Tomorrow and Next Week are the When
    /// picker's days (issue #218).
    @Environment(\.repository) private var repository
    @State private var weekStart = WhenWeekStart.system
    @State private var clock = Date()
    /// The snapshot tests' fixed time (issue #252); `nil` in the app.
    @Environment(\.fixedNow) private var fixedNow

    private var now: Date { fixedNow ?? clock }

    private var planner: WhenPlanner {
        WhenPlanner(
            now: now, calendar: calendar, weekStart: weekStart, dayStartMinutes: repository.dayStartMinutes)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(spacing: 10) {
                        ForEach(TaskDetailDeadlineChoice.allCases) { choice in
                            tile(choice)
                        }
                    }
                    DeadlineCalendar(
                        calendar: calendar, locale: locale, deadline: deadline, today: planner.today,
                        onPick: { onPick($0) }
                    )
                    .padding(.leading, 8)
                    .accessibilityIdentifier("deadline-calendar")
                    if deadline != nil {
                        noDeadlineTile
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .navigationTitle(Text("Deadline", tableName: "TaskDetail"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Label {
                            Text("Cancel", tableName: "TaskDetail")
                        } icon: {
                            Image(systemName: "xmark")
                        }
                    }
                    .accessibilityIdentifier("deadline-cancel")
                }
            }
        }
        .accessibilityIdentifier("deadline-picker")
        .task { for await value in repository.weekStart() { weekStart = value } }
    }

    private func tile(_ choice: TaskDetailDeadlineChoice) -> some View {
        let day = choice.day(in: planner)
        let title = Self.title(choice, locale: locale)
        let option = WhenOption(choice: choice.whenChoice, day: day)
        return TaskDetailChoiceTile(
            title: title,
            detail: planner.shortDate(day, locale: locale),
            symbol: choice.whenChoice.symbolName,
            tint: choice.whenChoice.tint,
            accessibilityLabel: planner.accessibilityLabel(for: option, title: title, locale: locale),
            isCurrent: deadline == day
        ) {
            onPick(day)
        }
        .accessibilityIdentifier("deadline-choice-\(choice.rawValue)")
    }

    /// The choice's name (the keys are ``TaskDetailDeadlineChoice/titleKey``).
    static func title(_ choice: TaskDetailDeadlineChoice, locale: Locale) -> String {
        switch choice {
        case .today: String(localized: "Today", table: "TaskDetail", locale: locale)
        case .tomorrow: String(localized: "Tomorrow", table: "TaskDetail", locale: locale)
        case .nextWeek: String(localized: "Next Week", table: "TaskDetail", locale: locale)
        }
    }

    private var noDeadlineTile: some View {
        let title = String(localized: "No Deadline", table: "TaskDetail", locale: locale)
        return TaskDetailChoiceTile(
            title: title, detail: nil, symbol: "flag.slash", tint: AnyShapeStyle(.secondary),
            accessibilityLabel: title, isCurrent: false
        ) {
            onPick(nil)
        }
        .accessibilityIdentifier("deadline-choice-none")
    }
}

/// The graphical DatePicker also writes its binding while browsing months and years.
/// Only an explicit day selection should save the deadline and dismiss the sheet (#112).
private struct DeadlineCalendar: UIViewRepresentable {
    let calendar: Calendar
    let locale: Locale
    let deadline: CalendarDay?
    let today: CalendarDay
    let onPick: (CalendarDay) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UICalendarView {
        let view = UICalendarView()
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.selectionBehavior = UICalendarSelectionSingleDate(delegate: context.coordinator)
        return view
    }

    func updateUIView(_ view: UICalendarView, context: Context) {
        let previous = context.coordinator.parent
        context.coordinator.parent = self
        // Keep the month being browsed across unrelated SwiftUI updates.
        if let previous, previous.deadline == deadline, previous.calendar == calendar, previous.locale == locale {
            return
        }
        view.locale = locale
        view.calendar = calendar
        view.timeZone = calendar.timeZone
        guard let date = (deadline ?? today).instant(in: calendar) else { return }
        let components = calendar.dateComponents([.era, .year, .month, .day], from: date)
        view.visibleDateComponents = components
        let selection = view.selectionBehavior as? UICalendarSelectionSingleDate
        selection?.selectedDate = deadline == nil ? nil : components
    }

    final class Coordinator: NSObject, UICalendarSelectionSingleDateDelegate {
        var parent: DeadlineCalendar?

        // Clearing an existing deadline is the explicit No Deadline action.
        func dateSelection(_ selection: UICalendarSelectionSingleDate, canSelectDate components: DateComponents?)
            -> Bool
        {
            components != nil
        }

        func dateSelection(_ selection: UICalendarSelectionSingleDate, didSelectDate components: DateComponents?) {
            guard let parent, let components, let date = parent.calendar.date(from: components) else { return }
            parent.onPick(CalendarDay(date, in: parent.calendar))
        }
    }
}

/// One choice of the Deadline sheet, in the When sheet's style (``WhenChoiceTile``): its
/// symbol, name and date, and a checkmark for the current deadline.
struct TaskDetailChoiceTile: View {
    let title: String
    let detail: String?
    let symbol: String
    let tint: AnyShapeStyle
    let accessibilityLabel: String
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChoiceTileLabel(
                symbol: symbol,
                tint: tint,
                title: Text(verbatim: title),
                titleString: title,
                detail: detail,
                detailStyle: AnyShapeStyle(.secondaryText),
                isCurrent: isCurrent
            )
            .choiceTileBackground(isCurrent: isCurrent)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accessibilityLabel))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
#endif
