import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The words of a location reminder, shared by the iPhone's Reminder row and reminders
/// screen and the Mac inspector (`TaskDetail` table).
enum LocationReminderText {
    /// The symbol of a direction (design review R-1): someone walking up to a door, or
    /// away from it. `location.slash` meant "location off".
    static func symbol(_ direction: TaskDetailLocationReminder.Direction) -> String {
        direction == .arrive ? "figure.walk.arrival" : "figure.walk.departure"
    }

    /// "When I arrive at Post office", "When I leave", ….
    static func title(direction: TaskDetailLocationReminder.Direction, placeName: String?) -> Text {
        switch (direction, placeName) {
        case let (.arrive, name?): Text("When I arrive at \(name)", tableName: "TaskDetail")
        case let (.leave, name?): Text("When I leave \(name)", tableName: "TaskDetail")
        case (.arrive, nil): Text("When I arrive", tableName: "TaskDetail")
        case (.leave, nil): Text("When I leave", tableName: "TaskDetail")
        }
    }

    /// The reminder's title as a string, in `locale`: shown verbatim so its words can be
    /// kept whole, and joined with other lines in the Reminder row's value.
    static func titleString(_ reminder: TaskDetailLocationReminder, locale: Locale) -> String {
        switch (reminder.direction, reminder.placeName) {
        case let (.arrive, name?): String(localized: "When I arrive at \(name)", table: "TaskDetail", locale: locale)
        case let (.leave, name?): String(localized: "When I leave \(name)", table: "TaskDetail", locale: locale)
        case (.arrive, nil): String(localized: "When I arrive", table: "TaskDetail", locale: locale)
        case (.leave, nil): String(localized: "When I leave", table: "TaskDetail", locale: locale)
        }
    }

    /// The state in words; an armed reminder also says its radius ("Armed · Within
    /// 150 m").
    static func stateString(_ reminder: TaskDetailLocationReminder, locale: Locale) -> String {
        switch reminder.state {
        case .armed:
            let armed = String(localized: "Armed", table: "TaskDetail", locale: locale)
            guard let radius = reminder.radiusMeters else { return armed }
            let within = distance(radius, locale: locale)
            return armed + " · " + String(localized: "Within \(within)", table: "TaskDetail", locale: locale)
        case .dismissed:
            return String(localized: "Dismissed", table: "TaskDetail", locale: locale)
        case .taskDone:
            return String(localized: "Not armed: the task is done", table: "TaskDetail", locale: locale)
        case .noLocation:
            return String(localized: "Not armed: the task has no location", table: "TaskDetail", locale: locale)
        case .noPoint:
            return String(
                localized: "Not armed: the location has no point on the map", table: "TaskDetail", locale: locale)
        case .invalid:
            return String(localized: "Not armed", table: "TaskDetail", locale: locale)
        }
    }

    /// "150 m", "1 km": metres below a kilometre, else kilometres, as upstream's presets
    /// read.
    static func distance(_ meters: Int, locale: Locale) -> String {
        let measurement =
            meters < 1_000
            ? Measurement(value: Double(meters), unit: UnitLength.meters)
            : Measurement(value: Double(meters) / 1_000, unit: UnitLength.kilometers)
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale))
    }
}

