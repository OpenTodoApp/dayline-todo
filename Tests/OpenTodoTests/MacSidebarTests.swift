#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// The Mac's real sidebar (issue #57): its header, the order of its lists, and above all the
/// projects with their progress, which stays in every icon style, at every width, for nested
/// and archived projects, and with one server as with several. Invented data only.
@MainActor
@Suite("Mac sidebar", .serialized)
struct MacSidebarTests {
    /// A project, how much of it is done and what is still open.
    private struct Progress {
        let id: String
        let color: String
        let done: Int
        let open: Int
        var isArchived = false
        var parent: ProjectID?

        var percent: Int { Int((Double(done) / Double(done + open) * 100).rounded()) }
        var identifier: String { "sidebar-project:\(id)" }
    }

    private static let projects = [
        Progress(id: "move", color: "#E5484D", done: 1, open: 3),
        Progress(id: "kitchen", color: "#30A46C", done: 3, open: 1, parent: "move"),
        Progress(id: "blog", color: "#3E63DD", done: 0, open: 12),
        Progress(id: "books", color: "#F76B15", done: 2, open: 0),
        Progress(id: "party", color: "#8E4EC6", done: 4, open: 1, isArchived: true),
    ]

    private static func repository(workspaces: [Workspace] = []) -> FixtureRepository {
        let created = Date(timeIntervalSince1970: 0)
        var tasks: [TaskItem] = []
        for project in projects {
            for index in 0..<(project.done + project.open) {
                tasks.append(
                    TaskItem(
                        id: TaskID("\(project.id)-\(index)"), title: "Task \(index)",
                        completedAt: index < project.done ? Date() : nil, projectID: ProjectID(project.id),
                        createdAt: created))
            }
        }
        return FixtureRepository(
            projects: projects.enumerated().map { index, project in
                Project(
                    id: ProjectID(project.id), name: project.id.capitalized, position: Double(index),
                    parentID: project.parent, color: project.color, isArchived: project.isArchived)
            }, tasks: tasks, workspaces: workspaces)
    }

    private struct Sidebar: View {
        let lists: TaskLists
        let accounts: AppAccounts?
        let defaults: UserDefaults
        @State private var selection: SidebarItem?
        @State private var showsCombinedLists = false

        var body: some View {
            MacSidebar(
                lists: lists, selection: $selection, editor: .constant(nil), deletion: .constant(nil),
                sectionsProject: .constant(nil), failure: .constant(nil), showsCombinedLists: $showsCombinedLists,
                actions: MacSidebarActions(addServer: {}, customize: {})
            )
            .environment(\.serverAccounts, accounts)
            .environment(\.serverNavigation, ServerNavigation())
            .environment(\.routeOwner, lists.owner)
            .defaultAppStorage(defaults)
            .task { await lists.run() }
        }
    }

