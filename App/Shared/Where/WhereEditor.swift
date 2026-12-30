import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// What the Where editor and the location reminders change, through the task detail's
/// model (issue #93). Every action saves at once and is one undo step.
@MainActor
struct WhereActions {
    let makeEditor: (_ language: String) -> LocationEditorModel
    let setLocation: (TaskLocation?) -> Void
    let linkPlace: (Place) -> Void
    let addReminder: (LocationReminderDraft) -> Void
    let changeReminder: (ReminderID, LocationReminderDraft) -> Void
    let armAgain: (ReminderID) -> Void
    let removeReminder: (ReminderID) -> Void

    init(model: TaskDetailModel) {
        makeEditor = { language in model.locationEditor(language: language) }
        setLocation = { location in Task { await model.setLocation(location) } }
        linkPlace = { place in Task { await model.linkPlace(place) } }
        addReminder = { draft in Task { await model.addLocationReminder(draft) } }
        changeReminder = { id, draft in Task { await model.changeLocationReminder(id, to: draft) } }
        armAgain = { id in Task { await model.armAgain(id) } }
        removeReminder = { id in Task { await model.removeReminder(id) } }
    }
}

/// The **Where** editor (issue #93; docs/design.md "Where and location reminders"), on
/// iPhone pushed from the task detail's Where row, on the Mac in a sheet from the
/// inspector. One field for a name, an address or coordinates, then in this order:
/// **Use “…”** (the typed name), **Use 45.4642, 9.19** (typed coordinates), the saved
/// locations that match, and the server's address search (``LocationEditorModel``).
///
/// The search goes to the signed-in OpenTodo server only, never to Apple, and never
/// carries the device's position; the footer says so. With maps off it says why
/// nothing is searched.
struct WhereEditor: View {
    let current: TaskDetailWhere
    let actions: WhereActions
    /// Called after a choice: the iPhone pops the editor, the Mac closes its sheet.
    let onFinish: () -> Void

    @Environment(\.isEncryptedSession) private var isEncryptedSession
    @State private var editor: LocationEditorModel

    init(current: TaskDetailWhere, actions: WhereActions, language: String, onFinish: @escaping () -> Void) {
        self.init(current: current, actions: actions, editor: actions.makeEditor(language), onFinish: onFinish)
    }

    /// With an editor model made elsewhere: the screen snapshot tests type into it first.
    init(
        current: TaskDetailWhere, actions: WhereActions, editor: LocationEditorModel, onFinish: @escaping () -> Void
    ) {
        self.current = current
        self.actions = actions
        self.onFinish = onFinish
        _editor = State(initialValue: editor)
    }

    var body: some View {
        Form {
            currentSection
            fieldSection
            savedSection
            searchSection
        }
        .navigationTitle(Text("Location", tableName: "TaskDetail"))
        .task { await editor.run() }
        .accessibilityIdentifier("where-editor")
    }

    // MARK: - Sections

    @ViewBuilder private var currentSection: some View {
        if case let .location(location) = current {
            Section {
                WherePlaceLabel(title: location.title, subtitle: location.subtitle, symbol: "mappin.and.ellipse")
                Button(role: .destructive) {
                    choose(nil)
                } label: {
                    Text("Remove Location", tableName: "TaskDetail")
                }
                .accessibilityIdentifier("where-remove")
            }
        }
    }

    private var fieldSection: some View {
        Section {
            TextField(
                text: $editor.query,
                prompt: Text("Name, address or coordinates", tableName: "TaskDetail").foregroundColor(.readablePrompt)
            ) {
                Text("Location", tableName: "TaskDetail")
            }
            .autocorrectionDisabled()
            .onSubmit { Task { await editor.submit() } }
            .accessibilityIdentifier("where-query")

            if let typed = editor.typedName, let name = typed.name {
                Button {
                    choose(typed)
                } label: {
                    Label {
                        Text("Use “\(name)”", tableName: "TaskDetail")
                    } icon: {
                        Image(systemName: "text.cursor")
                    }
                }
                .accessibilityIdentifier("where-use-name")
            }
            if let coordinate = editor.typedCoordinate {
                Button {
                    choose(TaskLocation.bounded(coordinate: coordinate))
                } label: {
                    Label {
                        Text("Use \(coordinate.typedText)", tableName: "TaskDetail")
                    } icon: {
                        Image(systemName: "mappin")
                    }
                }
                .accessibilityIdentifier("where-use-coordinates")
            }
        }
    }