/// The location reminders of a task, as sections of a form (issue #93; docs/design.md
/// "Where and location reminders"): each reminder with **Edit…**, **Arm Again** (when
/// dismissed) and **Delete**, then **At a Place** with **When I arrive** and **When I
/// leave**, which open the reminder form.
///
/// Location reminders fire on the device that watches them: on iPhone and iPad the footer
/// says they fire on this device while Location Reminders is on (the catalog's English and
/// German texts), on the Mac "Fires on your iPhone".
///
/// The form opens through `form`: the screen that holds the sections presents it with
/// ``SwiftUI/View/locationReminderForm(_:placeName:actions:)`` on its whole form, because
/// a sheet attached to a section inside a form is not reliably presented.
///
/// In an encrypted session the reminders only show, and the footer says why
/// (``EncryptedSession``).
struct LocationReminderSections: View {
    let reminders: TaskDetailReminders
    let actions: WhereActions
    @Binding var form: LocationReminderFormRequest?
    /// Shows **Add a Location…** when the task needs a location with a point first.
    let onAddLocation: (() -> Void)?
    /// The "Location Reminders" heading over the reminders: off where the screen's title
    /// already says it (the iPhone's reminders screen, design review R-2).
    var showsHeading = true

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    var body: some View {
        if !reminders.location.isEmpty {
            Section {
                ForEach(reminders.location) { reminder in
                    row(reminder)
                }
            } header: {
                if showsHeading {
                    WhereSectionHeader("Location Reminders")
                }
            } footer: {
                if reminders.otherCount > 0 {
                    Text("Other reminders are changed in the OpenTodo web app.", tableName: "TaskDetail")
                }
            }
        }
        addSection
    }

    // MARK: - A reminder

    /// The reminder with its actions, where it can be changed.
    @ViewBuilder
    private func row(_ reminder: TaskDetailLocationReminder) -> some View {
        let identifier = "location-reminder-\(reminder.id.rawValue)"
        if isEncryptedSession {
            rowContent(reminder)
                .accessibilityIdentifier(identifier)
        } else {
            rowContent(reminder)
                .contextMenu { menuItems(reminder) }
                #if os(iOS)
                .swipeActions {
                    Button(role: .destructive) {
                        actions.removeReminder(reminder.id)
                    } label: {
                        Text("Delete", tableName: "TaskDetail")
                    }
                }
                #endif
                .accessibilityIdentifier(identifier)
        }
    }

