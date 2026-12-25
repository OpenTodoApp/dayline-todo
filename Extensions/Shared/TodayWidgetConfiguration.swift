import AppIntents
import Foundation
import OpenTodoExtensionBridge
import WidgetKit

/// What the user sets a Today widget to in "Edit Widget" (issue #128): each widget on its own.
///
/// Nothing chosen is Today in the standard style, so a widget from before there was a choice stays what
/// it was. Kept under the ``kind`` that widget has.
///
/// Compiled into the widget extension, which draws by it, and into the app, which reads it to learn
/// which lists widgets show (``shownLists()``). Its texts are therefore in the "Extensions" table.
struct TodayWidgetConfiguration: WidgetConfigurationIntent {
    static let kind = "TodayWidget"

    static let title = LocalizedStringResource("Edit Widget", table: "Extensions")
    static let description = IntentDescription(
        LocalizedStringResource("Choose what the widget shows.", table: "Extensions"))
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("List", table: "Extensions"))
    var list: WidgetListEntity?

    @Parameter(title: LocalizedStringResource("Text Size", table: "Extensions"), default: .standard)
    var textSize: TodayWidgetTextSize

    @Parameter(title: LocalizedStringResource("Row Spacing", table: "Extensions"), default: .standard)
    var rowSpacing: TodayWidgetRowSpacing

    /// The Lock Screen's widget has one task and the system's text sizes.
    static var parameterSummary: some ParameterSummary {
        #if os(iOS)
        When(widgetFamily: .equalTo, .accessoryRectangular) {
            Summary { \.$list }
        } otherwise: {
            Summary {
                \.$list
                \.$textSize
                \.$rowSpacing
            }
        }
        #else
        Summary {
            \.$list
            \.$textSize
            \.$rowSpacing
        }
        #endif
    }

    var style: TodayWidgetStyle { TodayWidgetStyle(textSize: textSize, rowSpacing: rowSpacing) }

    /// The list the widget shows.
    var chosen: Choice { Choice(list?.id) }

    enum Choice: Hashable, Sendable {
        case today
        case list(WidgetListID)
        /// A list this build can't read (the settings are of a newer version). The widget says that it
        /// isn't available, and never shows Today in its place.
        case unknown

        init(_ identifier: String?) {
            guard let identifier, identifier != WidgetListEntity.todayID else {
                self = .today
                return
            }
            self = WidgetListID(rawValue: identifier).map(Choice.list) ?? .unknown
        }
    }

    /// The lists that this device's widgets are set to; `nil` when the system can't say.
    static func shownLists() async -> Set<WidgetListID>? {
        guard let widgets = try? await WidgetCenter.shared.currentConfigurations() else { return nil }
        return Set(
            widgets.lazy.filter { $0.kind == kind }.compactMap { widget in
                guard let settings = widget.widgetConfigurationIntent(of: TodayWidgetConfiguration.self),
                    case let .list(id) = settings.chosen
                else { return nil }
                return id
            })
    }

    /// Draws the other widgets again after a tap in one of them, which WidgetKit draws again by itself:
    /// they can show the same task. Nothing to do with a single widget, as most people have.
    static func reloadOthers() async {
        let widgets = (try? await WidgetCenter.shared.currentConfigurations()) ?? []
        guard widgets.count(where: { $0.kind == kind }) > 1 else { return }
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

/// The text size of a widget's rows, on top of the user's own for the whole device (Dynamic Type).
enum TodayWidgetTextSize: String, AppEnum, CaseIterable, Sendable {
    case standard, small

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Text Size", table: "Extensions"))
    static let caseDisplayRepresentations: [TodayWidgetTextSize: DisplayRepresentation] = [
        .standard: DisplayRepresentation(title: LocalizedStringResource("Standard", table: "Extensions")),
        .small: DisplayRepresentation(title: LocalizedStringResource("Small", table: "Extensions")),
    ]
}

/// How close together a widget's rows are.
enum TodayWidgetRowSpacing: String, AppEnum, CaseIterable, Sendable {
    case standard, compact

    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Row Spacing", table: "Extensions"))
    static let caseDisplayRepresentations: [TodayWidgetRowSpacing: DisplayRepresentation] = [
        .standard: DisplayRepresentation(title: LocalizedStringResource("Standard", table: "Extensions")),
        .compact: DisplayRepresentation(title: LocalizedStringResource("Compact", table: "Extensions")),
    ]
}

/// Today, or a list of the open account, as "Edit Widget" offers it.
struct WidgetListEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("List", table: "Extensions"))
    static let defaultQuery = WidgetListQuery()

    static let todayID = "today"
    static let today = WidgetListEntity(id: todayID, name: .today)

    private enum Name: Hashable, Sendable {
        case today
        case list(WidgetListChoice.Title, parent: String?)
        case unavailable
    }

    /// ``todayID``, or ``WidgetListID/rawValue``: the account, the list and nothing else.
    let id: String
    private let name: Name

    private init(id: String, name: Name) {
        self.id = id
        self.name = name
    }

    init(_ choice: WidgetListChoice) {
        self.init(id: choice.id.rawValue, name: .list(choice.title, parent: choice.parentName))
    }

    /// A list that is chosen but can't be shown now: its identifier as stored, and no name.
    init(unavailable identifier: String) {
        self.init(id: identifier, name: .unavailable)
    }

    var displayRepresentation: DisplayRepresentation {
        switch name {
        case .today:
            DisplayRepresentation(
                title: LocalizedStringResource("Today", table: "Extensions"), image: .init(systemName: "sun.max"))
        case let .list(.inbox(workspace), _):
            DisplayRepresentation(
                title: LocalizedStringResource("Inbox", table: "Extensions"),
                subtitle: workspace.map { "\($0)" }, image: .init(systemName: "tray"))
        case let .list(.project(name?), parent):
            DisplayRepresentation(
                title: "\(name)", subtitle: parent.map { "\($0)" }, image: .init(systemName: "folder"))
        case .list(.project(nil), _), .unavailable:
            DisplayRepresentation(
                title: LocalizedStringResource("List Not Available", table: "Extensions"),
                image: .init(systemName: "questionmark.folder"))
        }
    }

    func matches(_ text: String) -> Bool {
        switch name {
        case .today: String(localized: "Today", table: "Extensions").localizedStandardContains(text)
        case let .list(.inbox(workspace), _):
            String(localized: "Inbox", table: "Extensions").localizedStandardContains(text)
                || workspace?.localizedStandardContains(text) == true
        case let .list(.project(name), parent):
            [name, parent].contains { $0?.localizedStandardContains(text) == true }
        case .unavailable: false
        }
    }
}

