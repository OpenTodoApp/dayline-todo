import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The tasks to edit and pick from, each with the words it comes from (issue #11). Above them is
/// only what the user has to act on: at the largest text sizes one sentence there fills the
/// screen.
struct RambleReview: View {
    static let problemID = "problem"

    let model: RambleModel
    var spoken: AccessibilityFocusState<RambleModel.ReviewStart?>.Binding

    /// The task whose words are marked in the note.
    @State private var markedID: TaskID?
    /// The task whose project and date are open.
    @State private var openID: TaskID?
    @FocusState private var focusedID: TaskID?
    @Environment(\.locale) private var locale
    @Environment(\.accentColorChoice) private var accent

    var body: some View {
        let issues = model.issues
        let targets = model.targets
        let failure = model.notice.flatMap { $0.canRetry ? $0 : nil }
        if model.problem != nil || failure != nil {
            Section {
                if let problem = model.problem { problemRows(problem) }
                if let failure { failureRows(failure) }
            }
            .disabled(model.stage == .saving)
        }
        Section {
            if model.proposals.isEmpty {
                Text("No tasks found. Add your own or change the note.", tableName: "Ramble")
                    .foregroundStyle(.secondaryText)
                    .accessibilityFocused(spoken, equals: .noTasks)
            }
            ForEach(model.proposals) { proposal in
                RambleTaskRow(
                    proposal: proposal, issue: issues[proposal.id], targets: targets,
                    isMarked: markedID == proposal.id, isOpen: openID == proposal.id, model: model,
                    focusedID: $focusedID, spoken: spoken
                ) {
                    markedID = markedID == proposal.id ? nil : proposal.id
                } onOpen: {
                    openID = openID == proposal.id ? nil : proposal.id
                }
                if openID == proposal.id {
                    RambleTaskDetails(proposal: proposal, targets: targets, model: model)
                        .disabled(!model.canEdit(proposal.id))
                }
            }
            if model.canAddTask {
                Button {
                    focusedID = model.addTask()
                } label: {
                    Label {
                        Text("Add Task", tableName: "Ramble")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
                .accessibilityIdentifier("ramble-add-task")
            }
            if let workspace = model.workspace {
                LabeledContent {
                    WorkspaceText.name(of: workspace)
                } label: {
                    Text("Workspace", tableName: "Ramble")
                }
                .accessibilityIdentifier("ramble-workspace")
            }
        } header: {
            Text("Tasks", tableName: "Ramble")
        } footer: {
            footer
        }
        .disabled(model.stage == .saving)
        Section {
            if !model.reviewedText.isEmpty {
                Text(markedText)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("ramble-source")
            }
            if model.canChangeTranscript {
                Button {
                    model.changeTranscript()
                } label: {
                    Text("Change Note", tableName: "Ramble")
                }
                .accessibilityIdentifier("ramble-change-note")
            }
        } header: {
            Text("Note", tableName: "Ramble")
        } footer: {
            if model.canChangeTranscript {
                Text("Changes you made to the tasks are lost.", tableName: "Ramble")
            }
        }
        .disabled(model.stage == .saving)
    }

    @ViewBuilder
    private func problemRows(_ problem: RambleModel.Problem) -> some View {
        RambleMessage(text: RambleWording.problem(problem, locale: locale), isProblem: true)
            .id(Self.problemID)
            .accessibilityIdentifier("ramble-problem")
        if problem == .workspaceChanged || problem == .workspaceGone {
            Button {
                Task { await model.useShownWorkspace() }
            } label: {
                Text("Use Current Workspace", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-use-workspace")
        }
    }

    @ViewBuilder
    private func failureRows(_ failure: RambleModel.Notice) -> some View {
        RambleMessage(text: RambleWording.notice(failure, locale: locale), isProblem: false)
            .accessibilityFocused(spoken, equals: .failure)
            .accessibilityIdentifier("ramble-notice")
        Button {
            model.propose()
        } label: {
            Text("Try Again", tableName: "Ramble")
        }
        .accessibilityIdentifier("ramble-again")
    }

    @ViewBuilder
    private var footer: some View {
        let explanation = model.notice.flatMap { $0.canRetry ? nil : $0 }
        if model.isShortened || model.leftOutCount > 0 || explanation != nil {
            VStack(alignment: .leading, spacing: Spacing.s) {
                if model.isShortened {
                    Text("Only the first \(RambleProposals.limit) tasks are shown.", tableName: "Ramble")
                }
                if model.leftOutCount > 0 {
                    Text(
                        "Left out because the note doesn’t say them: \(model.leftOutCount)", tableName: "Ramble"
                    )
                    .accessibilityIdentifier("ramble-left-out")
                }
                if let explanation {
                    Text(verbatim: RambleWording.notice(explanation, locale: locale))
                        .accessibilityIdentifier("ramble-notice")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The note, with the marked task's words on a tint and underlined, so colour isn't the only
    /// sign.
    private var markedText: AttributedString {
        var text = AttributedString(model.reviewedText)
        if let source = model.proposals.first(where: { $0.id == markedID })?.source,
            let range = Range(source.range, in: text)
        {
            text[range].backgroundColor = accent.dynamicColor.opacity(0.2)
            text[range].underlineStyle = .single
        }
        return text
    }
}

/// One task: whether it is added, its title, where and when it goes, and its words in the note.
private struct RambleTaskRow: View {
    let proposal: RambleProposal
    let issue: RambleProposalIssue?
    let targets: [RambleTarget]
    let isMarked: Bool
    let isOpen: Bool
    let model: RambleModel
    var focusedID: FocusState<TaskID?>.Binding
    var spoken: AccessibilityFocusState<RambleModel.ReviewStart?>.Binding
    let onMark: () -> Void
    let onOpen: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button {
                model.setSelected(!proposal.isSelected, of: proposal.id)
            } label: {
                Image(systemName: proposal.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(proposal.isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondaryText))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Include task: \(proposal.title)", tableName: "Ramble"))
            .accessibilityAddTraits(proposal.isSelected ? .isSelected : [])
            .accessibilityFocused(spoken, equals: .task(proposal.id))
            .accessibilityIdentifier("ramble-include")

            VStack(alignment: .leading, spacing: Spacing.xs) {
                TextField(
                    text: title, prompt: Text("Task", tableName: "Ramble").foregroundColor(.readablePrompt),
                    axis: .vertical
                ) {
                    Text("Task", tableName: "Ramble")
                }
                .labelsHidden()
                .focused(focusedID, equals: proposal.id)
                .onSubmit { focusedID.wrappedValue = nil }
                .accessibilityIdentifier("ramble-title")

                Button(action: onOpen) {
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.xs) {
                        Text(verbatim: place)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    .font(.footnote)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text("Project and date: \(place)", tableName: "Ramble"))
                .accessibilityHint(
                    isOpen
                        ? Text("Hides the project and date", tableName: "Ramble")
                        : Text("Shows the project and date to change them", tableName: "Ramble")
                )
                .accessibilityIdentifier("ramble-details")

                if let issue {
                    Text(verbatim: RambleWording.issue(issue, locale: locale))
                        .font(.footnote)
                        .foregroundStyle(StatusTint(.attention))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("ramble-issue")
                }
                if let source = proposal.source {
                    Button(action: onMark) {
                        Text("From “\(source.text)”", tableName: "Ramble")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(isMarked ? .isSelected : [])
                    .accessibilityHint(Text("Marks these words in the note", tableName: "Ramble"))
                    .accessibilityIdentifier("ramble-from")
                }
            }
        }
        .disabled(!model.canEdit(proposal.id))
    }

    private var title: Binding<String> {
        Binding {
            proposal.title
        } set: { title in
            model.setTitle(title, of: proposal.id)
        }
    }

    /// "Garden · Tomorrow, 15:00".
    private var place: String {
        let due = proposal.due.map {
            DuePresentation(
                due: $0, now: model.currentDate, calendar: calendar, locale: locale, dayStartMinutes: dayStartMinutes
            ).displayText
        }
        return [RambleWording.project(proposal.projectID, in: targets, locale: locale), due]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The project, day, time and time zone of one task, in rows below it.
private struct RambleTaskDetails: View {
    let proposal: RambleProposal
    let targets: [RambleTarget]
    let model: RambleModel

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        Picker(selection: project) {
            Text(verbatim: RambleWording.project(nil, in: targets, locale: locale)).tag(ProjectID?.none)
            if let id = proposal.projectID, !targets.contains(where: { $0.id == id }) {
                Text(verbatim: RambleWording.project(id, in: targets, locale: locale)).tag(ProjectID?.some(id))
            }
            ForEach(targets) { target in
                Text(verbatim: name(of: target)).tag(ProjectID?.some(target.id))
            }
        } label: {
            Text("Project", tableName: "Ramble")
        }
        .accessibilityIdentifier("ramble-project")

        Toggle(isOn: hasDate) {
            Text("Include Date", tableName: "Ramble")
        }
        .accessibilityIdentifier("ramble-date-toggle")
        if let due = proposal.due {
            DatePicker(selection: date(of: due), displayedComponents: .date) {
                Text("Date", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-date")
            Toggle(isOn: hasTime(due)) {
                Text("Include Time", tableName: "Ramble")
            }
            .accessibilityIdentifier("ramble-time-toggle")
            if let time = due.time {
                DatePicker(selection: self.time(time, of: due), displayedComponents: .hourAndMinute) {
                    Text("Time", tableName: "Ramble")
                }
                .accessibilityIdentifier("ramble-time")
                NavigationLink {
                    RambleTimeZoneList(selected: due.timeZoneIdentifier, date: model.currentDate) { zone in
                        set(Due(date: due.date, time: time, timeZoneIdentifier: zone))
                    }
                } label: {
                    LabeledContent {
                        Text(verbatim: zoneName(of: due))
                    } label: {
                        Text("Time Zone", tableName: "Ramble")
                    }
                }
                .accessibilityIdentifier("ramble-time-zone")
            }
        }
    }

    private func name(of target: RambleTarget) -> String {
        let name = StructureNamePresentation.text(.project, target.name, locale: locale)
        guard let parent = target.parentName else { return name }
        return "\(name) (\(StructureNamePresentation.text(.project, parent, locale: locale)))"
    }

    private func zoneName(of due: Due) -> String {
        guard let identifier = due.timeZoneIdentifier else { return RambleWording.floating(locale: locale) }
        return DuePresentation.placeName(ofTimeZone: identifier, locale: locale, at: model.currentDate)
    }

    private func set(_ due: Due?) { model.setDue(due, of: proposal.id) }

    private var project: Binding<ProjectID?> {
        Binding {
            proposal.projectID
        } set: { project in
            model.setProject(project, of: proposal.id)
        }
    }

    private var hasDate: Binding<Bool> {
        Binding {
            proposal.due != nil
        } set: { hasDate in
            set(hasDate ? proposal.due ?? .allDay(model.today) : nil)
        }
    }

    private func date(of due: Due) -> Binding<Date> {
        Binding {
            due.date.instant(in: calendar) ?? model.currentDate
        } set: { date in
            set(Due(date: CalendarDay(date, in: calendar), time: due.time, timeZoneIdentifier: due.timeZoneIdentifier))
        }
    }

    private func hasTime(_ due: Due) -> Binding<Bool> {
        Binding {
            due.time != nil
        } set: { hasTime in
            set(Due(date: due.date, time: hasTime ? due.time ?? WallTime(hour: 9) : nil))
        }
    }

    /// Only hour and minute count, so the picker gets them on a day no clock is changed: the
    /// task's own day may not have that hour here, although it has in the task's time zone.
    private func time(_ time: WallTime, of due: Due) -> Binding<Date> {
        Binding {
            CalendarDay(year: 2026, month: 1, day: 15).instant(at: time, in: calendar) ?? model.currentDate
        } set: { date in
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            let time = WallTime(hour: parts.hour ?? time.hour, minute: parts.minute ?? time.minute)
            set(Due(date: due.date, time: time, timeZoneIdentifier: due.timeZoneIdentifier))
        }
    }
}

/// Every time zone of the system by its city, with a search. The first choice is none: the time
/// then counts wherever the user is.
private struct RambleTimeZoneList: View {
    let selected: String?
    let date: Date
    let onPick: (String?) -> Void

    private struct Zone: Identifiable {
        let id: String
        let city: String
    }

    @State private var zones: [Zone] = []
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    row(RambleWording.floating(locale: locale), zone: nil)
                } footer: {
                    Text("The task keeps this time wherever you are.", tableName: "Ramble")
                }
            }
            Section {
                ForEach(shown) { zone in row(zone.city, zone: zone.id) }
            }
        }
        .searchable(text: $query, prompt: Text("City", tableName: "Ramble"))
        .navigationTitle(Text("Time Zone", tableName: "Ramble"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            guard zones.isEmpty else { return }
            zones = TimeZone.knownTimeZoneIdentifiers
                .map { Zone(id: $0, city: DuePresentation.placeName(ofTimeZone: $0, locale: locale, at: date)) }
                .sorted { $0.city.localizedStandardCompare($1.city) == .orderedAscending }
        }
    }

    private var shown: [Zone] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return zones }
        return zones.filter { $0.city.localizedStandardContains(query) || $0.id.localizedStandardContains(query) }
    }

    private func row(_ name: String, zone: String?) -> some View {
        Button {
            onPick(zone)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: name)
                    if let zone, let offset = offset(of: zone) {
                        Text(verbatim: offset)
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                }
                Spacer()
                if zone == selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(zone == selected ? .isSelected : [])
        .accessibilityIdentifier("ramble-zone-\(zone ?? "none")")
    }

    /// "GMT+2", so two cities of one name can be told apart.
    private func offset(of zone: String) -> String? {
        TimeZone(identifier: zone).map {
            date.formatted(Date.FormatStyle(locale: locale, timeZone: $0).timeZone(.localizedGMT(.short)))
        }
    }
}
