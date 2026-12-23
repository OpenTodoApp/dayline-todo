import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// What the chips open that the screen around them presents: sheets and pushed screens
/// on iPhone, sheets on the Mac.
struct TaskDetailChipActions {
    /// The When picker (iPhone: a sheet; the Mac shows a popover on the chip itself).
    var when: () -> Void = {}
    /// The Deadline sheet (iPhone; the Mac shows a popover on the chip itself).
    var deadline: () -> Void = {}
    /// The Repeat menu's Custom… editor.
    var customRepeat: () -> Void
    /// The Where editor.
    var location: () -> Void
    /// The location reminders (iPhone; the Mac lists them below the chips).
    var reminders: () -> Void = {}
    /// The member picker (iPhone: pushed, issue #159; the Mac shows a menu on the chip).
    var assignee: () -> Void = {}
}

/// The task detail's chips (issue #318; docs/design.md "Task detail"): one wrapping row
/// with the values that are set (``TaskDetailChips``), then the **+** chip that offers the
/// others. The same ``Chip`` as Quick Add's. Each chip opens the property's editor;
/// its × clears it. VoiceOver reads each chip as "<property>, <value>", with Remove as an
/// action where it can be cleared.
///
/// Teams (issue #159): the assignee is a chip of its own, and Assignee is on + while the
/// task is unassigned. In a project the user may only view, every chip but the reminders
/// is off (owner decision Q6; ``TaskDetailChips/isEditable(_:)``).
struct TaskDetailChipRow: View {
    let task: TaskItem
    let chips: TaskDetailChips
    let model: TaskDetailModel
    let actions: TaskDetailChipActions
    /// Whether location reminders are chips (iPhone). The Mac lists them in sections of
    /// their own below, with their editor.
    var showsReminders = true
    #if os(macOS)
    /// The When popover: the inspector opens it for Schedule › Pick Date….
    @Binding var isPickingWhen: Bool
    #endif

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    /// Regular on the open iPhone Duo: the chips carry their property's name there.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    /// The account's day start: "Today" is the Today list's.
    @Environment(\.accountDayStartMinutes) private var dayStartMinutes
    /// The snapshot tests' fixed time (issue #252); `nil` in the app.
    @Environment(\.fixedNow) private var fixedNow
    @Environment(\.colorScheme) private var colorScheme
    /// Shared properties need an explicit disclosure path.
    @Environment(\.isEncryptedSession) private var isEncryptedSession
    /// The accent the user chose (issue #296): the When chip's tint.
    @Environment(\.accentColorChoice) private var accent
    /// Weekend's day (``WhenPreferences``), as the When picker reads it.
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default
    #if os(macOS)
    @State private var isPickingDeadline = false
    #endif

