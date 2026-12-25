import AppIntents
import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodo

/// The settings of a Today widget in "Edit Widget" (issue #128). They are compiled into the app and into
/// the widget extension from Extensions/Shared. Invented lists in a folder of the test's own.
@Suite("Today widget settings")
struct TodayWidgetConfigurationTests {
    private static let garden = WidgetListID(account: "account-1", place: .project("garden", namesake: nil))
    private static let inbox = WidgetListID(account: "account-1", place: .inbox("work"))

    private struct Folder {
        let container = SharedContainer(
            url: FileManager.default.temporaryDirectory
                .appendingPathComponent("TodayWidgetConfigurationTests-\(UUID().uuidString)", isDirectory: true))

        init() throws {
            try show("account-1")
            let now = Date(timeIntervalSince1970: 1_773_223_200)
            try container.writeWidgetLists(
                SharedWidgetLists(
                    account: SharedAccount(id: "account-1"), generatedAt: now, day: CalendarDay(now, in: .current),
                    workspaces: [.init(id: "home", name: "Personal"), .init(id: "work", name: "Synthetic Work")],
                    lists: [
                        .init(place: .inbox(nil), workspace: "home", items: []),
                        .init(place: .inbox("work"), workspace: "work", items: []),
                        .init(
                            place: .project("garden", namesake: nil), name: "Garden", parentName: "House",
                            workspace: "work", items: []),
                    ]))
        }

        func show(_ account: String) throws {
            try container.writeState(
                SharedTodayState(
                    account: SharedAccount(id: account), today: TodaySnapshot(generatedAt: Date(), items: [])))
        }

        func cleanUp() { try? FileManager.default.removeItem(at: container.url) }
    }

    private func names(_ collection: IntentItemCollection<WidgetListEntity>) -> [[String]] {
        collection.sections.map { section in
            section.items.map { String(localized: $0.value.displayRepresentation.title) }
        }
    }

    @Test("A widget nothing was chosen for is Today in the standard style, as before there was a choice")
    func defaults() {
        let settings = TodayWidgetConfiguration()
        #expect(settings.chosen == .today)
        #expect(settings.style == .standard)
        #expect(TodayWidgetConfiguration.kind == "TodayWidget", "Widgets on the Home Screen are kept by it")
        #expect(TodayWidgetSize.allCases.map { $0.mostRows(in: .standard) } == [3, 3, 8])
    }

    @Test("Text size and spacing are set apart from each other and from the list")
    func style() {
        let settings = TodayWidgetConfiguration()
        settings.textSize = .small
        #expect(settings.style == TodayWidgetStyle(textSize: .small, rowSpacing: .standard))
        settings.rowSpacing = .compact
        #expect(settings.style == TodayWidgetStyle(textSize: .small, rowSpacing: .compact))
        settings.textSize = .standard
        #expect(settings.style == TodayWidgetStyle(textSize: .standard, rowSpacing: .compact))
        #expect(settings.chosen == .today)
    }

    @Test("A stored choice is that list or none at all, and never Today by mistake")
    func choice() {
        typealias Choice = TodayWidgetConfiguration.Choice
        #expect(Choice(nil) == .today)
        #expect(Choice("today") == .today)
        #expect(Choice(Self.garden.rawValue) == .list(Self.garden))
        for text in ["", "list.v2.of-a-later-version", "garden"] { #expect(Choice(text) == .unknown) }
    }

    @Test("Every stored list comes back under its ID, also one that can't be shown now")
    func entities() throws {
        let folder = try Folder()
        defer { folder.cleanUp() }
        let foreign = WidgetListID(account: "account-2", place: Self.garden.place)
        let identifiers = ["today", Self.garden.rawValue, Self.inbox.rawValue, foreign.rawValue, "of-a-later-version"]
        func titles(in container: SharedContainer?) -> [String] {
            let entities = WidgetListQuery.entities(for: identifiers, in: container)
            // The system takes a missing one for "nothing chosen", which is Today.
            #expect(entities.map(\.id) == identifiers)
            return entities.map { String(localized: $0.displayRepresentation.title) }
        }
        let (today, inbox) = (
            String(localized: "Today", table: "Extensions"), String(localized: "Inbox", table: "Extensions")
        )
        let gone = String(localized: "List Not Available", table: "Extensions")
        #expect(titles(in: folder.container) == [today, "Garden", inbox, gone, gone])
        #expect(titles(in: nil) == [today, gone, gone, gone, gone])

        // Another account is open, or the account is encrypted: no name of the list any more.
        try folder.show("account-2")
        #expect(titles(in: folder.container) == [today, gone, gone, gone, gone])
        try folder.container.withhold("account-2")
        #expect(titles(in: folder.container) == [today, gone, gone, gone, gone])
    }

    @Test("Today is offered first, then the lists of the open account by workspace, found by any of their names")
    func offered() throws {
        let folder = try Folder()
        defer { folder.cleanUp() }
        let (today, inbox) = (
            String(localized: "Today", table: "Extensions"), String(localized: "Inbox", table: "Extensions")
        )
        func offered(_ text: String? = nil) -> [[String]] {
            names(WidgetListQuery.collection(in: folder.container) { text.map($0.matches) ?? true })
        }
        #expect(offered() == [[today], [inbox], [inbox, "Garden"]])
        #expect(offered("gard") == [["Garden"]])
        #expect(offered("house") == [["Garden"]])
        #expect(offered("synthetic") == [[inbox]])
        #expect(offered("nothing like it").isEmpty)
        #expect(names(WidgetListQuery.collection(in: nil) { _ in true }) == [[today]])
        try folder.container.withhold("account-1")
        #expect(offered() == [[today]])
    }
}
