import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Opens Plan Today (issue #45): in the iPhone's and iPad's "…" menu of Today, and in the
/// Mac's toolbar.
struct PlanTodayButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text("Plan Today…", tableName: "PlanToday")
            } icon: {
                Image(systemName: "calendar.day.timeline.left")
            }
        }
        .accessibilityIdentifier("plan-today")
    }
}

extension View {
    /// Plan Today (issue #45) as a sheet over Today, for the account of `lists`.
    /// - Parameter onClose: Called once the sheet is gone.
    func planToday(
        isPresented: Binding<Bool>, lists: TaskLists, onClose: @escaping () -> Void = {}
    ) -> some View {
        modifier(PlanTodayHost(isPresented: isPresented, lists: lists, onClose: onClose))
    }
}

private struct PlanTodayHost: ViewModifier {
    /// A confirmed and checked change, with the model of the account it was made for.
    private struct Accepted {
        let command: Command
        let model: TodayPlanModel
    }

    @Binding var isPresented: Bool
    let lists: TaskLists
    let onClose: () -> Void

    @Environment(\.calendarEvents) private var calendarEvents
    @State private var accepted: Accepted?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: finish) {
                PlanTodaySheet(lists: lists, calendarEvents: calendarEvents) { command, model in
                    guard isPresented else { return }
                    accepted = Accepted(command: command, model: model)
                    isPresented = false
                }
            }
            #if os(iOS)
            // The iPad's menu bar commands are dimmed under it (audit E-1).
            .coversWindow(while: isPresented)
            #endif
    }

    /// Writes once the sheet is gone: an encrypted account may have to ask before a change
    /// in a shared project, and nothing may cover that question.
    private func finish() {
        onClose()
        guard let accepted else { return }
        self.accepted = nil
        Task { await accepted.model.schedule(accepted.command) }
    }
}

/// The free time left today, the workload and up to three tasks to do next, each with the
/// reason it is suggested. Picking one asks first, then sets its time; the window's Undo takes
/// it back. Without the calendars it shows the workload and the order only.
///
/// The rules are ``TodayPlanner``'s; docs/plan-today.md describes them.
struct PlanTodaySheet: View {
    let calendarEvents: CalendarEventsModel?
    let onSchedule: (Command, TodayPlanModel) -> Void

    @State private var model: TodayPlanModel
    @State private var proposal: TodayPlanModel.Proposal?
    /// Checks the confirmed suggestion; ends with the sheet.
    @State private var check: Task<Void, Never>?
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    init(
        lists: TaskLists, calendarEvents: CalendarEventsModel?,
        onSchedule: @escaping (Command, TodayPlanModel) -> Void
    ) {
        self.calendarEvents = calendarEvents
        self.onSchedule = onSchedule
        // Fixture launches (UI tests, demos) keep nothing on the device.
        let store: TodayPlanConstraintsStore = AppLaunchMode.current == .live ? .userDefaults() : .transient()
        _model = State(
            initialValue: TodayPlanModel(lists: lists, calendarEvents: calendarEvents, store: store))
    }