    @ViewBuilder private var savedSection: some View {
        let places = editor.savedPlaces
        if !places.isEmpty {
            Section {
                ForEach(places) { place in
                    Button {
                        actions.linkPlace(place)
                        onFinish()
                    } label: {
                        WherePlaceLabel(title: place.name, subtitle: place.address, symbol: "mappin.circle.fill")
                    }
                    .foregroundStyle(.primary)
                }
            } header: {
                WhereSectionHeader("Saved Locations")
            }
        }
    }

    private var searchSection: some View {
        Section {
            switch editor.phase {
            case .idle:
                EmptyView()
            case .searching:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Searching…", tableName: "TaskDetail")
                        .foregroundStyle(.secondaryText)
                }
                .accessibilityElement(children: .combine)
            case let .results(results):
                ForEach(results) { result in
                    Button {
                        choose(result.location)
                    } label: {
                        WherePlaceLabel(
                            title: result.name, subtitle: result.address, symbol: "mappin.circle", isSaved: false)
                    }
                    .foregroundStyle(.primary)
                }
            case .noResults:
                Text("No places found", tableName: "TaskDetail")
                    .foregroundStyle(.secondaryText)
            case let .failed(error):
                Self.message(error)
                    .foregroundStyle(.secondaryText)
            }
        } header: {
            if editor.phase != .idle {
                WhereSectionHeader("Search Results")
            }
        } footer: {
            if editor.mapsOn && !isEncryptedSession {
                Text(
                    "Address search sends what you type to your OpenTodo server, which looks it up with its map provider. Nothing goes to Apple, and your position is never sent.",
                    tableName: "TaskDetail")
            } else {
                Self.message(.mapsOff)
            }
        }
        .accessibilityIdentifier("where-search")
    }

    // MARK: - Helpers

    /// The `lang` of the search: the interface language, such as `en` or `de`.
    static func searchLanguage(_ locale: Locale) -> String {
        locale.language.languageCode?.identifier ?? "en"
    }

    private func choose(_ location: TaskLocation?) {
        actions.setLocation(location)
        onFinish()
    }

    /// Why the search shows nothing.
    static func message(_ error: PlaceSearchError) -> Text {
        switch error {
        case .mapsOff:
            Text(
                "Address search is off for your account or server. Names, coordinates and saved locations still work.",
                tableName: "TaskDetail")
        case .providerUnavailable:
            Text("The map provider didn't answer. Try again later.", tableName: "TaskDetail")
        case .rateLimited:
            Text("Too many searches. Wait a minute and try again.", tableName: "TaskDetail")
        case .connection:
            Text("Address search needs a connection to your server.", tableName: "TaskDetail")
        case .unavailable:
            Text("Address search isn't available here.", tableName: "TaskDetail")
        }
    }
}

/// A place on two lines: its name, then its address or coordinates. At accessibility text
/// sizes the symbol goes above the text, which then has the whole width, its words kept
/// whole (issue #268).
///
/// The task's location and saved places have Maps' red pin; a search result has the pin
/// in the secondary colour (design review R-3: a red magnifying glass read as a warning).
struct WherePlaceLabel: View {
    let title: String
    let subtitle: String?
    let symbol: String
    /// A place of the user's (red), or a search result (secondary).
    var isSaved = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    icon
                    text
                }
            } else {
                Label {
                    text
                } icon: {
                    icon
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var icon: some View {
        Image(systemName: symbol)
            .foregroundStyle(isSaved ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .keepsWordsWhole(title)
            if let subtitle {
                Text(verbatim: subtitle)
                    .keepsWordsWhole(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
            }
        }
    }
}