    /// Runs `body` with the sidebar once its projects are there, all rows open.
    private func withSidebar(
        _ accounts: AppAccounts?, repository: any Repository, owner: RouteOwner = .fixtures,
        style: SidebarStyle = .clear, width: CGFloat = 248, height: CGFloat = 900,
        _ body: (MacAccessibilityReader) async throws -> Void
    ) async throws {
        // One name for all, as the tests run one after the other: a removed domain still
        // leaves an empty file behind.
        let suite = "sidebar-tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(style.rawValue, forKey: SidebarStyle.key)
        defaults.set(true, forKey: MacServerHint.seenKey)
        let sidebar = Sidebar(
            lists: TaskLists(repository: repository, owner: owner), accounts: accounts, defaults: defaults)
        let reader = MacAccessibilityReader(size: CGSize(width: width, height: height), sidebar)
        defer { reader.close() }
        let last = Self.projects.map(\.identifier)
        let isComplete = try await eventually {
            reader.expandRows()
            return last.allSatisfy { id in reader.elements.contains { $0.identifier == id } }
        }
        try #require(isComplete, "\(reader.elements.map(\.identifier))")
        try await body(reader)
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    /// `count` servers with the same projects, the first one open; the third needs a sign-in.
    private func accounts(_ count: Int, workspaces: [Workspace] = []) async throws -> AppAccounts {
        let servers = ["Home", "Work", "Club", "Family", "Studies", "Client"].prefix(count).enumerated().map {
            SwitchingFixture.Server(
                $1, status: $0 == 2 ? .tokenRejected : .active, repository: Self.repository(workspaces: workspaces))
        }
        let session = try SwitchingFixture.session(of: servers)
        await session.waitUntilOpened()
        return AppAccounts.make(fixtures: session)
    }

    // MARK: Project progress

    struct Look: Sendable, CustomTestStringConvertible {
        let style: SidebarStyle
        let width: CGFloat
        let servers: Int
        var testDescription: String { "\(style.rawValue), \(Int(width)) pt, \(servers) servers" }

        /// Every style at the sidebar's smallest and largest width, with one server and with three.
        static let all = SidebarStyle.allCases.flatMap { style in
            [180, 340].flatMap { width in [1, 3].map { Look(style: style, width: width, servers: $0) } }
        }
    }

    @Test("Every project says how much is done and shows its ring and its open tasks", arguments: Look.all)
    func progress(_ look: Look) async throws {
        let accounts = try await accounts(look.servers)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        try await withSidebar(
            accounts, repository: accounts.repository, owner: owner, style: look.style, width: look.width
        ) { reader in
            let counted = try await eventually {
                Self.projects.allSatisfy { reader.element($0.identifier)?.value.contains("\($0.percent)") == true }
            }
            #expect(counted, "\(reader.elements)")
            let bitmap = try #require(reader.bitmap())
            var colored: [String: Int] = [:]
            for project in Self.projects {
                let row = try #require(reader.element(project.identifier))
                #expect(row.label == project.id.capitalized)
                let frame = try #require(row.row)
                #expect(frame.minX >= 0 && frame.maxX <= look.width, "\(project.id): \(frame)")
                let ring = try #require(colorCount(of: project.color, in: frame, of: bitmap))
                #expect(ring > 0, "\(project.id) has a ring in its own color")
                colored[project.id] = ring
                // The count is at the end of the row, where the names here don't reach.
                let end = CGRect(x: look.width - 48, y: frame.minY, width: 40, height: frame.height)
                #expect(drawsSomething(in: end, of: bitmap) == (project.open > 0), "\(project.id): open tasks")
            }
            // The more is done, the more of the ring is filled; at 0 % only its dot is.
            let rings = ["blog", "move", "kitchen", "books"].compactMap { colored[$0] }
            #expect(rings == rings.sorted() && Set(rings).count == rings.count, "\(colored)")
        }
    }

    @Test("Without an account, as on the demo data, the projects show the same")
    func progressWithoutAccount() async throws {
        try await withSidebar(nil, repository: Self.repository()) { reader in
            let counted = try await eventually {
                Self.projects.allSatisfy { reader.element($0.identifier)?.value.contains("\($0.percent)") == true }
            }
            #expect(counted, "\(reader.elements)")
            #expect(reader.element("server-switcher") == nil)
            #expect(reader.element("combined-lists") == nil)
        }
    }

    /// Only this device's own rows: nothing here knows another server's tasks.
    @Test("Combined Lists and a favorite show no count and no progress")
    func noInventedProgress() async throws {
        let accounts = try await accounts(3)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        try await withSidebar(accounts, repository: accounts.repository, owner: owner) { reader in
            #expect(reader.element("combined-lists")?.value == "")
            let projects = reader.elements.filter { $0.value.contains("%") }.map(\.identifier)
            #expect(Set(projects) == Set(Self.projects.map(\.identifier)))
        }
    }

    // MARK: Header and order

    @Test("The header is there only where there is something to choose")
    func header() async throws {
        let one = try await accounts(1)
        let owner = try RouteOwner.account(#require(one.session?.account?.id))
        try await withSidebar(one, repository: one.repository, owner: owner) { reader in
            #expect(reader.element("server-switcher") == nil)
            #expect(reader.element("workspace-switcher") == nil)
        }
        let two = try await accounts(
            1, workspaces: [Workspace(id: "a", name: "Everyday", isDefault: true), Workspace(id: "b", name: "Garden")])
        try await withSidebar(two, repository: two.repository, owner: owner) { reader in
            let isNamed = try await eventually {
                reader.element("workspace-switcher")?.value.contains("Everyday") == true
            }
            #expect(isNamed)
            #expect(reader.element("server-switcher") == nil)
        }
        let three = try await accounts(3)
        try await withSidebar(three, repository: three.repository, owner: owner) { reader in
            let header = try #require(reader.element("server-switcher"))
            #expect(header.role == NSAccessibility.Role.menuButton.rawValue)
            #expect(!header.label.isEmpty)
            #expect(header.value.contains("Home"))
            // What the orange dot stands for.
            #expect(header.value.contains("Club"))
        }
    }

    @Test("Inbox, Today and Upcoming come first, then the other lists, the favorites and the projects")
    func order() async throws {
        let accounts = try await accounts(3)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        try await withSidebar(accounts, repository: accounts.repository, owner: owner) { reader in
            let known = [
                "sidebar-inbox", "sidebar-today", "sidebar-upcoming", "sidebar-filters", "sidebar-reporting",
                "server-favorites-header", "combined-lists", "sidebar-projects", "sidebar-project:move",
                "sidebar-project:kitchen", "sidebar-project:blog", "sidebar-project:books", "sidebar-project:party",
                "sidebar-completed", "sidebar-trash",
            ]
            #expect(reader.elements.map(\.identifier).filter(known.contains) == known)
        }
    }

    /// The hidden list is gone from the sidebar and nothing else is, least of all a project.
    @Test("Hiding a list takes only its own row, and it comes back in its place")
    func hiding() async throws {
        let preferences = SidebarPreferences.shared
        defer { preferences.reset() }
        let accounts = try await accounts(3)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        try await withSidebar(accounts, repository: accounts.repository, owner: owner) { reader in
            var rows: [String] { reader.elements.map(\.identifier) }
            let all = rows
            #expect(all.contains("sidebar-reporting") && all.contains("combined-lists"))

            preferences.setShown(false, row: .reporting)
            let isHidden = try await eventually { rows == all.filter { $0 != "sidebar-reporting" } }
            #expect(isHidden, "\(rows)")
            preferences.setShown(true, row: .reporting)
            preferences.setShowsCombinedLists(false)
            let isOther = try await eventually {
                !rows.contains("combined-lists") && rows.contains("sidebar-reporting")
            }
            #expect(isOther, "\(rows)")
            for project in Self.projects {
                #expect(reader.element(project.identifier)?.value.contains("\(project.percent)") == true)
            }
            preferences.setShowsCombinedLists(true)
            let isBack = try await eventually { rows == all }
            #expect(isBack, "\(rows)")
        }
    }

    // MARK: Header and Help around the lists

    /// Asks for the places, as ``MacAccessibilityReader/bitmap()`` lacks the effect that covers rows
    /// under a bar: nothing is drawn over Help, and the first and last list can leave the bars. In a
    /// window as low as the app allows, with everything open.
    @Test(
        "The message about a hidden list has its own place above Help, and the last list goes above both",
        arguments: [180.0, 340])
    func bottom(width: CGFloat) async throws {
        let preferences = SidebarPreferences.shared
        defer { preferences.reset() }
        let accounts = try await accounts(3)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        try await withSidebar(
            accounts, repository: accounts.repository, owner: owner, width: width, height: 360
        ) { reader in
            let header = try #require(reader.element("server-switcher")).frame
            let help = try #require(reader.element("sidebar-help")).frame
            #expect(header.height > 0 && help.height > 0 && help.maxY <= 360, "\(header), \(help)")
            #expect(try #require(reader.element("sidebar-inbox")?.row).minY >= header.maxY)

            #expect(
                reader.chooseFromContextMenu(
                    of: "sidebar-reporting", ServerText.hide(SidebarStandardRow.reporting.name)))
            var shown: [String: CGRect] = [:]
            let isShown = try await eventually {
                shown = Dictionary(reader.elements.map { ($0.identifier, $0.frame) }) { first, _ in first }
                return shown["sidebar-hidden-undo"] != nil && shown["sidebar-hidden-message"] != nil
            }
            try #require(isShown, "\(shown.keys)")
            let message = try #require(shown["sidebar-hidden-message"])
            let undo = try #require(shown["sidebar-hidden-undo"])
            let helpBelow = try #require(shown["sidebar-help"])
            #expect(message.height > 0 && undo.height > 0)
            #expect(message.maxY <= helpBelow.minY && undo.maxY <= helpBelow.minY, "\(message), \(undo), \(helpBelow)")
            // Beside each other or below each other, as the width has it.
            #expect(!message.intersects(undo) && max(message.maxX, undo.maxX) <= width, "\(message), \(undo)")
            var last = CGRect.zero
            let isAbove = try await eventually {
                reader.scrollToEnd()
                last = reader.element("sidebar-trash")?.row ?? .infinite
                return last.maxY <= min(message.minY, undo.minY)
            }
            #expect(isAbove, "\(last), \(message)")

            #expect(reader.press("sidebar-hidden-undo"))
            let isBack = try await eventually {
                reader.element("sidebar-reporting") != nil && reader.element("sidebar-hidden-message") == nil
            }
            #expect(isBack)
            let isAboveHelp = try await eventually {
                reader.scrollToEnd()
                last = reader.element("sidebar-trash")?.row ?? .infinite
                return last.maxY <= help.minY
            }
            #expect(isAboveHelp, "\(last), \(help)")
        }
    }

    /// In the smallest sidebar "„Berichte“ ist ausgeblendet." lost its end beside Undo. The
    /// message has to have the height all of its text needs, whatever the language.
    @Test(
        "The message about a hidden list is complete in every language, with Undo beside or below it",
        arguments: [180.0, 248, 340])
    func hiddenMessage(width: CGFloat) async throws {
        for language in Bundle.main.localizations where language != "Base" {
            let locale = Locale(identifier: language)
            func text(_ resource: LocalizedStringResource) -> String {
                var resource = resource
                resource.locale = locale
                return String(localized: resource)
            }
            for list in [
                LocalizedStringResource("Reporting", table: "Reporting"),
                LocalizedStringResource("Combined Lists", table: "Servers"),
            ] {
                let message = text(LocalizedStringResource("“\(text(list))” is hidden.", table: "Servers"))
                let undoTitle = text(LocalizedStringResource("Undo", table: "Mac"))
                let reader = MacAccessibilityReader(
                    size: CGSize(width: width, height: 200),
                    MacHiddenListNotice(message: message, undo: {}, expire: {}).environment(\.locale, locale))
                defer { reader.close() }
                let shown = try #require(reader.element("sidebar-hidden-message")).frame
                let undo = try #require(reader.element("sidebar-hidden-undo"))
                let place: Comment = "\(language): \(message) \(shown), \(undo.label) \(undo.frame)"
                #expect(undo.label == undoTitle, place)

                let whole = Text(verbatim: message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                #expect(shown.height >= size(of: whole.frame(width: shown.width), in: locale).height - 0.5, place)
                let button = Button {
                } label: {
                    Text("Undo", tableName: "Mac")
                }.controlSize(.small).fixedSize()
                #expect(undo.frame.width >= size(of: button, in: locale).width - 0.5, place)
                #expect(!shown.intersects(undo.frame), place)
                #expect(min(shown.minX, undo.frame.minX) >= 16, place)
                #expect(max(shown.maxX, undo.frame.maxX) <= width - 16, place)

                if language == "de", width != 248 {
                    let isBelow = undo.frame.minY >= shown.maxY
                    #expect(isBelow == (width == 180), place)
                }
            }
        }
    }

    private func size(of view: some View, in locale: Locale) -> CGSize {
        NSHostingView(rootView: view.environment(\.locale, locale)).fittingSize
    }

    // MARK: In the whole window

    /// The sidebar where the app has it: in the split view of a window with a list and an inspector.
    private struct Shell: View {
        let accounts: AppAccounts
        let owner: RouteOwner
        let defaults: UserDefaults
        let language: String
        @State private var navigation = ServerNavigation()
        @State private var sidebar = ""
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            MacShell(
                repository: accounts.repository, owner: owner, storedSidebar: $sidebar, showsInspector: $inspector,
                hidesSidebar: $hidden
            )
            .environment(\.repository, accounts.repository)
            .environment(\.routeOwner, owner)
            .environment(\.serverAccounts, accounts)
            .environment(\.serverNavigation, navigation)
            .environment(\.locale, Locale(identifier: language))
            .defaultAppStorage(defaults)
        }
    }

    struct Place: Sendable, CustomTestStringConvertible {
        let language: String
        let sidebar: CGFloat
        let height: CGFloat
        var testDescription: String { "\(language), sidebar \(Int(sidebar)) pt, window \(Int(height)) pt high" }

        /// The narrowest and the usual sidebar, in the usual window and in the lowest one.
        static let all = ["en", "de"].flatMap { language in
            [180, 248].flatMap { sidebar in
                [700, 360].map { Place(language: language, sidebar: sidebar, height: $0) }
            }
        }
    }

    /// Runs `body` with a whole window whose sidebar is as wide as a user has dragged it.
    private func withWindow(
        _ place: Place, servers: Int = 2, showsHint: Bool,
        _ body: (_ reader: MacAccessibilityReader, _ defaults: UserDefaults) async throws -> Void
    ) async throws {
        let suite = "sidebar-tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(!showsHint, forKey: MacServerHint.seenKey)
        let accounts = try await accounts(servers)
        let owner = try RouteOwner.account(#require(accounts.session?.account?.id))
        let reader = MacAccessibilityReader(
            size: CGSize(width: 1_100, height: place.height),
            Shell(accounts: accounts, owner: owner, defaults: defaults, language: place.language))
        defer { reader.close() }
        let isThere = try await eventually {
            reader.element("sidebar-help") != nil && reader.element("sidebar-project:blog") != nil
        }
        try #require(isThere, "\(reader.elements.map(\.identifier))")
        let columns = try #require(columns(in: reader.window.contentView))
        columns.setPosition(place.sidebar, ofDividerAt: 0)
        // The column slides in once while the window is new. It has to stay in its place for half a second.
        var looks = 0
        let isLaidOut = try await eventually {
            let help = reader.element("sidebar-help")?.frame ?? .zero
            let isInPlace = abs(help.minX - 16) < 1 && abs(help.width - (place.sidebar - 32)) < 1
            looks = isInPlace ? looks + 1 : 0
            return looks == 10
        }
        try #require(isLaidOut, "\(String(describing: reader.element("sidebar-help")?.frame))")
        try await body(reader, defaults)
    }

    private func columns(in view: NSView?) -> NSSplitView? {
        guard let view else { return nil }
        return view as? NSSplitView ?? view.subviews.lazy.compactMap { columns(in: $0) }.first
    }

    /// Whether a click in the middle of an element reaches the window's content.
    private func isReachable(_ element: MacAccessibilityReader.Element, in window: NSWindow) -> Bool {
        guard let content = window.contentView else { return false }
        let point = CGPoint(x: element.frame.midX, y: content.bounds.height - element.frame.midY)
        return content.hitTest(content.superview?.convert(point, from: nil) ?? point) != nil
    }

    /// The hint's text, broken for a column without a width, made the window's content taller than
    /// the window. The header, the hint's button and Help were then above and below it (issue #56).
    @Test(
        "The header, its hint and Help are in the window, with the hint and without it",
        arguments: Place.all, [true, false])
    func window(_ place: Place, showsHint: Bool) async throws {
        try await withWindow(place, showsHint: showsHint) { reader, _ in
            let window = CGRect(x: 0, y: 0, width: 1_100, height: place.height)
            let columns = try #require(columns(in: reader.window.contentView))
            #expect(columns.convert(columns.bounds, to: nil).height == window.height)

            let header = try #require(reader.element("server-switcher"))
            let help = try #require(reader.element("sidebar-help"))
            let inbox = try #require(reader.element("sidebar-inbox")?.row)
            for element in [header, help] {
                #expect(window.contains(element.frame) && element.isEnabled, "\(element)")
                #expect(isReachable(element, in: reader.window), "\(element)")
            }

            guard showsHint else {
                #expect(reader.element("sidebar-server-hint") == nil)
                #expect(header.frame.maxY <= inbox.minY && inbox.maxY <= help.frame.minY, "\(inbox)")
                return
            }
            let hint = try #require(reader.element("sidebar-server-hint")).frame
            let close = try #require(reader.element("sidebar-server-hint-close"))
            #expect(window.contains(hint) && hint.contains(close.frame), "\(hint), \(close.frame)")
            #expect(isReachable(close, in: reader.window), "\(close)")
            #expect(header.frame.maxY <= hint.minY && hint.maxY <= inbox.minY, "\(header.frame), \(hint), \(inbox)")
            #expect(hint.maxY <= help.frame.minY, "\(hint), \(help.frame)")
            // All of its text, on as many lines as this width needs.
            let whole = size(
                of: MacServerHint(close: {}).frame(width: hint.width), in: Locale(identifier: place.language))
            #expect(hint.height >= whole.height - 0.5, "\(hint), \(whole)")
        }
    }

    @Test("Closing the hint keeps it closed and moves only the lists, up to the header", arguments: ["en", "de"])
    func closingTheHint(language: String) async throws {
        let place = Place(language: language, sidebar: 180, height: 700)
        let known = ["server-switcher", "sidebar-inbox", "sidebar-today", "sidebar-project:blog", "sidebar-help"]
        func frames(_ reader: MacAccessibilityReader) -> [CGRect?] {
            known.map { id in reader.element(id).map { $0.row ?? $0.frame } }
        }
        var without: [CGRect?] = []
        try await withWindow(place, showsHint: false) { reader, _ in without = frames(reader) }
        try #require(without.allSatisfy { $0 != nil })
        try await withWindow(place, showsHint: true) { reader, defaults in
            #expect(frames(reader).first == without.first)
            #expect(frames(reader) != without)
            #expect(!defaults.bool(forKey: MacServerHint.seenKey))
            #expect(reader.press("sidebar-server-hint-close"))
            let isClosed = try await eventually {
                reader.element("sidebar-server-hint") == nil && frames(reader) == without
            }
            #expect(isClosed, "\(frames(reader)), \(without)")
            #expect(defaults.bool(forKey: MacServerHint.seenKey))
        }
    }

    /// The other bar of the sidebar that wraps a text: above Help, for a moment.
    @Test("The message about a hidden list leaves the header and Help in the window", arguments: Place.all)
    func hiddenMessageInTheWindow(_ place: Place) async throws {
        let preferences = SidebarPreferences.shared
        defer { preferences.reset() }
        try await withWindow(place, showsHint: true) { reader, _ in
            let header = try #require(reader.element("server-switcher")).frame
            let title = ServerText.hide(SidebarStandardRow.reporting.name)
            try #require(
                try await eventually { reader.chooseFromContextMenu(of: "sidebar-reporting", title) })
            try #require(try await eventually { reader.element("sidebar-hidden-undo") != nil })
            let window = CGRect(x: 0, y: 0, width: 1_100, height: place.height)
            let shown = [
                "server-switcher", "sidebar-server-hint", "sidebar-hidden-message", "sidebar-hidden-undo",
                "sidebar-help",
            ].map { ($0, reader.element($0)?.frame ?? .null) }
            for (id, frame) in shown { #expect(window.contains(frame), "\(id): \(frame)") }
            #expect(shown[0].1 == header)
        }
    }

    @Test("With one server the lists start at the top of the window, without a header or a hint")
    func windowWithOneServer() async throws {
        for place in [
            Place(language: "de", sidebar: 180, height: 360), Place(language: "en", sidebar: 248, height: 700),
        ] {
            try await withWindow(place, servers: 1, showsHint: true) { reader, _ in
                #expect(reader.element("server-switcher") == nil && reader.element("sidebar-server-hint") == nil)
                let inbox = try #require(reader.element("sidebar-inbox")?.row)
                let help = try #require(reader.element("sidebar-help"))
                #expect(inbox.minY >= 0 && inbox.minY < 20, "\(inbox)")
                #expect(help.frame.maxY <= place.height && isReachable(help, in: reader.window), "\(help)")
            }
        }
    }

    // MARK: After a switch

    /// The shell on what ``AccountWindow`` gives it, as `MacRootView` builds it.
    private struct AccountShell: View {
        @Environment(\.repository) private var repository
        @Environment(\.routeOwner) private var owner
        @Environment(\.repositoryUndoScope) private var undoScope
        @Environment(\.taskEditDrafts) private var editDrafts
        @Environment(\.serverNavigation) private var navigation
        @Binding var sidebar: String
        @Binding var inspector: Bool
        @Binding var hidden: Bool
        let opened: (ServerNavigation?) -> Void

        var body: some View {
            MacShell(
                repository: repository, owner: owner, undoScope: undoScope, editDrafts: editDrafts,
                storedSidebar: $sidebar, showsInspector: $inspector, hidesSidebar: $hidden
            )
            .onAppear { opened(navigation) }
        }
    }

    /// A main window's content in the app's own ``AccountWindow``, which makes it again for every
    /// account. What the window keeps is outside of it.
    private struct AccountContent: View {
        let accounts: AppAccounts
        let defaults: UserDefaults
        let language: String
        var stage = Stage()
        let opened: (ServerNavigation?) -> Void
        @State private var sidebar = ""
        @State private var inspector = true
        @State private var hidden = false

        var body: some View {
            Group {
                if !stage.isEmpty {
                    AccountShell(sidebar: $sidebar, inspector: $inspector, hidden: $hidden, opened: opened)
                } else {
                    // Fills the window: around nothing at all SwiftUI shrinks it, and the shell
                    // then comes back in a window too narrow for its sidebar.
                    Color.clear
                }
            }
            .modifier(AccountWindow(accounts: accounts, scenePhase: .inactive))
            .environment(\.locale, Locale(identifier: language))
            .defaultAppStorage(defaults)
            // The header's symbol is found by its color, whatever this Mac's accent is.
            .tint(.blue)
        }
    }

    /// Takes the content out of a window whose ``AccountWindow`` stays.
    @Observable
    final class Stage {
        var isEmpty = false
    }

    /// A window in which servers are switched.
    struct SwitchingWindow: Sendable, CustomTestStringConvertible {
        let language: String
        let width: CGFloat
        let height: CGFloat
        let showsHint: Bool
        var testDescription: String {
            "\(language), \(Int(width)) × \(Int(height)) pt, \(showsHint ? "with" : "without") the hint"
        }

        /// The usual window and a small one, each way round.
        static let all = [
            Self(language: "en", width: 1_100, height: 700, showsHint: true),
            Self(language: "de", width: 1_100, height: 360, showsHint: true),
            Self(language: "de", width: 700, height: 700, showsHint: false),
            Self(language: "en", width: 700, height: 360, showsHint: false),
        ]
    }

    /// Where the parts are that a switch must not move.
    private struct Layout: Equatable {
        let header: CGRect
        let help: CGRect
        /// Down to where the title bar covers the content.
        let titleBar: CGFloat
        /// Where each item of the toolbar starts, in the toolbar's order.
        let toolbar: [CGFloat]

        @MainActor
        init?(_ reader: MacAccessibilityReader) {
            let elements = reader.elements
            guard let header = elements.first(where: { $0.identifier == "server-switcher" }),
                let help = elements.first(where: { $0.identifier == "sidebar-help" })
            else { return nil }
            self.header = header.frame
            self.help = help.frame
            titleBar = reader.window.frame.height - reader.window.contentLayoutRect.maxY
            toolbar = (reader.window.toolbar?.items ?? []).compactMap(\.view).map {
                $0.convert($0.bounds, to: nil).minX
            }
        }

        /// The same items in the same places, but for the few points that AppKit puts before the
        /// first one in some layouts.
        func hasToolbar(of other: Layout) -> Bool {
            toolbar.count == other.toolbar.count
                && zip(toolbar, other.toolbar).allSatisfy { abs($0 - $1) <= 8 }
        }
    }

    private func splitViews(in view: NSView?) -> [NSSplitView] {
        guard let view else { return [] }
        return (view as? NSSplitView).map { [$0] } ?? view.subviews.flatMap { splitViews(in: $0) }
    }

    /// The layout once `isReady` and nothing has moved for half a second.
    private func layout(of reader: MacAccessibilityReader, when isReady: () -> Bool) async throws -> Layout {
        var last: Layout?
        var looks = 0
        let isSteady = try await eventually {
            guard isReady(), let layout = Layout(reader) else {
                looks = 0
                return false
            }
            looks = layout == last ? looks + 1 : 0
            last = layout
            return looks == 10
        }
        try #require(isSteady, "\(String(describing: last)), \(reader.elements.map(\.identifier))")
        return try #require(last)
    }

    /// The next account's sidebar lost the title bar's height when the last one's had faded out
    /// after it came. The header was then behind the window's buttons, and the bell where the
    /// sidebar's button belongs, after every other switch (issue #56).
    @Test(
        "Switching servers leaves the header below the title bar and the toolbar as it was",
        arguments: SwitchingWindow.all)
    func switchingServers(_ place: SwitchingWindow) async throws {
        let suite = "sidebar-tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(!place.showsHint, forKey: MacServerHint.seenKey)
        let accounts = try await accounts(2)
        var navigation: ServerNavigation?
        let reader = MacAccessibilityReader(
            size: CGSize(width: place.width, height: place.height), hasToolbar: true,
            AccountContent(accounts: accounts, defaults: defaults, language: place.language) { navigation = $0 })
        defer { reader.close() }
        let window = reader.window
        let first = try await layout(of: reader) { navigation != nil && reader.element("sidebar-inbox") != nil }
        #expect((reader.element("sidebar-server-hint") != nil) == place.showsHint)
        #expect(first.titleBar > 0 && !first.toolbar.isEmpty)

        for server in ["Work", "Home", "Work"] {
            navigation?.switchServer(to: AccountID(rawValue: server), accounts: accounts)
            let now = try await layout(of: reader) {
                splitViews(in: window.contentView).count == 1
                    && reader.element("server-switcher")?.value.hasPrefix(server) == true
            }
            let place: Comment = "\(server): \(now), before: \(first)"
            #expect(now.header.minY >= now.titleBar, place)
            #expect(now.header.minY == first.header.minY && now.help.maxY == first.help.maxY, place)
            #expect(now.titleBar == first.titleBar && now.hasToolbar(of: first), place)
            #expect(isInSidebar(now.header, of: window), place)
            // Drawn there too, and nothing of it under the title bar.
            let bitmap = try #require(reader.bitmap())
            let above = CGRect(x: now.header.minX, y: 0, width: now.header.width, height: now.titleBar)
            #expect(drawsColor(in: now.header, of: bitmap) && !drawsColor(in: above, of: bitmap), place)
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                let button = try #require(window.standardWindowButton(kind))
                let bottom = window.frame.height - button.convert(button.bounds, to: nil).minY
                #expect(bottom <= now.header.minY, place)
            }
            #expect(reader.element("sidebar-server-hint") == nil)
        }
    }

    /// Whether a click in the middle of an element's frame reaches the sidebar, and not the title bar.
    private func isInSidebar(_ element: CGRect, of window: NSWindow) -> Bool {
        guard let frame = window.contentView?.superview,
            let sidebar = splitViews(in: window.contentView).first?.arrangedSubviews.first
        else { return false }
        let point = CGPoint(x: element.midX, y: window.frame.height - element.midY)
        return frame.hitTest(point)?.isDescendant(of: sidebar) == true
    }

    // MARK: The hint and a switch

    /// Another server chosen in the header's menu, and how long it takes to open.
    struct Choice: Sendable, CustomTestStringConvertible {
        let language: String
        /// One of the server's workspaces, and not the server itself.
        let isWorkspace: Bool
        /// Over before a header sees it. Otherwise the header says that it is switching.
        let isQuick: Bool
        var testDescription: String {
            "\(language), \(isWorkspace ? "workspace" : "server"), \(isQuick ? "quick" : "slow")"
        }

        static let all = [
            Self(language: "en", isWorkspace: false, isQuick: true),
            Self(language: "de", isWorkspace: true, isQuick: true),
            Self(language: "de", isWorkspace: false, isQuick: false),
            Self(language: "en", isWorkspace: true, isQuick: false),
        ]

        /// What the menu's row does.
        @MainActor
        func choose(_ server: AccountID, in navigation: ServerNavigation, _ accounts: AppAccounts) {
            if isWorkspace {
                navigation.open(.init(workspace: "garden", owner: .account(server)), accounts: accounts)
            } else {
                navigation.switchServer(to: server, accounts: accounts)
            }
        }
    }

    /// A main window in the app's own ``AccountWindow``, once its sidebar is there.
    private struct MainWindow {
        let reader: MacAccessibilityReader
        let stage: Stage
        let navigation: ServerNavigation
        let layout: Layout

        @MainActor var header: String? { reader.element("server-switcher")?.value }
        @MainActor var showsHint: Bool { reader.element("sidebar-server-hint") != nil }
    }

    /// Runs `body` with two servers as at the first launch with them: nothing is stored about the
    /// hint. `open` opens one more window.
    private func withMainWindows(
        _ language: String,
        _ body: (_ accounts: AppAccounts, _ defaults: UserDefaults, _ open: () async throws -> MainWindow)
            async throws -> Void
    ) async throws {
        let suite = "sidebar-tests"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let accounts = try await accounts(
            2,
            workspaces: [
                Workspace(id: "everyday", name: "Everyday", isDefault: true), Workspace(id: "garden", name: "Garden"),
            ])
        var readers: [MacAccessibilityReader] = []
        defer { for reader in readers { reader.close() } }
        try #require(defaults.object(forKey: MacServerHint.seenKey) == nil)
        try await body(accounts, defaults) {
            var navigation: ServerNavigation?
            let stage = Stage()
            let reader = MacAccessibilityReader(
                size: CGSize(width: 1_100, height: 700), hasToolbar: true,
                AccountContent(accounts: accounts, defaults: defaults, language: language, stage: stage) {
                    navigation = $0
                })
            readers.append(reader)
            let first = try await layout(of: reader) {
                navigation != nil && reader.element("sidebar-inbox") != nil
            }
            return MainWindow(reader: reader, stage: stage, navigation: try #require(navigation), layout: first)
        }
    }

    /// A quick switch is often over before the header is updated, and the next account has a header
    /// of its own. Neither of them saw it then, so the hint stayed (issue #56). Whether the update
    /// comes first is up to the system, so here the header is away for as long as a quick switch takes.
    @Test("Choosing another server or its workspace takes the hint away, however fast it opens", arguments: Choice.all)
    func hintAfterSwitch(_ choice: Choice) async throws {
        try await withMainWindows(choice.language) { accounts, defaults, open in
            let work = AccountID(rawValue: "Work")
            let window = try await open()
            #expect(window.showsHint)

            if choice.isQuick {
                window.stage.isEmpty = true
                let isAway = try await eventually { window.header == nil && !window.showsHint }
                try #require(isAway && defaults.object(forKey: MacServerHint.seenKey) == nil)
                choice.choose(work, in: window.navigation, accounts)
                let isOver = try await eventually {
                    accounts.session?.account?.id == work && !window.navigation.isOpeningServer
                }
                try #require(isOver)
                window.stage.isEmpty = false
            } else {
                let (stream, gate) = AsyncStream.makeStream(of: Void.self)
                accounts.session?.prepareForServerChange = {
                    for await _ in stream { break }
                    return true
                }
                choice.choose(work, in: window.navigation, accounts)
                let saysSo = try await eventually { window.header == ServerText.switching(to: "Work") }
                #expect(saysSo && !window.showsHint, "\(String(describing: window.header))")
                #expect(accounts.session?.account?.id != work)
                gate.yield()
            }

            // Its header is where the last account's was, and a new window has no hint either.
            let now = try await layout(of: window.reader) {
                splitViews(in: window.reader.window.contentView).count == 1
                    && window.header == (choice.isWorkspace ? "Work, Garden" : "Work, Everyday")
            }
            #expect(!window.showsHint && defaults.bool(forKey: MacServerHint.seenKey))
            #expect(now.header == window.layout.header && now.titleBar == window.layout.titleBar, "\(now)")
            let next = try await open()
            #expect(!next.showsHint && next.layout.header == now.header)
        }
    }

    @Test("Without a switch the hint stays in every window, and closing it closes it in all", arguments: ["en", "de"])
    func hintWithoutSwitch(language: String) async throws {
        try await withMainWindows(language) { accounts, defaults, open in
            let home = AccountID(rawValue: "Home")
            let first = try await open()
            #expect(first.showsHint)
            // The open server, and its other workspace.
            first.navigation.switchServer(to: home, accounts: accounts)
            first.navigation.open(.init(workspace: "garden", owner: .account(home)), accounts: accounts)
            let showsWorkspace = try await eventually { first.header == "Home, Garden" }
            #expect(showsWorkspace, "\(String(describing: first.header))")
            let second = try await open()
            #expect(first.showsHint && second.showsHint)
            first.reader.close()
            let third = try await open()
            #expect(second.showsHint && third.showsHint)
            #expect(defaults.object(forKey: MacServerHint.seenKey) == nil)

            #expect(third.reader.press("sidebar-server-hint-close"))
            let isClosed = try await eventually { !second.showsHint && !third.showsHint }
            #expect(isClosed && defaults.bool(forKey: MacServerHint.seenKey))
            third.navigation.switchServer(to: AccountID(rawValue: "Work"), accounts: accounts)
            let isOpen = try await eventually { second.header == "Work, Everyday" && third.header == "Work, Everyday" }
            #expect(isOpen && !second.showsHint && !third.showsHint)
        }
    }

    // MARK: Pixels

    /// How many of the bitmap's pixels in `frame` have the hue of `color`.
    private func colorCount(of color: String, in frame: CGRect, of bitmap: NSBitmapImageRep) -> Int? {
        guard let hue = hue(of: color) else { return nil }
        return pixels(in: frame, of: bitmap).count { pixel in
            guard pixel.saturationComponent > 0.35, pixel.brightnessComponent > 0.25 else { return false }
            let distance = abs(pixel.hueComponent - hue)
            return min(distance, 1 - distance) < 0.045
        }
    }

    private func drawsSomething(in frame: CGRect, of bitmap: NSBitmapImageRep) -> Bool {
        let brightness = pixels(in: frame, of: bitmap).map(\.brightnessComponent)
        guard let lightest = brightness.max(), let darkest = brightness.min() else { return false }
        return lightest - darkest > 0.1
    }

    private func drawsColor(in frame: CGRect, of bitmap: NSBitmapImageRep) -> Bool {
        pixels(in: frame, of: bitmap).contains { $0.alphaComponent > 0.5 && $0.saturationComponent > 0.35 }
    }

    private func pixels(in frame: CGRect, of bitmap: NSBitmapImageRep) -> [NSColor] {
        let scale = CGFloat(bitmap.pixelsWide) / bitmap.size.width
        let columns = max(0, Int(frame.minX * scale))..<min(bitmap.pixelsWide, Int(frame.maxX * scale))
        let rows = max(0, Int(frame.minY * scale))..<min(bitmap.pixelsHigh, Int(frame.maxY * scale))
        return rows.flatMap { y in
            columns.compactMap { x in bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) }
        }
    }

    private func hue(of color: String) -> CGFloat? {
        guard let value = Int(color.dropFirst(), radix: 16) else { return nil }
        return NSColor(
            srgbRed: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255, alpha: 1
        ).hueComponent
    }
}
#endif