    var body: some View {
        QuickAddChipLayout(spacing: 8) {
            ForEach(shownChips) { chip in
                view(for: chip)
                    .disabled(!chips.isEditable(chip) || !canChange(chip.property))
                    #if os(iOS)
                    .pointerHighlight(cornerRadius: 22)
                    #endif
            }
            addChip
                #if os(iOS)
                .pointerHighlight(cornerRadius: 22)
                #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        // On the row, not on a chip: + opens them before the chip exists.
        .popover(isPresented: $isPickingWhen, arrowEdge: .bottom) { whenPopover }
        .popover(isPresented: $isPickingDeadline, arrowEdge: .bottom) { deadlinePopover }
        #endif
    }

    /// Wide layouts (the Mac inspector, the open iPhone Duo: a regular horizontal size
    /// class) name the property on the chip, "When · Wed 18:00" (owner decision of
    /// 2026-12-10); the iPhone shows the bare value.
    private var isWide: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    /// What a chip shows: the value, or "When · Wed 18:00" on a wide layout.
    private func title(_ property: Text, _ value: Text) -> Text {
        isWide ? Text("\(property) · \(value)", tableName: "TaskDetail") : value
    }

    /// The label of a chip whose value is shown as it is (`verbatim`): its words stay
    /// whole where they fit (``WholeWordsChipLabel``, issue #341). A wide layout's title
    /// is a localized text, so it gets the plain label.
    @ViewBuilder
    private func valueLabel(_ property: Text, verbatim value: String, symbol: String, symbolStyle: Color)
        -> some View
    {
        if isWide {
            ChipLabel(title: title(property, Text(verbatim: value)), symbol: symbol, symbolStyle: symbolStyle)
        } else {
            WholeWordsChipLabel(value: value, symbol: symbol, symbolStyle: symbolStyle)
        }
    }

    private func canChange(_ property: TaskDetailProperty) -> Bool {
        EncryptedSession.canChange(property, isEncrypted: isEncryptedSession, isShared: model.isInSharedProject)
    }

    private var shownChips: [TaskDetailChips.Chip] {
        chips.chips.filter { showsReminders || $0.property != .reminder }
    }

    // MARK: - One chip

    @ViewBuilder
    private func view(for chip: TaskDetailChips.Chip) -> some View {
        let clear = clearAction(for: chip)
        switch chip {
        case let .when(when):
            whenChip(when, clear: clear)
        case let .deadline(deadline):
            deadlineChip(deadline, clear: clear)
        case let .repeat(choices):
            Chip(tint: .purple, clear: clear) {
                Menu {
                    repeatItems(choices)
                } label: {
                    ChipLabel(
                        title: title(Text("Repeat", tableName: "Repeat"), choices.valueText(locale: locale)),
                        symbol: "repeat", symbolStyle: .purple)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Repeat", tableName: "Repeat"), value: choices.valueText(locale: locale),
                    identifier: "task-detail-repeat", clear: clear,
                    hint: Text("Opens the repeat choices", tableName: "Repeat")
                )
                .disabled(!task.canEditRepeat)
            }
        case let .assignee(assignment):
            assigneeChip(assignment, clear: clear)
        case let .priority(level):
            let tint = TaskDetailPriorityText.tint(level, accent: accent.dynamicColor, colorScheme: colorScheme)
            // The flag in the accent's text colour (issue #413); the fill stays the tint.
            let flag = TaskDetailPriorityText.tint(level, accent: accent.textDynamicColor, colorScheme: colorScheme)
            Chip(tint: tint, clear: clear) {
                Menu {
                    priorityPicker
                } label: {
                    ChipLabel(
                        title: title(Text("Priority", tableName: "TaskDetail"), TaskDetailPriorityText.name(level)),
                        symbol: "flag.fill", symbolStyle: flag)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Priority", tableName: "TaskDetail"),
                    value: TaskDetailPriorityText.name(level), identifier: "task-detail-priority", clear: clear)
            }
        case let .label(label):
            Chip(tint: .teal, clear: clear) {
                Menu {
                    labelToggles
                } label: {
                    valueLabel(
                        Text("Labels", tableName: "TaskDetail"), verbatim: StructureNamePresentation.text(.label, label.name, locale: locale),
                        symbol: "tag",
                        symbolStyle: .primary)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Labels", tableName: "TaskDetail"),
                    value: Text(verbatim: StructureNamePresentation.text(.label, label.name, locale: locale)),
                    identifier: "task-detail-label-chip-\(label.id.rawValue)", clear: clear)
            }
        case let .location(location):
            Chip(tint: .blue, clear: clear) {
                Menu {
                    locationItems(location)
                } label: {
                    if case let .location(place) = location {
                        valueLabel(
                            Text("Where", tableName: "TaskDetail"), verbatim: place.title,
                            symbol: "mappin.and.ellipse", symbolStyle: .blue)
                    } else {
                        ChipLabel(
                            title: title(Text("Where", tableName: "TaskDetail"), locationText(location)),
                            symbol: "mappin.and.ellipse", symbolStyle: .blue)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Where", tableName: "TaskDetail"), value: locationText(location),
                    identifier: "task-detail-where", clear: clear)
            }
        case let .locationReminder(reminder):
            let reminderTitle = LocationReminderText.titleString(reminder, locale: locale)
            let text = Text(verbatim: reminderTitle)
            Chip(tint: .purple, clear: clear) {
                Button(action: actions.reminders) {
                    valueLabel(
                        Text("Reminder", tableName: "TaskDetail"), verbatim: reminderTitle, symbol: "bell",
                        symbolStyle: .purple)
                }
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Reminder", tableName: "TaskDetail"), value: text,
                    identifier: "task-detail-reminder-\(reminder.id.rawValue)", clear: clear)
            }
        case let .otherReminders(count):
            let text = Text("Other reminders: \(count)", tableName: "TaskDetail")
            Chip(tint: .purple, clear: nil) {
                Button(action: actions.reminders) {
                    ChipLabel(
                        title: title(Text("Reminder", tableName: "TaskDetail"), text), symbol: "bell",
                        symbolStyle: .purple)
                }
                .buttonStyle(.plain)
                .chipControl(
                    property: Text("Reminder", tableName: "TaskDetail"), value: text,
                    identifier: "task-detail-reminder-other", clear: nil)
            }
        }
    }

    /// The ×, where the chip can be cleared here: "Remove Deadline", "Remove Errands".
    private func clearAction(for chip: TaskDetailChips.Chip) -> ChipClear? {
        guard chips.canClear(chip), canChange(chip.property) else { return nil }
        let model = model
        let calendar = calendar
        let name: String
        switch chip {
        case let .label(label): name = StructureNamePresentation.text(.label, label.name, locale: locale)
        case let .locationReminder(reminder): name = LocationReminderText.titleString(reminder, locale: locale)
        default: name = propertyName(chip.property)
        }
        return ChipClear(
            label: Text("Remove \(name)", tableName: "TaskDetail"),
            identifier: "task-detail-clear-\(chip.id)",
            action: { Task { await model.clear(chip, calendar: calendar) } })
    }

    /// The property's name, for "Remove …".
    private func propertyName(_ property: TaskDetailProperty) -> String {
        switch property {
        case .when: String(localized: "When", table: "TaskDetail", locale: locale)
        case .deadline: String(localized: "Deadline", table: "TaskDetail", locale: locale)
        case .repeat: String(localized: "Repeat", table: "Repeat", locale: locale)
        case .priority: String(localized: "Priority", table: "TaskDetail", locale: locale)
        case .assignee: String(localized: "Assignee", table: "Teams", locale: locale)
        case .labels: String(localized: "Labels", table: "TaskDetail", locale: locale)
        case .location: String(localized: "Where", table: "TaskDetail", locale: locale)
        case .reminder: String(localized: "Reminder", table: "TaskDetail", locale: locale)
        }
    }

    // MARK: - When

    private func whenChip(_ when: TaskDetailWhen, clear: ChipClear?) -> some View {
        let value = whenValue(when)
        return Chip(tint: value.isOverdue ? .red : accent.dynamicColor, clear: clear) {
            Button {
                #if os(macOS)
                isPickingWhen = true
                #else
                actions.when()
                #endif
            } label: {
                ChipLabel(
                    title: title(Text("When", tableName: "TaskDetail"), value.text), symbol: whenSymbol(when),
                    symbolStyle: .accentText)
            }
            .buttonStyle(.plain)
            .chipControl(
                property: Text("When", tableName: "TaskDetail"), value: value.spoken, identifier: "task-detail-when",
                clear: clear, hint: Text("Opens the When picker", tableName: "TaskDetail"))
        }
    }

    private func whenSymbol(_ when: TaskDetailWhen) -> String {
        switch when {
        case .someday: WhenChoice.someday.symbolName
        case .thisEvening: WhenChoice.thisEvening.symbolName
        default: "calendar"
        }
    }

    private var planner: WhenPlanner {
        WhenPlanner(now: fixedNow ?? Date(), calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    private func whenValue(_ when: TaskDetailWhen) -> (text: Text, spoken: Text, isOverdue: Bool) {
        switch when {
        case .noDate:
            let text = Text("No Date", tableName: "TaskDetail")
            return (text, text, false)
        case .someday:
            let text = Text("Someday", tableName: "TaskDetail")
            return (text, text, false)
        case .thisEvening:
            let text = Text("This Evening", tableName: "TaskDetail")
            return (text, text, false)
        case let .starts(day):
            return (
                Text("Starts \(planner.shortDate(day, locale: locale))", tableName: "TaskDetail"),
                Text("Starts \(planner.longDate(day, locale: locale))", tableName: "TaskDetail"), false
            )
        case let .due(due):
            let presentation = DuePresentation(
                due: due, now: fixedNow ?? Date(), calendar: calendar, locale: locale, isCompleted: task.isCompleted,
                dayStartMinutes: dayStartMinutes)
            return (
                Text(verbatim: presentation.displayText), Text(verbatim: presentation.accessibilityLabel),
                presentation.isOverdue
            )
        }
    }

    // MARK: - Assignee (issue #159)

    private func assigneeChip(_ assignment: TaskAssignment, clear: ChipClear?) -> some View {
        // The name with the role in the task's project, shown and read (issue #397): who
        // the assignee is stays clear without their picture.
        let member = model.assigneeMember
        let value = TeamText.nameAndRole(of: assignment.assignee, role: member?.role)
        return Chip(tint: .indigo, clear: clear) {
            #if os(macOS)
            Menu {
                assigneePicker(assignment)
            } label: {
                assigneeLabel(member, value: value)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .chipControl(property: TeamText.assignee, value: value, identifier: "task-detail-assignee", clear: clear)
            #else
            Button(action: actions.assignee) {
                assigneeLabel(member, value: value)
            }
            .buttonStyle(.plain)
            .chipControl(property: TeamText.assignee, value: value, identifier: "task-detail-assignee", clear: clear)
            #endif
        }
    }

    /// The Assignee chip's label: the assignee's picture or initial in the symbol's place
    /// (issue #397), the person symbol for an unassigned task.
    @ViewBuilder
    private func assigneeLabel(_ member: ProjectMember?, value: Text) -> some View {
        if let member {
            ChipIconLabel(title: title(TeamText.assignee, value)) {
                PersonAvatar(userID: member.id, name: member.name, diameter: 18, maximumDiameter: 24)
            }
        } else {
            ChipLabel(title: title(TeamText.assignee, value), symbol: "person.crop.circle", symbolStyle: .indigo)
        }
    }

    #if os(macOS)
    /// The member picker (issue #159, T4): Unassigned, You, then the other members of the
    /// task's shared project with their role; in a personal project only You, with the note
    /// that says so below (as the iPhone's list footer, issue #334). A choice saves at once
    /// with undo; the server checks it, and a refusal (`not_a_member`) shows in the list's
    /// banner.
    @ViewBuilder
    private func assigneePicker(_ assignment: TaskAssignment) -> some View {
        assigneeChoices(assignment)
        if !model.isInSharedProject {
            Divider()
            TeamText.personalScope
        }
    }

    private func assigneeChoices(_ assignment: TaskAssignment) -> some View {
        let me = model.team?.team.me
        return Picker(selection: assigneeSelection(assignment, me: me)) {
            TeamText.name(of: .nobody)
                .tag(UserID?.none)
            ForEach(assignment.members) { member in
                memberName(member, me: me, showsRole: assignment.canAssignOthers)
                    .tag(UserID?.some(member.id))
            }
            if case let .someoneElse(id) = assignment.assignee,
                !assignment.members.contains(where: { $0.id == id })
            {
                // Someone this copy has no name for: kept as the current choice.
                TeamText.name(of: assignment.assignee)
                    .tag(UserID?.some(id))
            }
        } label: {
            TeamText.assignee
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("task-assignee-picker")
    }

    private func memberName(_ member: ProjectMember, me: UserID?, showsRole: Bool) -> Text {
        let name = TeamText.name(of: member, me: me)
        guard showsRole, let role = TeamText.role(member.role) else { return name }
        return Text("\(name) (\(role))", tableName: "Teams")
    }

    private func assigneeSelection(_ assignment: TaskAssignment, me: UserID?) -> Binding<UserID?> {
        let model = model
        let current: UserID? =
            switch assignment.assignee {
            case .nobody: nil
            case .you: me
            case let .member(member): member.id
            case let .someoneElse(id): id
            }
        return Binding {
            current
        } set: { user in
            guard user != current else { return }
            Task { await model.assign(to: user) }
        }
    }
    #endif

    // MARK: - Deadline

    private func deadlineChip(_ deadline: TaskDetailDeadline, clear: ChipClear?) -> some View {
        // The row's words, without "Deadline" ("Passed yesterday", "In 3 days", "Sat 14
        // Mar"): one source for the row and the detail (design review D-6).
        let presentation = DeadlinePresentation(
            deadline: deadline.day, today: deadline.today, calendar: calendar, locale: locale,
            isCompleted: task.isCompleted)
        let value = presentation.shortText ?? presentation.text
        let visibleValue = presentation.chipText(locale: locale, accessibilitySize: dynamicTypeSize.isAccessibilitySize)
        return Chip(tint: presentation.isPassed ? .red : .orange, clear: clear) {
            Button {
                #if os(macOS)
                isPickingDeadline = true
                #else
                actions.deadline()
                #endif
            } label: {
                ChipLabel(
                    title: title(Text("Deadline", tableName: "TaskDetail"), Text(verbatim: visibleValue)),
                    symbol: "flag.checkered", symbolStyle: StatusTint(.attention))
            }
            .buttonStyle(.plain)
            .chipControl(
                property: Text("Deadline", tableName: "TaskDetail"), value: Text(verbatim: value),
                identifier: "task-detail-deadline", clear: clear,
                hint: Text("Opens the deadline picker", tableName: "TaskDetail"))
        }
    }

    // MARK: - Menus

    @ViewBuilder
    private func repeatItems(_ choices: RepeatChoices) -> some View {
        let model = model
        let calendar = calendar
        RepeatMenuItems(
            choices: choices,
            onChoose: { rule in Task { await model.setRepeat(rule, calendar: calendar) } },
            onCustom: actions.customRepeat)
    }

    private var priorityPicker: some View {
        let model = model
        let selection = Binding(get: { task.priority }, set: { level in Task { await model.setPriority(level) } })
        return Picker(selection: selection) {
            ForEach(TaskDetailRows.priorityLevels, id: \.self) { level in
                Label {
                    TaskDetailPriorityText.name(level)
                } icon: {
                    Image(systemName: TaskDetailPriorityText.symbol(level))
                }
                .tag(level)
            }
        } label: {
            Text("Priority", tableName: "TaskDetail")
        }
        .pickerStyle(.inline)
    }

    /// Every label, on or off; a choice saves at once.
    private var labelToggles: some View {
        let model = model
        return ForEach(model.labelOptions) { label in
            Toggle(
                isOn: Binding(
                    get: { task.labelIDs.contains(label.id) },
                    set: { isOn in Task { await model.setLabel(label.id, isOn: isOn) } })
            ) {
                Text(verbatim: StructureNamePresentation.text(.label, label.name, locale: locale))
            }
            .accessibilityIdentifier("task-detail-label-\(label.id.rawValue)")
        }
    }

    @ViewBuilder
    private func locationItems(_ location: TaskDetailWhere) -> some View {
        if task.canEditLocation {
            Button(action: actions.location) {
                Text("Edit Location…", tableName: "TaskDetail")
            }
            .accessibilityIdentifier("task-detail-edit-location")
        }
        // Only for a location with a point on the map or an address (issue #93). The link
        // is opened on this device (``MapsLink``); nothing is sent to the OpenTodo server
        // or any other server by Dayline.
        if let mapsURL = location.mapsURL {
            Button {
                openURL(mapsURL)
            } label: {
                Label {
                    Text("Open in Maps", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "map")
                }
            }
            .accessibilityIdentifier("task-detail-open-in-maps")
        }
    }

    private func locationText(_ location: TaskDetailWhere) -> Text {
        switch location {
        case .none: Text("None", tableName: "TaskDetail")
        case .encrypted: Text("Encrypted", tableName: "TaskDetail")
        case .unreadable: Text("Can't be read on this device", tableName: "TaskDetail")
        case let .location(location): Text(verbatim: location.title)
        }
    }

    // MARK: - +

    /// The + chip: the properties without a chip (``TaskDetailChips/addable``).
    @ViewBuilder
    private var addChip: some View {
        let addable = EncryptedSession.addable(
            chips.addable.filter { showsReminders || $0 != .reminder }, isEncrypted: isEncryptedSession,
            isShared: model.isInSharedProject)
        if !addable.isEmpty {
            Chip(tint: nil, clear: nil) {
                Menu {
                    ForEach(addable) { property in
                        addItem(property)
                    }
                } label: {
                    ChipLabel(
                        title: Text("Add", tableName: "TaskDetail"), symbol: "plus", symbolStyle: .secondaryTextOnFill)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Add", tableName: "TaskDetail"))
                .accessibilityHint(addHint(addable))
                .accessibilityIdentifier("task-detail-add-property")
            }
        }
    }

    /// For an encrypted account, name exactly the choices still available in the menu.
    private func addHint(_ addable: [TaskDetailProperty]) -> Text {
        if isEncryptedSession {
            return Text(verbatim: addable.map(propertyName).formatted(.list(type: .and).locale(locale)))
        }
        if addable.contains(.assignee) {
            return Text(
                "Adds a date, deadline, repeat rule, priority, label, location, reminder or assignee",
                tableName: "TaskDetail")
        }
        return Text(
            "Adds a date, deadline, repeat rule, priority, label, location or reminder", tableName: "TaskDetail")
    }

    @ViewBuilder
    private func addItem(_ property: TaskDetailProperty) -> some View {
        switch property {
        case .when:
            Button {
                #if os(macOS)
                isPickingWhen = true
                #else
                actions.when()
                #endif
            } label: {
                Label {
                    Text("When", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "calendar")
                }
            }
            .accessibilityIdentifier("task-detail-add-when")
        case .deadline:
            Button {
                #if os(macOS)
                isPickingDeadline = true
                #else
                actions.deadline()
                #endif
            } label: {
                Label {
                    Text("Deadline", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "flag.checkered")
                }
            }
            .accessibilityIdentifier("task-detail-add-deadline")
        case .repeat:
            if let choices = model.repeatChoices(calendar: calendar) {
                Menu {
                    repeatItems(choices)
                } label: {
                    Label {
                        Text("Repeat", tableName: "Repeat")
                    } icon: {
                        Image(systemName: "repeat")
                    }
                }
                .accessibilityIdentifier("task-detail-add-repeat")
            }
        case .priority:
            Menu {
                priorityPicker
            } label: {
                Label {
                    Text("Priority", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "flag")
                }
            }
            .accessibilityIdentifier("task-detail-add-priority")
        case .assignee:
            #if os(macOS)
            if let assignment = model.assignment {
                Menu {
                    assigneePicker(assignment)
                } label: {
                    Label {
                        TeamText.assignee
                    } icon: {
                        Image(systemName: "person.crop.circle")
                    }
                }
                .accessibilityIdentifier("task-detail-add-assignee")
            }
            #else
            Button(action: actions.assignee) {
                Label {
                    TeamText.assignee
                } icon: {
                    Image(systemName: "person.crop.circle")
                }
            }
            .accessibilityIdentifier("task-detail-add-assignee")
            #endif
        case .labels:
            Menu {
                labelToggles
            } label: {
                Label {
                    Text("Labels", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "tag")
                }
            }
            .accessibilityIdentifier("task-detail-add-labels")
        case .location:
            Button(action: actions.location) {
                Label {
                    Text("Where", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "mappin.and.ellipse")
                }
            }
            .accessibilityIdentifier("task-detail-add-location")
        case .reminder:
            Button(action: actions.reminders) {
                Label {
                    Text("Reminder", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "bell")
                }
            }
            .accessibilityIdentifier("task-detail-add-reminder")
        }
    }

    // MARK: - Mac popovers

    #if os(macOS)
    private var whenPopover: some View {
        let model = model
        let calendar = calendar
        let weekend = weekend
        return WhenPickerView(mode: .tasks([task]), style: .popover) { choice, time in
            isPickingWhen = false
            Task { await model.applyWhen(choice, time: time, calendar: calendar, weekend: weekend) }
        } onCancel: {
            isPickingWhen = false
        }
    }

    private var deadlinePopover: some View {
        let model = model
        return DeadlinePopover(deadline: task.deadline) { day in
            isPickingDeadline = false
            Task { await model.setDeadline(day) }
        }
    }
    #endif
}

/// The priority's words, symbol and colour in the task detail.
enum TaskDetailPriorityText {
    /// "Priority 1" … "Priority 3", "No Priority".
    static func name(_ level: Int) -> Text {
        level == TaskItem.defaultPriority
            ? Text("No Priority", tableName: "TaskDetail")
            : Text("Priority \(level)", tableName: "TaskDetail")
    }

    static func symbol(_ level: Int) -> String {
        level == TaskItem.defaultPriority ? "flag" : "flag.fill"
    }

    /// As in Quick Add: red for 1, the design system's priority orange for 2
    /// (``PriorityTint``), the accent the user chose for 3 (docs/ux-concept.md §4.4).
    /// Always with words.
    static func tint(_ level: Int, accent: Color, colorScheme: ColorScheme) -> Color {
        switch level {
        case 1: .red
        case 2: PriorityTint.color(.orange, colorScheme: colorScheme)
        default: accent
        }
    }
}

extension View {
    /// The chip's control as VoiceOver reads it: "<property>, <value>", with Remove as an
    /// action where the chip can be cleared. Voice Control takes the value first, which is
    /// what a chip shows on iPhone ("Tap Tomorrow"), then the property ("Tap When",
    /// issue #413).
    fileprivate func chipControl(
        property: Text, value: Text, identifier: String, clear: ChipClear?, hint: Text? = nil
    ) -> some View {
        self
            .accessibilityLabel(property)
            .accessibilityValue(value)
            .accessibilityInputLabels([value, property])
            .accessibilityHint(hint ?? Text(verbatim: ""))
            .accessibilityActions {
                if let clear {
                    Button(action: clear.action) {
                        clear.label
                    }
                }
            }
            .accessibilityIdentifier(identifier)
    }
}

#if os(macOS)
/// The Mac's Deadline popover (issue #318): Today, Tomorrow and Next Week, a calendar, and
/// No Deadline when the task has one. A choice applies at once and closes it.
private struct DeadlinePopover: View {
    let deadline: CalendarDay?
    let onPick: (CalendarDay?) -> Void

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// The account's day start and week start: the When picker's days (issue #218).
    @Environment(\.repository) private var repository
    @Environment(\.fixedNow) private var fixedNow
    @State private var weekStart = WhenWeekStart.system

    private var planner: WhenPlanner {
        WhenPlanner(
            now: fixedNow ?? Date(), calendar: calendar, weekStart: weekStart,
            dayStartMinutes: repository.dayStartMinutes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(TaskDetailDeadlineChoice.allCases) { choice in
                let day = choice.day(in: planner)
                Button {
                    onPick(day)
                } label: {
                    LabeledContent {
                        Text(verbatim: planner.shortDate(day, locale: locale))
                    } label: {
                        Label {
                            Text(LocalizedStringKey(choice.titleKey), tableName: "TaskDetail")
                        } icon: {
                            Image(systemName: choice.whenChoice.symbolName)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("deadline-choice-\(choice.rawValue)")
            }
            DatePicker(
                selection: Binding(
                    get: { noon(of: deadline ?? planner.today) },
                    set: { onPick(CalendarDay($0, in: calendar)) }),
                displayedComponents: .date
            ) {
                Text("Date", tableName: "TaskDetail")
            }
            .datePickerStyle(.graphical)
            .labelsHidden()
            if deadline != nil {
                Button(role: .destructive) {
                    onPick(nil)
                } label: {
                    Text("No Deadline", tableName: "TaskDetail")
                }
                .accessibilityIdentifier("deadline-choice-none")
            }
        }
        .padding()
        .frame(minWidth: 260)
        .accessibilityIdentifier("deadline-picker")
        .task { for await value in repository.weekStart() { weekStart = value } }
    }

    /// Noon of `day`, so the calendar shows the same day in every zone change.
    private func noon(of day: CalendarDay) -> Date {
        day.instant(in: calendar) ?? Date()
    }
}
#endif

/// Shared by the phone, iPad and Mac details. The supplied title is plain text.
/// A link always shows its own destination, even when the title names another site. A place
/// in another app is a link only when the account's list allows it (docs/app-links.md).
struct TaskOriginRow: View {
    let origin: TaskOrigin

    @Environment(\.appLinks) private var appLinks

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Origin")
                .font(.caption)
                .foregroundStyle(.secondary)
            switch origin {
            case .absent:
                EmptyView()
            case .encrypted:
                Label("Encrypted origin", systemImage: "lock")
                    .foregroundStyle(.secondary)
            case let .source(source):
                if let url = source.webURL, let host = url.host {
                    Link(destination: url) {
                        VStack(alignment: .leading, spacing: 2) {
                            if source.title != nil || source.reference != nil {
                                label(source)
                            }
                            Label {
                                Text(verbatim: host)
                            } icon: {
                                Image(systemName: "arrow.up.right.square")
                            }
                        }
                    }
                } else if let link = source.appLink {
                    appLink(link, of: source)
                } else {
                    label(source)
                }
            }
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("task-origin")
    }

    /// Someone else can have written the origin, so the address stands under its title, and
    /// ``AppLinkActions/open`` asks before anything opens.
    @ViewBuilder private func appLink(_ link: AppLink, of source: TaskOrigin.Source) -> some View {
        if appLinks.settings.allows(link) {
            Button {
                appLinks.open(link)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    label(source)
                    Label {
                        Text(verbatim: link.address)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .environment(\.layoutDirection, .leftToRight)
                    } icon: {
                        Image(systemName: "arrow.up.forward.app")
                    }
                }
                .multilineTextAlignment(.leading)
                .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityRemoveTraits(.isButton)
            .accessibilityAddTraits(.isLink)
            .accessibilityHint(Text("Opens in another app", tableName: "AppLinks"))
            .accessibilityIdentifier("task-origin-app-link")
        } else {
            VStack(alignment: .leading, spacing: 2) { label(source) }
                #if os(macOS)
                .help(Text(verbatim: link.address))
                #endif
        }
    }

    @ViewBuilder private func label(_ source: TaskOrigin.Source) -> some View {
        if let title = source.title {
            Text(verbatim: title)
                .lineLimit(3)
        }
        if let reference = source.reference, reference != source.title {
            Text(verbatim: reference)
                .lineLimit(2)
        } else if source.title == nil {
            switch source.kind {
            case .email: Text("Email")
            case .import: Text("Import")
            case .issue: Text("Issue")
            case .form: Text("Form")
            case .note: Text("Note")
            case .obsidian: Text(verbatim: "Obsidian")
            case .url: Text("Link")
            }
        }
    }
}
