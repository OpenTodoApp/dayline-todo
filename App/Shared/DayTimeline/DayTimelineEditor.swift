import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Sets a task's time today and its duration without a drag (issue #68): a time field, the
/// free times of the day as buttons, and the duration from a list or in minutes. Nothing is
/// written before Save, and then only what changed, as one change.
struct DayTimelineEditor: View {
    /// What the duration menu has selected.
    private enum LengthChoice: Hashable {
        case unset
        case minutes(Int)
        /// Typed in the field below the menu.
        case custom
    }

    /// The free times offered as buttons.
    private static let shownGaps = 6

    let day: DayTimeline?
    let project: Project?
    let canReschedule: Bool
    let canResize: Bool
    /// Whether saving leaves the deadline alone (``DayTimelineModel/keepsDeadline(_:)``).
    let keepsDeadline: (DayTimelineDraft) -> Bool
    let onSave: (DayTimelineDraft) -> Void

    @State private var draft: DayTimelineDraft
    @State private var isCustom: Bool
    /// The minutes as typed.
    @State private var typed: String
    @FocusState private var isTyping: Bool
    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    init(
        draft: DayTimelineDraft, day: DayTimeline?, project: Project?, canReschedule: Bool, canResize: Bool,
        keepsDeadline: @escaping (DayTimelineDraft) -> Bool, onSave: @escaping (DayTimelineDraft) -> Void
    ) {
        self.day = day
        self.project = project
        self.canReschedule = canReschedule
        self.canResize = canResize
        self.keepsDeadline = keepsDeadline
        self.onSave = onSave
        _draft = State(initialValue: draft)
        _isCustom = State(
            initialValue: draft.minutes.map { !DayTimelineDraft.minuteChoices.contains($0) } ?? false)
        _typed = State(initialValue: draft.minutes.map { "\($0)" } ?? "")
    }

    private var text: DayTimelineText { DayTimelineText(locale: locale, calendar: calendar) }

    var body: some View {
        NavigationStack {
            Form {
                task
                time
                gaps
                duration
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Time and Duration", tableName: "Timeline"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text("Cancel", tableName: "Timeline")
                    }
                    .accessibilityIdentifier("timeline-editor-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(draft)
                    } label: {
                        Text("Save", tableName: "Timeline")
                    }
                    .disabled(!draft.canSave)
                    .accessibilityIdentifier("timeline-editor-save")
                }
            }
        }
        .typesettingLanguage(locale.language)
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 440, minHeight: 420, idealHeight: 520)
        #endif
    }

    // MARK: - Sections

    /// Which task it is, and what saving does to its deadline.
    private var task: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(taskTitle: draft.task.title, locale: locale)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                if let project { DayTimelineProjectName(project: project) }
            }
            .accessibilityElement(children: .combine)
        } footer: {
            if let deadline = draft.task.deadline {
                Group {
                    if keepsDeadline(draft) {
                        Text("The deadline stays on \(text.day(deadline)).", tableName: "Timeline")
                    } else {
                        Text(
                            "This task repeats, so its deadline moves by the same number of days.",
                            tableName: "Timeline")
                    }
                }
                .accessibilityIdentifier("timeline-editor-deadline")
            }
        }
    }

    private var time: some View {
        Section {
            Toggle(isOn: $draft.hasTime) {
                Text("Time today", tableName: "Timeline")
            }
            .accessibilityIdentifier("timeline-editor-has-time")
            if draft.hasTime {
                picker
                if let minutes = TaskItem.validEstimate(draft.minutes) {
                    LabeledContent {
                        Text(verbatim: text.clock(draft.start.addingTimeInterval(TimeInterval(minutes * 60))))
                            .monospacedDigit()
                    } label: {
                        Text("Ends", tableName: "Timeline")
                    }
                }
            }
        }
        .disabled(!canReschedule)
    }

    @ViewBuilder
    private var picker: some View {
        let label = Text("Starts", tableName: "Timeline")
        // Today only: the task stays on the day the timeline shows.
        if let day, let first = day.day.start(in: calendar), first < day.window.upperBound {
            DatePicker(
                selection: $draft.start, in: first...day.window.upperBound.addingTimeInterval(-60),
                displayedComponents: .hourAndMinute
            ) { label }
            .accessibilityIdentifier("timeline-editor-start")
        } else {
            DatePicker(selection: $draft.start, displayedComponents: .hourAndMinute) { label }
                .accessibilityIdentifier("timeline-editor-start")
        }
    }

    @ViewBuilder
    private var gaps: some View {
        if canReschedule, let gaps = day?.gaps.prefix(Self.shownGaps), !gaps.isEmpty {
            Section {
                ForEach(gaps, id: \.upperBound) { gap in
                    Button {
                        draft.hasTime = true
                        draft.start = gap.lowerBound
                    } label: {
                        LabeledContent {
                            Text(verbatim: text.length(gap))
                        } label: {
                            Text(verbatim: text.interval(gap))
                                .monospacedDigit()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Starts the task then", tableName: "Timeline"))
                }
            } header: {
                Text("Free Time Today", tableName: "Timeline")
            }
        }
    }

    private var duration: some View {
        Section {
            Picker(selection: length) {
                Text("None", tableName: "Timeline").tag(LengthChoice.unset)
                ForEach(DayTimelineDraft.minuteChoices, id: \.self) { minutes in
                    Text(verbatim: text.length(minutes: minutes)).tag(LengthChoice.minutes(minutes))
                }
                Text("Other…", tableName: "Timeline").tag(LengthChoice.custom)
            } label: {
                Text("Duration", tableName: "Timeline")
            }
            .accessibilityIdentifier("timeline-editor-duration")
            if isCustom {
                LabeledContent {
                    // Read while typing: Save must not wait for the field to lose the focus.
                    TextField(text: $typed) {
                        Text("Minutes", tableName: "Timeline")
                    }
                    .onChange(of: typed) { _, typed in draft.typeMinutes(typed) }
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .focused($isTyping)
                    .accessibilityIdentifier("timeline-editor-minutes")
                } label: {
                    Text("Minutes", tableName: "Timeline")
                }
            }
        } footer: {
            if !canResize {
                Text("Encrypted sync does not support this change yet.", tableName: "AccountUnlock")
            } else if isCustom {
                Text("From 1 to \(TaskItem.estimateRange.upperBound) minutes (7 days).", tableName: "Timeline")
            }
        }
        .disabled(!canResize)
    }

    private var length: Binding<LengthChoice> {
        Binding {
            if isCustom { return .custom }
            return draft.minutes.map(LengthChoice.minutes) ?? .unset
        } set: { choice in
            isCustom = choice == .custom
            switch choice {
            case .unset: draft.minutes = nil
            case let .minutes(minutes): draft.minutes = minutes
            case .custom:
                typed = draft.minutes.map { "\($0)" } ?? ""
                isTyping = true
            }
        }
    }
}