    /// Symbol, title and state, with the menu at the end. At accessibility text sizes
    /// the symbol and the menu share the first line and the text takes the whole width
    /// below them, its words kept whole (issue #268).
    @ViewBuilder
    private func rowContent(_ reminder: TaskDetailLocationReminder) -> some View {
        let symbol = Image(systemName: LocationReminderText.symbol(reminder.direction))
            .foregroundStyle(.purple)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        symbol
                            .accessibilityHidden(true)
                        Spacer(minLength: 8)
                        if !isEncryptedSession { menu(reminder) }
                    }
                    reminderText(reminder)
                        .accessibilityElement(children: .combine)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Label {
                        reminderText(reminder)
                    } icon: {
                        symbol
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if !isEncryptedSession { menu(reminder) }
                }
            }
        }
    }

    /// The reminder's title and, below it, its state.
    private func reminderText(_ reminder: TaskDetailLocationReminder) -> some View {
        let title = LocationReminderText.titleString(reminder, locale: locale)
        let state = LocationReminderText.stateString(reminder, locale: locale)
        return VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .keepsWordsWhole(title)
            Text(verbatim: state)
                .keepsWordsWhole(state)
                .font(.footnote)
                .foregroundStyle(.secondaryText)
        }
    }

    private func menu(_ reminder: TaskDetailLocationReminder) -> some View {
        Menu {
            menuItems(reminder)
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel(Text("Edit…", tableName: "TaskDetail"))
        }
        .menuIndicator(.hidden)
        .buttonStyle(.borderless)
        .fixedSize()
    }

    @ViewBuilder
    private func menuItems(_ reminder: TaskDetailLocationReminder) -> some View {
        if reminder.canEdit {
            Button {
                form = LocationReminderFormRequest(
                    reminderID: reminder.id, draft: LocationReminderDraft(editing: reminder.reminder))
            } label: {
                Label {
                    Text("Edit…", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "pencil")
                }
            }
        }
        if reminder.canArmAgain {
            Button {
                actions.armAgain(reminder.id)
            } label: {
                Label {
                    Text("Arm Again", tableName: "TaskDetail")
                } icon: {
                    Image(systemName: "bell.badge")
                }
            }
        }
        Button(role: .destructive) {
            actions.removeReminder(reminder.id)
        } label: {
            Label {
                Text("Delete", tableName: "TaskDetail")
            } icon: {
                Image(systemName: "trash")
            }
        }
    }

    // MARK: - At a Place

    private var addSection: some View {
        let available = reminders.availability == .available && !isEncryptedSession
        return Section {
            addButton(.arrive, available: available)
            addButton(.leave, available: available)
            if reminders.availability == .needsPoint, !isEncryptedSession, let onAddLocation {
                Button(action: onAddLocation) {
                    Label {
                        Text("Add a Location…", tableName: "TaskDetail")
                    } icon: {
                        Image(systemName: "mappin.and.ellipse")
                    }
                }
                .accessibilityIdentifier("location-reminder-add-location")
            }
        } header: {
            WhereSectionHeader("At a Place")
        } footer: {
            #if os(macOS)
            addFooter.foregroundStyle(.secondaryTextOnFill)
            #else
            addFooter
            #endif
        }
    }

    private func addButton(_ direction: TaskDetailLocationReminder.Direction, available: Bool) -> some View {
        Button {
            form = LocationReminderFormRequest(
                reminderID: nil, draft: LocationReminderDraft(kind: direction == .arrive ? .arrive : .leave))
        } label: {
            Label {
                LocationReminderText.title(direction: direction, placeName: nil)
            } icon: {
                Image(systemName: LocationReminderText.symbol(direction))
            }
        }
        .disabled(!available)
        .accessibilityIdentifier(direction == .arrive ? "location-reminder-arrive" : "location-reminder-leave")
    }

    /// Why nothing can be added, else where the reminder fires.
    private var addFooter: Text {
        if isEncryptedSession { return EncryptedSession.unsupportedChange }
        switch reminders.availability {
        case .needsPoint:
            return Text("Add a location with a point on the map first.", tableName: "TaskDetail")
        case .locationNotReadable:
            return Text("The location can't be read on this device.", tableName: "TaskDetail")
        case .taskDone:
            return Text("Reminders of a completed task don't fire.", tableName: "TaskDetail")
        case .available:
            #if os(macOS)
            return Text("Fires on your iPhone", tableName: "TaskDetail")
            #else
            return Text(
                "Fires on this iPhone while Location Reminders is on in Settings › Notifications.",
                tableName: "TaskDetail")
            #endif
        }
    }
}

extension View {
    /// Presents the reminder form that ``LocationReminderSections`` asks for. Attach it to
    /// the whole form (or screen), not to a section inside it.
    func locationReminderForm(
        _ request: Binding<LocationReminderFormRequest?>, placeName: String?, actions: WhereActions
    ) -> some View {
        sheet(item: request) { request in
            LocationReminderForm(request: request, placeName: placeName) { draft in
                if let id = request.reminderID {
                    actions.changeReminder(id, draft)
                } else {
                    actions.addReminder(draft)
                }
            }
        }
    }
}

/// A section header of the Where editor and the location reminders: its words kept whole
/// at large text sizes ("Ortserinnerungen", "Suchergebnisse"; issue #268). Verbatim,
/// because a localized `Text` may carry its own language over the unhyphenated
/// typesetting language; the font is the header's, set here so the words are measured in
/// it.
struct WhereSectionHeader: View {
    let text: String

    init(_ key: String.LocalizationValue) {
        text = String(localized: key, table: "TaskDetail")
    }

    var body: some View {
        Text(verbatim: text)
            .keepsWordsWhole(text)
            .font(.headline)
    }
}

/// The reminder form to show: a new reminder (`reminderID` `nil`) or a change.
struct LocationReminderFormRequest: Identifiable {
    let id = UUID()
    let reminderID: ReminderID?
    let draft: LocationReminderDraft
}