/// Reads what can be chosen from the file the app wrote (``WidgetListChoice``): only lists of the
/// account that is open in the app, and none while its tasks stay in the app.
struct WidgetListQuery: EntityStringQuery {
    func entities(for identifiers: [WidgetListEntity.ID]) async throws -> [WidgetListEntity] {
        Self.entities(for: identifiers, in: AppGroup.container)
    }

    /// Every identifier comes back, also one of another account, of a list that is gone, or asked for
    /// before the file can be read. The system would take a missing one for "nothing chosen", which is
    /// Today: the widget would show other tasks than the ones it was set to.
    static func entities(
        for identifiers: [WidgetListEntity.ID], in container: SharedContainer?
    ) -> [WidgetListEntity] {
        identifiers.map { identifier in
            if identifier == WidgetListEntity.todayID { return .today }
            return WidgetListID(rawValue: identifier).flatMap { WidgetListChoice.known($0, in: container) }
                .map { WidgetListEntity($0) } ?? WidgetListEntity(unavailable: identifier)
        }
    }

    func suggestedEntities() async throws -> IntentItemCollection<WidgetListEntity> {
        Self.collection(in: AppGroup.container) { _ in true }
    }

    func entities(matching string: String) async throws -> IntentItemCollection<WidgetListEntity> {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.collection(in: AppGroup.container) { text.isEmpty || $0.matches(text) }
    }

    /// "Edit Widget" names what a widget shows that nothing was chosen for.
    func defaultResult() async -> WidgetListEntity? { .today }

    /// Today first, then the lists, under their workspace's name when there are several.
    static func collection(
        in container: SharedContainer?, where isIncluded: (WidgetListEntity) -> Bool
    ) -> IntentItemCollection<WidgetListEntity> {
        var sections: [IntentItemSection<WidgetListEntity>] = []
        if isIncluded(.today) { sections.append(IntentItemSection(items: [IntentItem(.today)])) }
        for group in WidgetListChoice.groups(in: container) {
            let items = group.choices.map { WidgetListEntity($0) }.filter(isIncluded).map { IntentItem($0) }
            guard !items.isEmpty else { continue }
            if let name = group.name {
                sections.append(IntentItemSection("\(name)", items: items))
            } else {
                sections.append(IntentItemSection(items: items))
            }
        }
        return IntentItemCollection(sections: sections)
    }
}
