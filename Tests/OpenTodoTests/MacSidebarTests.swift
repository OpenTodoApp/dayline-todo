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
        let counts: ProjectCountsModel
        let accounts: AppAccounts?
        let defaults: UserDefaults
        @State private var selection: SidebarItem?
        @State private var showsCombinedLists = false

        var body: some View {
            MacSidebar(
                lists: lists, counts: counts, selection: $selection, editor: .constant(nil), deletion: .constant(nil),
                sectionsProject: .constant(nil), failure: .constant(nil), showsCombinedLists: $showsCombinedLists,
                actions: MacSidebarActions(addServer: {}, customize: {})
            )
            .environment(\.serverAccounts, accounts)
            .environment(\.serverNavigation, ServerNavigation())
            .environment(\.routeOwner, lists.owner)
            .defaultAppStorage(defaults)
            .task { await lists.run() }
            .task { await counts.run() }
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
            lists: TaskLists(repository: repository, owner: owner),
            counts: ProjectCountsModel(repository: repository), accounts: accounts, defaults: defaults)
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