/// The form of a location reminder (upstream web/src/app/LocationReminderEditor.tsx
/// v1.15.0): **Remind Me** When I arrive or When I leave, and the radius, from the
/// presets 100, 150, 300, 500 m and 1 km or the slider from 100 m to 5 km in steps of
/// 50 m. **Add** or **Save** writes it; **Cancel** writes nothing.
struct LocationReminderForm: View {
    let request: LocationReminderFormRequest
    let placeName: String?
    let onSave: (LocationReminderDraft) -> Void

    @State private var draft: LocationReminderDraft
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    init(request: LocationReminderFormRequest, placeName: String?, onSave: @escaping (LocationReminderDraft) -> Void) {
        self.request = request
        self.placeName = placeName
        self.onSave = onSave
        _draft = State(initialValue: request.draft)
    }

    private var isNew: Bool { request.reminderID == nil }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $draft.kind) {
                        Text("When I arrive", tableName: "TaskDetail")
                            .tag(ReminderKind.arrive)
                        Text("When I leave", tableName: "TaskDetail")
                            .tag(ReminderKind.leave)
                    } label: {
                        Text("Remind Me", tableName: "TaskDetail")
                    }
                    .pickerStyle(.inline)
                    .accessibilityIdentifier("location-reminder-kind")
                } header: {
                    WhereSectionHeader("Remind Me")
                } footer: {
                    Label {
                        placeName.map { Text(verbatim: $0) } ?? Text("the task’s location", tableName: "TaskDetail")
                    } icon: {
                        Image(systemName: "mappin.and.ellipse")
                    }
                }

                Section {
                    LabeledContent {
                        Text(verbatim: radiusText)
                            .monospacedDigit()
                    } label: {
                        Text("Radius", tableName: "TaskDetail")
                    }
                    // One element whose value is the draft's radius now (issue #395): on
                    // the Mac the row's own combined text kept the radius the sheet opened
                    // with while its child, the slider and the presets moved on.
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Radius", tableName: "TaskDetail"))
                    .accessibilityValue(Text(verbatim: radiusText))
                    .accessibilityIdentifier("location-reminder-radius-value")
                    Slider(value: slider, in: sliderRange, step: Double(LocationReminderDraft.sliderStep)) {
                        Text("Radius", tableName: "TaskDetail")
                    }
                    .accessibilityValue(Text(verbatim: radiusText))
                    .accessibilityIdentifier("location-reminder-radius")
                    Picker(selection: preset) {
                        ForEach(LocationReminderDraft.presets, id: \.self) { meters in
                            Text(verbatim: LocationReminderText.distance(meters, locale: locale))
                                .tag(meters)
                        }
                    } label: {
                        Text("Radius Presets", tableName: "TaskDetail")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("location-reminder-presets")
                } header: {
                    WhereSectionHeader("Radius")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(
                isNew ? Text("New Reminder", tableName: "TaskDetail") : Text("Edit Reminder", tableName: "TaskDetail"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        barButtonLabel(Text("Cancel", tableName: "TaskDetail"), systemImage: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(
                        title: isNew ? Text("Add", tableName: "TaskDetail") : Text("Save", tableName: "TaskDetail")
                    ) {
                        onSave(draft)
                        dismiss()
                    }
                    .accessibilityIdentifier("location-reminder-save")
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #else
        .frame(minWidth: 380, minHeight: 360)
        #endif
    }

    private var radiusText: String {
        LocationReminderText.distance(draft.radiusMeters, locale: locale)
    }

    private var sliderRange: ClosedRange<Double> {
        Double(Reminder.radiusRange.lowerBound)...Double(Reminder.radiusRange.upperBound)
    }

    private var slider: Binding<Double> {
        Binding {
            Double(draft.radiusMeters)
        } set: { value in
            draft.setSliderValue(value)
        }
    }

    private var preset: Binding<Int> {
        Binding {
            draft.radiusMeters
        } set: { meters in
            draft.setRadius(meters)
        }
    }
}
