#if os(macOS)
import XCTest

/// Adding a task on the server that is not the first one, with key presses only, in English and
/// German (issue #59). The five places a task is added from: New Task (⌘N) in the Inbox, in
/// Today, in Upcoming and in a project, and File › Quick Entry.
///
/// The app runs on the regular picker's sample servers, Alpha and Beta (`SwitchingFixture`), with
/// identical IDs. Alpha is open first. Every test goes to Beta from the menu bar, types a day that
/// is not the one the form starts with, and finds the task on Beta with that day and without the
/// typed word. None of Alpha's lists may have it.
///
/// Nothing is clicked, so an alert of the system over the window can't take a click. Quick Entry
/// opens from the menu bar and not with its global key: that one belongs to the whole Mac, and a
/// Dayline installed there would get the typed text.
final class MacKeyboardCaptureUITests: XCTestCase {
    /// The lists of both servers, each with a task that shows it has loaded. Lists opened one
    /// after the other never share it.
    private enum List {
        case project
        case inbox
        case today
        case upcoming

        /// Of the project all servers have, or of a task that `--combined-dates` adds to each.
        var knownRow: String {
            switch self {
            case .project: "task-row-one"
            case .inbox, .upcoming: "task-row-deadline"
            case .today: "task-row-now"
            }
        }
    }

    /// What the form starts with, or what the task gets.
    private enum Day {
        case none
        case today
        case tomorrow
    }

    /// What the app and the menus say in a language, and what is typed in it.
    private struct Language {
        let code: String
        let locale: String
        let fileMenu: String
        let viewMenu: String
        let favorites: String
        let quickEntry: String
        let inbox: String
        let today: String
        let tomorrow: String
        let upcoming: String
        /// The form's date without one.
        let noDate: String
        /// Before the form's date, before the form's target, and before a row's day and project.
        let formDate: String
        let formTarget: String
        let rowDue: String
        let rowProject: String
        /// The task, and the words for its day.
        let title: String
        let typedToday: String
        let typedTomorrow: String

        static let english = Language(
            code: "en", locale: "en_US", fileMenu: "File", viewMenu: "View", favorites: "Favorites",
            quickEntry: "Quick Entry", inbox: "Inbox", today: "Today", tomorrow: "Tomorrow", upcoming: "Upcoming",
            noDate: "none", formDate: "Due date: ", formTarget: "Add to: ", rowDue: "Due: ", rowProject: "Project: ",
            title: "Call the plumber", typedToday: "today", typedTomorrow: "tomorrow")

        static let german = Language(
            code: "de", locale: "de_DE", fileMenu: "Ablage", viewMenu: "Darstellung", favorites: "Favoriten",
            quickEntry: "Schnelleingabe", inbox: "Eingang", today: "Heute", tomorrow: "Morgen", upcoming: "Demnächst",
            noDate: "kein Datum", formDate: "Fällig: ", formTarget: "Hinzufügen zu: ", rowDue: "Fällig: ",
            rowProject: "Projekt: ", title: "Klempner anrufen", typedToday: "heute", typedTomorrow: "morgen")

        func name(of day: Day) -> String {
            switch day {
            case .none: noDate
            case .today: today
            case .tomorrow: tomorrow
            }
        }

        func name(of list: List) -> String {
            switch list {
            case .project: MacKeyboardCaptureUITests.project
            case .inbox: inbox
            case .today: today
            case .upcoming: upcoming
            }
        }
    }

    /// Both servers' only project.
    private static let project = "Launch"

    override func setUp() {
        continueAfterFailure = false
    }

    // MARK: - New Task (⌘N)

    @MainActor
    func testNewTaskInInboxInEnglish() {
        addWithNewTask(from: .inbox, in: .english)
    }

    @MainActor
    func testNewTaskInInboxInGerman() {
        addWithNewTask(from: .inbox, in: .german)
    }

    @MainActor
    func testNewTaskInTodayInEnglish() {
        addWithNewTask(from: .today, startingWith: .today, in: .english)
    }

    @MainActor
    func testNewTaskInTodayInGerman() {
        addWithNewTask(from: .today, startingWith: .today, in: .german)
    }

    /// Upcoming starts with tomorrow, so the typed day is today.
    @MainActor
    func testNewTaskInUpcomingInEnglish() {
        addWithNewTask(from: .upcoming, startingWith: .tomorrow, typing: .today, in: .english)
    }

    @MainActor
    func testNewTaskInUpcomingInGerman() {
        addWithNewTask(from: .upcoming, startingWith: .tomorrow, typing: .today, in: .german)
    }