    var body: some View {
        NavigationStack {
            MinuteTimeline { now in
                form(model.plan(at: now))
            }
            .navigationTitle(Text("Plan Today", tableName: "PlanToday"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        check?.cancel()
                        dismiss()
                    } label: {
                        Text("Close", tableName: "PlanToday")
                    }
                    .accessibilityIdentifier("plan-today-close")
                }
            }
        }
        .typesettingLanguage(locale.language)
        #if os(macOS)
        .frame(minWidth: 440, idealWidth: 480, minHeight: 480, idealHeight: 620)
        #endif
        .interactiveDismissDisabled(model.isChecking)
        .task { await model.refresh() }
        .task { await model.run() }
        .onDisappear { check?.cancel() }
        .onChange(of: model.skipped) { _, skipped in
            guard let skipped else { return }
            AccessibilityNotification.Announcement(PlanTodayText.skipped(skipped)).post()
        }
        .alert(
            Text("Schedule This Task?", tableName: "PlanToday"), isPresented: isAsking, presenting: proposal
        ) { proposal in
            Button {
                schedule(proposal)
            } label: {
                Text("Schedule", tableName: "PlanToday")
            }
            .keyboardShortcut(.defaultAction)
            Button(role: .cancel) {
            } label: {
                Text("Cancel", tableName: "PlanToday")
            }
        } message: { proposal in
            Text(
                "“\(TaskTitlePresentation.text(proposal.task.title, locale: locale))” will be set to \(clock(proposal.slot.lowerBound)) today. You can undo this.",
                tableName: "PlanToday")
        }
    }

    private var isAsking: Binding<Bool> {
        Binding {
            proposal != nil
        } set: { isPresented in
            if !isPresented { proposal = nil }
        }
    }

    private func schedule(_ proposal: TodayPlanModel.Proposal) {
        guard !model.isChecking else { return }
        let model = model
        check = Task {
            guard let command = await model.command(for: proposal), !Task.isCancelled else { return }
            onSchedule(command, model)
        }
    }

    // MARK: - Sections

    private func form(_ plan: TodayPlan) -> some View {
        Form {
            if let skipped = model.skipped {
                Section {
                    Label {
                        Text(verbatim: PlanTodayText.skipped(skipped))
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle")
                            .accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("plan-today-skipped")
                }
            }
            suggestions(plan)
            freeTime(plan)
            workload(plan)
            leftOut(plan.leftOut)
            limits(plan)
        }
        .formStyle(.grouped)
    }

    private func suggestions(_ plan: TodayPlan) -> some View {
        Section {
            if let slot = plan.freeTime.slot, !plan.choices.isEmpty {
                LabeledContent {
                    Text(verbatim: interval(slot))
                } label: {
                    Text("Next free time", tableName: "PlanToday")
                }
                .accessibilityIdentifier("plan-today-slot")
            }
            if plan.choices.isEmpty {
                Text("No task here can be scheduled. See what is left out below.", tableName: "PlanToday")
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(plan.choices) { choice in
                if plan.freeTime.slot != nil {
                    Button {
                        proposal = model.proposal(for: choice, in: plan)
                    } label: {
                        HStack {
                            choiceLabel(choice)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "calendar.badge.plus")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isChecking)
                    .accessibilityHint(Text("Asks before it sets the time", tableName: "PlanToday"))
                    .accessibilityIdentifier("plan-today-choice-\(choice.id.rawValue)")
                } else {
                    choiceLabel(choice)
                        .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("Do Next", tableName: "PlanToday")
        } footer: {
            Text(
                "Deadlines come first, then overdue tasks, then the rest of today. Higher priorities and older dates go first.",
                tableName: "PlanToday")
        }
    }

    private func choiceLabel(_ choice: TodayPlan.Choice) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(taskTitle: choice.task.title, locale: locale)
                .foregroundStyle(Color.primary)
            Text(verbatim: reason(choice))
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func freeTime(_ plan: TodayPlan) -> some View {
        Section {
            switch plan.freeTime {
            case let .unavailable(status):
                unavailable(status)
            case .loading:
                ProgressView {
                    Text("Reading your calendars…", tableName: "PlanToday")
                }
            case .invalidHours:
                Text("The end must be after the start.", tableName: "PlanToday")
            case let .known(intervals, slot):
                ForEach(intervals, id: \.self) { free in
                    LabeledContent {
                        Text(verbatim: length(free.upperBound.timeIntervalSince(free.lowerBound)))
                    } label: {
                        Text(verbatim: interval(free))
                    }
                }
                if intervals.isEmpty {
                    Text("No free time is left in these hours.", tableName: "PlanToday")
                } else if slot == nil {
                    Text("No gap is long enough for a task.", tableName: "PlanToday")
                }
            }
        } header: {
            Text("Free Time", tableName: "PlanToday")
        } footer: {
            Text(
                "Worked out on this device from the times of your events. Their titles, places and guests aren't used, and nothing about them is sent.",
                tableName: "PlanToday")
        }
    }

    /// Why there is no free time to show, and what turns it on: the same steps as in
    /// Settings › Today & Upcoming › Calendar Events, with its words.
    @ViewBuilder
    private func unavailable(_ status: CalendarEventsStatus) -> some View {
        Text("Without your calendars, only the workload is shown.", tableName: "PlanToday")
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("plan-today-workload-only")
        if status != .off {
            CalendarEventsStatusText(status: status)
                .foregroundStyle(.secondaryText)
        }
        if let calendarEvents {
            if status == .off {
                Button {
                    Task { await calendarEvents.setEnabled(true) }
                } label: {
                    Text("Show Calendar Events", tableName: "CalendarEvents")
                }
                .accessibilityIdentifier("plan-today-turn-on-calendars")
            } else if status.canAskForAccess {
                Button {
                    Task { await calendarEvents.askForAccess() }
                } label: {
                    Text("Allow Calendar Access…", tableName: "CalendarEvents")
                }
                .disabled(calendarEvents.isRequestingAccess)
            } else if status.needsSystemSettings {
                Button {
                    if let url = CalendarEventsSettingsSection.systemSettingsURL { openURL(url) }
                } label: {
                    Text("Open Settings", tableName: "CalendarEvents")
                }
            }
        }
    }

    private func workload(_ plan: TodayPlan) -> some View {
        Section {
            count(plan.workload.overdue) { Text("Overdue", tableName: "PlanToday") }
            count(plan.workload.today) { Text("Today", tableName: "PlanToday") }
            count(plan.workload.evening) { Text("This Evening", tableName: "PlanToday") }
            LabeledContent {
                Text(verbatim: length(plan.workload.duration))
            } label: {
                Text("Time needed", tableName: "PlanToday")
            }
            if let free = plan.freeDuration, plan.workload.duration > free {
                Text(
                    "Not everything fits: \(length(plan.workload.duration)) of work, \(length(free)) free.",
                    tableName: "PlanToday"
                )
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("plan-today-overloaded")
            }
        } header: {
            Text("Workload", tableName: "PlanToday")
        } footer: {
            Text(
                "An estimate: every task counts with the time per task below. Tasks set for later today are already busy time.",
                tableName: "PlanToday")
        }
    }

    @ViewBuilder
    private func leftOut(_ leftOut: TodayPlan.LeftOut) -> some View {
        if !leftOut.isEmpty {
            Section {
                count(leftOut.timed) { Text("Set for later today", tableName: "PlanToday") }
                count(leftOut.evening) { Text("Kept for this evening", tableName: "PlanToday") }
                count(leftOut.repeating) {
                    Text("Repeating: a new time would change the series", tableName: "PlanToday")
                }
                count(leftOut.locked) { Text("Can't be changed here", tableName: "PlanToday") }
            } header: {
                Text("Not Suggested", tableName: "PlanToday")
            }
        }
    }

    /// A row with a number; nothing for zero.
    @ViewBuilder
    private func count(_ number: Int, @ViewBuilder label: () -> Text) -> some View {
        if number > 0 {
            LabeledContent {
                Text(number, format: .number)
            } label: {
                label()
            }
        }
    }

    private func limits(_ plan: TodayPlan) -> some View {
        @Bindable var model = model
        return Section {
            DatePicker(selection: time(\.from, on: plan.day), displayedComponents: .hourAndMinute) {
                Text("From", tableName: "PlanToday")
            }
            .accessibilityIdentifier("plan-today-from")
            DatePicker(selection: time(\.until, on: plan.day), displayedComponents: .hourAndMinute) {
                Text("Until", tableName: "PlanToday")
            }
            .accessibilityIdentifier("plan-today-until")
            Picker(selection: $model.constraints.taskMinutes) {
                ForEach(TodayPlanConstraints.taskMinuteChoices, id: \.self) { minutes in
                    Text(verbatim: length(TimeInterval(minutes * 60))).tag(minutes)
                }
            } label: {
                Text("Time per task", tableName: "PlanToday")
            }
            .accessibilityIdentifier("plan-today-minutes")
            if plan.hasAllDayEvents {
                Toggle(isOn: $model.constraints.allDayEventsAreBusy) {
                    Text("All-day events are busy time", tableName: "PlanToday")
                }
                .accessibilityIdentifier("plan-today-all-day")
            }
        } header: {
            Text("Your Hours", tableName: "PlanToday")
        }
        .disabled(model.isChecking)
    }

    private func time(_ field: WritableKeyPath<TodayPlanConstraints, WallTime>, on day: CalendarDay) -> Binding<Date> {
        Binding {
            day.instant(at: model.constraints[keyPath: field], in: calendar) ?? Date()
        } set: { date in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            model.constraints[keyPath: field] = WallTime(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        }
    }

    // MARK: - Text

    private func reason(_ choice: TodayPlan.Choice) -> String {
        let reason = PlanTodayText.reason(choice.reason) { day in
            let style = Date.FormatStyle(
                date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            return day.instant(in: calendar)?.formatted(style) ?? day.description
        }
        guard choice.task.priority < TaskItem.defaultPriority else { return reason }
        return "\(reason) · \(String(localized: "Priority \(choice.task.priority)", table: "PlanToday"))"
    }

    private func clock(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    private func interval(_ range: Range<Date>) -> String {
        range.formatted(
            Date.IntervalFormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// "2 hr, 30 min".
    private func length(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(
            .units(allowed: [.hours, .minutes], width: .abbreviated).locale(locale))
    }
}

/// The sentences Plan Today also needs as strings, from its String Catalog.
private enum PlanTodayText {
    static func skipped(_ skipped: TodayPlanModel.Skipped) -> String {
        switch skipped {
        case .taskChanged:
            String(
                localized: "Skipped: the task has changed since. Nothing was scheduled, and the plan is up to date.",
                table: "PlanToday")
        case .timeTaken:
            String(
                localized: "Skipped: that time is no longer free. Nothing was scheduled, and the plan is up to date.",
                table: "PlanToday")
        case .unreadable:
            String(localized: "The task couldn't be checked. Nothing was scheduled. Try again.", table: "PlanToday")
        }
    }

    static func reason(_ reason: TodayPlan.Reason, date: (CalendarDay) -> String) -> String {
        switch reason {
        case let .deadlinePassed(day): String(localized: "Deadline was \(date(day))", table: "PlanToday")
        case .deadlineToday: String(localized: "Deadline today", table: "PlanToday")
        case let .overdue(day): String(localized: "Overdue since \(date(day))", table: "PlanToday")
        case .today: String(localized: "Planned for today", table: "PlanToday")
        }
    }
}
