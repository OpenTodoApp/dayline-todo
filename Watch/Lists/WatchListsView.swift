import OpenTodoDesignSystem
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// The lists next to Today (issue #97): the Inbox, the next seven days and up to three favorite
/// projects of the workspace the iPhone shows, each with its open tasks counted in words.
struct WatchListsView: View {
    let model: WatchTodayModel
    let scope: WatchListScope
    @Binding var path: [WatchRoute]

    var body: some View {
        List {
            sections
        }
        .textCase(nil)
        .navigationTitle(Text("Lists", tableName: "WatchLists"))
    }

    /// Apart from the `List`, as in ``WatchTodayView``, so it can be drawn without one.
    @ViewBuilder
    var sections: some View {
        if let content = model.lists(in: scope) {
            let projects = content.lists.filter(\.isProject)
            if !content.isCurrent {
                WatchListsAgeView(updatedAt: content.updatedAt)
            }
            Section {
                ForEach(content.lists.filter { !$0.isProject }) { link($0, isCurrent: content.isCurrent) }
            } header: {
                if let workspace = content.workspace {
                    Text(verbatim: workspace.name)
                        .watchKeepsWordsWhole(workspace.name)
                        .privacySensitive()
                }
            }
            // An encrypted account has no favorites to choose.
            if !projects.isEmpty || !model.protected.isActive {
                Section {
                    ForEach(projects) { link($0, isCurrent: content.isCurrent) }
                    if projects.isEmpty {
                        WatchText(
                            LocalizedStringResource(
                                "Choose projects in Dayline's settings on your iPhone, under Apple Watch.",
                                table: "WatchLists")
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    WatchText(LocalizedStringResource("Projects", table: "WatchLists"))
                }
            }
        } else if model.protected.hidesTasks {
            WatchProtectedStatusView(model.protected)
        }
    }

    private func link(_ list: WatchListsContent.List, isCurrent: Bool) -> some View {
        Button {
            path.append(.list(list.id, scope))
        } label: {
            WatchListLabel(list: list, isCurrent: isCurrent)
                .foregroundStyle(Color.primary)
                .accessibilityElement(children: .combine)
        }
    }
}

/// A list in the choice of lists: its symbol, its name and its open tasks in words.
///
/// At the accessibility text sizes a word that does not fit beside the symbol gets the row's whole
/// width: the symbol moves above the text, as in ``WatchButtonLabel``. Beside it, a long word
/// of a project's name would be hyphenated although the row has room for it. A name whose words
/// all fit wraps beside the symbol.
struct WatchListLabel: View {
    let list: WatchListsContent.List
    /// An old list is not said to be empty.
    let isCurrent: Bool

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    // Fits only when the widest word fits beside the symbol: that is how wide a
                    // text that keeps its words whole wants to be.
                    symbolBesideText
                    VStack(alignment: .leading, spacing: 2) {
                        WatchListSymbol(id: list.id)
                        text
                    }
                }
            } else {
                symbolBesideText
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbolBesideText: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            WatchListSymbol(id: list.id)
            text
        }
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 2) {
            WatchListName(list: list)
            if isCurrent || list.openCount > 0 {
                WatchOpenCount(count: list.openCount)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The symbol of a list, centred in a column as wide as the widest of them at the text size, so
/// that the names line up from row to row.
struct WatchListSymbol: View {
    let id: WatchListID

    var body: some View {
        ZStack(alignment: .centerFirstTextBaseline) {
            ForEach(WatchListID.symbolNames, id: \.self) { name in
                Image(systemName: name)
                    .hidden()
            }
            Image(systemName: id.symbolName)
                .foregroundStyle(.tint)
        }
        .accessibilityHidden(true)
    }
}

/// One of the lists: its open tasks, the next seven days under their days, then how many more are
/// on the iPhone. A task opens as from Today and is completed there or with VoiceOver's action.
struct WatchListView: View {
    let model: WatchTodayModel
    let id: WatchListID
    let scope: WatchListScope
    @Binding var path: [WatchRoute]

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @Environment(\.redactionReasons) private var redactionReasons

    var body: some View {
        List {
            sections
        }
        .textCase(nil)
        .transaction { transaction in
            if isLuminanceReduced {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .navigationTitle(title)
    }

    /// A title cannot be redacted, so a project's name leaves it where names are hidden.
    private var title: Text {
        switch id {
        case .inbox: return Text("Inbox")
        case .upcoming: return Text("Next 7 Days", tableName: "WatchLists")
        case .project:
            let isHidden = isLuminanceReduced || redactionReasons.contains(.privacy)
            guard !isHidden, let name = model.lists(in: scope)?.list(id)?.name else {
                return Text("Project", tableName: "WatchLists")
            }
            return Text(verbatim: name)
        }
    }

    @ViewBuilder
    var sections: some View {
        if let content = model.lists(in: scope), let list = content.list(id) {
            if !content.isCurrent {
                WatchListsAgeView(updatedAt: content.updatedAt)
            }
            ForEach(list.sections) { section in
                Section {
                    ForEach(section.rows) { link($0) }
                } header: {
                    if let day = section.day {
                        WatchDayHeader(day: day, dayStartMinutes: model.dayStartMinutes)
                    }
                }
            }
            Section {
                if content.isCurrent, list.sections.isEmpty, list.hiddenCount == 0 {
                    WatchLabel(
                        LocalizedStringResource("No open tasks", table: "WatchLists"), systemImage: "checkmark.circle")
                }
            } footer: {
                WatchFreshnessFooter(
                    updatedAt: content.updatedAt, hiddenCount: list.hiddenCount,
                    isPhoneReachable: model.isPhoneReachable)
            }
        } else if model.protected.hidesTasks {
            WatchProtectedStatusView(model.protected)
        }
    }

    private func link(_ row: WatchListsContent.Row) -> some View {
        let route = WatchTaskRoute(id: row.id, account: scope.account, list: id)
        return Button {
            path.append(.task(route))
        } label: {
            WatchTaskRow(row: row, today: model.day)
                .foregroundStyle(Color.primary)
        }
        .accessibilityAction(named: row.isCompleted ? Text("Mark as not done") : Text("Complete")) {
            model.setCompletion(of: route, shown: row, to: !row.isCompleted)
        }
    }
}

/// The name of a list. A project's is the user's text, hidden in Always On like a task's title.
private struct WatchListName: View {
    let list: WatchListsContent.List

    var body: some View {
        switch list.id {
        case .inbox: WatchText("Inbox")
        case .upcoming: WatchText(LocalizedStringResource("Next 7 Days", table: "WatchLists"))
        case .project:
            let name = list.name ?? ""
            Text(verbatim: name)
                .watchKeepsWordsWhole(name)
                .privacySensitive()
        }
    }
}

private struct WatchOpenCount: View {
    let count: Int

    var body: some View {
        if count == 0 {
            WatchText(LocalizedStringResource("No open tasks", table: "WatchLists"))
        } else {
            WatchText(LocalizedStringResource("\(count) open tasks", table: "WatchLists"))
        }
    }
}

/// "Tomorrow", then the weekday, as the iPhone names a day.
private struct WatchDayHeader: View {
    let day: CalendarDay
    let dayStartMinutes: Int

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.watchReferenceTime) private var referenceTime

    var body: some View {
        let text = DuePresentation(
            due: .allDay(day), now: referenceTime ?? Date(), calendar: calendar, locale: locale,
            dayStartMinutes: dayStartMinutes
        ).displayText
        Text(verbatim: text)
            .watchKeepsWordsWhole(text)
    }
}

/// The lists are of an earlier day.
private struct WatchListsAgeView: View {
    let updatedAt: Date

    var body: some View {
        Section {
            WatchStaleNoticeView(updatedAt: updatedAt, isOutdated: false)
        }
    }
}

extension WatchListsContent.List {
    fileprivate var isProject: Bool {
        if case .project = id { return true }
        return false
    }
}

extension WatchListID {
    /// The symbols of all kinds of lists (``symbolName``).
    fileprivate static let symbolNames = ["tray", "calendar", "folder"]

    fileprivate var symbolName: String {
        switch self {
        case .inbox: "tray"
        case .upcoming: "calendar"
        case .project: "folder"
        }
    }
}

#if DEBUG
/// The lists on fictional data; `list` opens one of them, `projectName` names every project.
@MainActor
private func listsPreview(
    _ language: FixtureLanguage = .english, list: Int? = nil, daysOld: Int = 0, empty: Bool = false,
    projectName: String? = nil
) -> some View {
    let built = Date().addingTimeInterval(TimeInterval(-daysOld) * 86_400)
    let link = SimulatedPhoneLink()
    var snapshot = WatchFixtureFeed.snapshotWithLists(
        language: language, now: built, calendar: .autoupdatingCurrent, empty: empty)
    if let projectName, let lists = snapshot.lists {
        let renamed = lists.lists.map { list in
            WatchLists.List(
                id: list.id, name: list.name == nil ? nil : projectName, groups: list.groups, openCount: list.openCount)
        }
        snapshot.setLists(WatchLists(workspace: lists.workspace, tasks: lists.tasks, lists: renamed))
    }
    return WatchListsPreview(model: WatchTodayModel(snapshot: snapshot, link: link), list: list)
        .environment(\.locale, Locale(identifier: language == .german ? "de" : "en"))
        .watchAppearance()
}

private struct WatchListsPreview: View {
    let model: WatchTodayModel
    let list: Int?
    @State private var path: [WatchRoute] = []

    var body: some View {
        if let lists = model.lists {
            let scope = WatchListScope(account: model.phoneAccount, lists: lists)
            NavigationStack {
                if let list, lists.lists.indices.contains(list) {
                    WatchListView(model: model, id: lists.lists[list].id, scope: scope, path: $path)
                } else {
                    WatchListsView(model: model, scope: scope, path: $path)
                }
            }
        }
    }
}

#Preview("Lists") { listsPreview() }
#Preview("Lists, 40 mm", traits: .fixedLayout(width: 162, height: 197)) { listsPreview() }
#Preview("Listen, 40 mm, AX3", traits: .fixedLayout(width: 162, height: 197)) {
    listsPreview(.german).dynamicTypeSize(.accessibility3)
}
#Preview("Lange Projektnamen, 40 mm, AX3", traits: .fixedLayout(width: 162, height: 197)) {
    listsPreview(.german, projectName: "Renovierung Kleingarten").dynamicTypeSize(.accessibility3)
}
#Preview("Inbox, 40 mm", traits: .fixedLayout(width: 162, height: 197)) { listsPreview(list: 0) }
#Preview("Next 7 Days, 40 mm", traits: .fixedLayout(width: 162, height: 197)) { listsPreview(list: 1) }
#Preview("Project") { listsPreview(list: 2) }
#Preview("Projekt, Always On") { listsPreview(.german, list: 2).environment(\.isLuminanceReduced, true) }
#Preview("Two days old") { listsPreview(list: 1, daysOld: 2) }
#Preview("Empty") { listsPreview(list: 0, empty: true) }
#endif