    /// The project has the same ID on both servers.
    @MainActor
    func testNewTaskInProjectInEnglish() {
        addWithNewTask(from: .project, in: .english)
    }

    @MainActor
    func testNewTaskInProjectInGerman() {
        addWithNewTask(from: .project, in: .german)
    }

    // MARK: - Quick Entry

    @MainActor
    func testQuickEntryInEnglish() {
        addWithQuickEntry(in: .english)
    }

    @MainActor
    func testQuickEntryInGerman() {
        addWithQuickEntry(in: .german)
    }

    // MARK: - The whole way

    /// ⌘N in `list` of Beta. The form starts with the project or the day of the list.
    @MainActor
    private func addWithNewTask(
        from list: List, startingWith day: Day = .none, typing typed: Day = .tomorrow, in language: Language,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let app = launchOnBeta(in: language, file: file, line: line)
        if list != .project { openList(list, in: app, language, file: file, line: line) }
        app.pressKey("n", modifierFlags: .command)
        let project = list == .project ? Self.project : nil
        addTask(
            startingWith: day, project: project, typing: typed, in: app, language, file: file, line: line)
        checkTask(due: typed, project: project, in: app, language, file: file, line: line)
    }

    /// File › Quick Entry over Beta's project. The panel adds to the Inbox, whatever the window
    /// shows.
    @MainActor
    private func addWithQuickEntry(
        in language: Language, file: StaticString = #filePath, line: UInt = #line
    ) {
        let app = launchOnBeta(in: language, file: file, line: line)
        chooseQuickEntryFromMenuBar(in: app, language, file: file, line: line)
        let panel = element("quick-entry", in: app)
        waitUntil("Quick Entry opens", in: app, file: file, line: line) { panel.exists }
        addTask(startingWith: .none, project: nil, typing: .tomorrow, in: app, language, file: file, line: line)
        waitUntil("The panel closes", in: app, file: file, line: line) { !panel.exists }
        checkTask(due: .tomorrow, project: nil, in: app, language, file: file, line: line)
    }

    /// Types the task and `typed` into the open form and presses Return. The form names Beta before
    /// and after that, and `typed` replaces the day it started with.
    @MainActor
    private func addTask(
        startingWith day: Day, project: String?, typing typed: Day, in app: XCUIApplication, _ language: Language,
        file: StaticString, line: UInt
    ) {
        let title = element("quick-add-title", in: app)
        waitUntil("The form opens with the keyboard in its title", in: app, file: file, line: line) {
            title.exists && (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        let target = language.formTarget + (project ?? language.inbox)
        waitForText("Beta", of: "capture-destination", in: app, file: file, line: line)
        waitForExactText(target, of: "quick-add-target", in: app, file: file, line: line)
        waitForExactText(
            language.formDate + language.name(of: day), of: "quick-add-date", in: app, file: file, line: line)

        let text = language.title + " " + (typed == .today ? language.typedToday : language.typedTomorrow)
        app.typeText(text)
        waitForValue(text, of: title, "The typed text is in the title", file: file, line: line)
        waitForExactText(
            language.formDate + language.name(of: typed), of: "quick-add-date", in: app, file: file, line: line)
        waitForExactText(target, of: "quick-add-target", in: app, file: file, line: line)
        waitForText("Beta", of: "capture-destination", in: app, file: file, line: line)

        app.pressKey(.return, modifierFlags: [])
        waitUntil("Return adds the task and closes the form", in: app, file: file, line: line) { !title.exists }
    }

    /// Beta has the task once, on its day, in its project and without the word for the day. Alpha
    /// has it in none of its lists.
    @MainActor
    private func checkTask(
        due day: Day, project: String?, in app: XCUIApplication, _ language: Language,
        file: StaticString, line: UInt
    ) {
        // Search results say the day and the project. In a list that implies one, its rows don't.
        app.pressKey("f", modifierFlags: .command)
        app.typeText(language.title)
        let due = language.rowDue + language.name(of: day)
        var found: [String: [String]] = [:]
        waitUntil(
            "Beta has “\(language.title)” once, “\(due)”, project \(project ?? "none"), last read: \(found)", in: app,
            file: file, line: line
        ) {
            found = rows(in: app)
            // The comma ends the title: a day left in it would come first.
            guard found.count == 1,
                let label = found.values.joined().first(where: { $0.hasPrefix(language.title + ", ") })
            else { return false }
            guard let project else { return label.contains(due) && !label.contains(language.rowProject) }
            return label.contains(due) && label.contains(language.rowProject + project)
        }
        openList(.today, in: app, language, file: file, line: line)  // Ends the search.

        openProject(on: "Alpha", in: app, language, file: file, line: line)
        checkTaskIsMissing(from: .project, in: app, language, file: file, line: line)
        for list in [List.inbox, .today, .upcoming] {
            openList(list, in: app, language, file: file, line: line)
            checkTaskIsMissing(from: list, in: app, language, file: file, line: line)
        }
    }

    /// The reading that has the task by which the list is known doesn't have the new one.
    @MainActor
    private func checkTaskIsMissing(
        from list: List, in app: XCUIApplication, _ language: Language, file: StaticString, line: UInt
    ) {
        var shown: [String: [String]] = [:]
        waitUntil("Alpha's \(language.name(of: list)) lists its tasks", in: app, file: file, line: line) {
            shown = rows(in: app)
            return shown[list.knownRow] != nil
        }
        XCTAssertFalse(
            shown.values.joined().contains { $0.contains(language.title) },
            "Alpha has Beta's task in \(language.name(of: list)): \(shown)", file: file, line: line)
    }

    // MARK: - Servers and lists

    /// Both servers start on Today, as in `MacKeyboardUITests`, and their data is in memory. The
    /// Mac's own spelling correction stays out of the typed text.
    @MainActor
    private func launchOnBeta(
        in language: Language, file: StaticString, line: UInt
    ) -> XCUIApplication {
        let app = XCUIApplication.launchMac(
            defaults: [
                "AppleLanguages": "(\(language.code))",
                "AppleLocale": language.locale,
                "NSAutomaticSpellingCorrectionEnabled": "NO",
                "OpenTodoResetSettings": "YES",
                "OpenTodoResetQuickAddDraft": "YES",
                "startPage.account:switch-qa-Alpha": "today",
                "startPage.account:switch-qa-Beta": "today",
            ],
            flags: ["--switching-fixture", "--combined-dates"], resetsNavigation: false, file: file, line: line)
        openProject(on: "Beta", in: app, language, file: file, line: line)
        return app
    }

    /// ⌘1, ⌘2 or ⌘3, until the list shows the task it is known by.
    @MainActor
    private func openList(
        _ list: List, in app: XCUIApplication, _ language: Language, file: StaticString, line: UInt
    ) {
        switch list {
        case .project: return XCTFail("A project has no shortcut", file: file, line: line)
        case .inbox: app.pressKey("1", modifierFlags: .command)
        case .today: app.pressKey("2", modifierFlags: .command)
        case .upcoming: app.pressKey("3", modifierFlags: .command)
        }
        let window = app.windows.firstMatch
        let row = element(list.knownRow, in: app)
        waitUntil("\(language.name(of: list)) opens", in: app, file: file, line: line) {
            window.title.hasPrefix(language.name(of: list)) && row.exists
        }
    }

    /// View › Favorites › Launch of `server`, as `MacKeyboardUITests` goes there. Only the title of
    /// its task tells which server is open.
    @MainActor
    private func openProject(
        on server: String, in app: XCUIApplication, _ language: Language, file: StaticString, line: UInt
    ) {
        openMenu(language.viewMenu, steps: 4, in: app, file: file, line: line)  // Dayline, File, Edit, View
        app.pressKey("f", modifierFlags: [])
        waitForHighlight(
            app.menuItems[language.favorites].firstMatch, "F goes to \(language.favorites)", in: app, file: file,
            line: line)
        app.pressKey(.rightArrow, modifierFlags: [])
        // The fixture pins Alpha's project first.
        waitForHighlight(
            app.menuItems[Self.project + " · Alpha"].firstMatch, "→ opens the submenu on its first row", in: app,
            file: file, line: line)
        if server != "Alpha" {
            app.pressKey(.downArrow, modifierFlags: [])
            waitForHighlight(
                app.menuItems[Self.project + " · " + server].firstMatch, "↓ goes on to \(server)", in: app, file: file,
                line: line)
        }
        app.pressKey(.return, modifierFlags: [])

        let window = app.windows.firstMatch
        let row = element(List.project.knownRow, in: app)
        waitUntil("\(Self.project) on \(server) opens", in: app, file: file, line: line) {
            window.title.hasPrefix(Self.project) && row.exists && row.label.contains(server + " only")
        }
    }

    // MARK: - The menu bar

    /// ⌃F2, the system's "Move focus to the menu bar", → to the menu and ↓, which opens it.
    @MainActor
    private func openMenu(
        _ title: String, steps: Int, in app: XCUIApplication, file: StaticString, line: UInt
    ) {
        let menus = app.menuBars.menuBarItems
        // F2 (`NSF2FunctionKey`), with the fn that a keyboard sets with every function key.
        app.pressKey("\u{F705}", modifierFlags: [.control, .function])
        waitForHighlight(
            menus["Apple"].firstMatch,
            "⌃F2 goes to the menu bar (System Settings › Keyboard › Keyboard Shortcuts › Keyboard)", in: app,
            file: file, line: line)
        for _ in 0..<steps { app.pressKey(.rightArrow, modifierFlags: []) }
        waitForHighlight(menus[title].firstMatch, "→ goes on to \(title)", in: app, file: file, line: line)
        app.pressKey(.downArrow, modifierFlags: [])
    }

    /// Goes down the File menu to Quick Entry and presses Return. Each ↓ waits until the highlight
    /// has moved, and Return until it stays, so no other command runs.
    @MainActor
    private func chooseQuickEntryFromMenuBar(
        in app: XCUIApplication, _ language: Language, file: StaticString, line: UInt
    ) {
        openMenu(language.fileMenu, steps: 2, in: app, file: file, line: line)  // Dayline, File
        let menu = app.menuBars.menuBarItems[language.fileMenu].firstMatch
        var item = highlightedItem(in: menu)
        // New Task is the first item, Quick Entry the fifth, or the sixth with Ramble.
        for _ in 0..<8 where item != language.quickEntry {
            app.pressKey(.downArrow, modifierFlags: [])
            waitUntil("↓ goes on from \(item ?? "the menu's title")", in: app, file: file, line: line) {
                guard let next = highlightedItem(in: menu), next != item else { return false }
                item = next
                return true
            }
        }
        var previous: String?
        waitUntil(
            "\(language.quickEntry) stays highlighted, last read: \(previous ?? "nothing")", in: app, file: file,
            line: line
        ) {
            let current = highlightedItem(in: menu)
            defer { previous = current }
            return current == language.quickEntry && previous == current
        }
        app.pressKey(.return, modifierFlags: [])
    }

    @MainActor
    private func highlightedItem(in menu: XCUIElement) -> String? {
        guard let tree = try? menu.snapshot() else { return nil }
        return nodes(in: tree).first { $0.elementType == .menuItem && $0.isSelected }?.title
    }

    @MainActor
    private func waitForHighlight(
        _ item: XCUIElement, _ what: String, in app: XCUIApplication, file: StaticString, line: UInt
    ) {
        waitUntil(what, in: app, file: file, line: line) { item.exists && item.isSelected }
    }

    // MARK: - Reading the app

    /// The tasks the window lists: what each row says, by its identifier. A row and what is in it
    /// can share the identifier: one row, however many elements.
    @MainActor
    private func rows(in app: XCUIApplication) -> [String: [String]] {
        guard let tree = try? app.windows.firstMatch.snapshot() else { return [:] }
        let shown = nodes(in: tree).filter { $0.identifier.hasPrefix("task-row-") }
        return Dictionary(grouping: shown, by: { $0.identifier }).mapValues { row in row.map { $0.label } }
    }

    /// Waits until the control says `text`, alone or with more: the destination can add the
    /// server's workspace.
    @MainActor
    private func waitForText(
        _ text: String, of identifier: String, in app: XCUIApplication, file: StaticString, line: UInt
    ) {
        waitForTexts(of: identifier, "“\(text)”", in: app, file: file, line: line) { shown in
            shown.contains { $0.contains(text) }
        }
    }

    /// Waits until the control says `text` and nothing else. A name or a symbol without the words
    /// that explain it ("Launch", "move") is what VoiceOver would read of a control that lost its
    /// label.
    @MainActor
    private func waitForExactText(
        _ text: String, of identifier: String, in app: XCUIApplication, file: StaticString, line: UInt
    ) {
        waitForTexts(of: identifier, "only “\(text)”", in: app, file: file, line: line) { shown in
            !shown.isEmpty && shown.allSatisfy { $0 == text }
        }
    }

    /// What the control says is in its label, its title or its value, depending on the element the
    /// Mac makes of it. `matches` gets those that are not empty.
    @MainActor
    private func waitForTexts(
        of identifier: String, _ what: String, in app: XCUIApplication, file: StaticString, line: UInt,
        _ matches: ([String]) -> Bool
    ) {
        let control = element(identifier, in: app)
        var shown: [String] = []
        waitUntil("\(identifier) says \(what), last read: \(shown)", in: app, file: file, line: line) {
            shown = []
            guard control.exists, let read = try? control.snapshot() else { return false }
            shown = [read.label, read.title, read.value as? String ?? ""].filter { !$0.isEmpty }
            return matches(shown)
        }
    }

    /// `node` and everything in it.
    @MainActor
    private func nodes(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { nodes(in: $0) }
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
