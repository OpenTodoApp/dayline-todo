import Foundation
import Testing
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel

/// The Labs sidebar across several servers: pins, order, hidden projects and saved views
/// are references kept on the device; only projects of the sources passed in show.
@Suite("Lab sidebar")
@MainActor
struct LabSidebarModelTests {
    private static let home = RouteOwner.account(AccountID(rawValue: "a-home"))
    private static let work = RouteOwner.account(AccountID(rawValue: "a-work"))

    /// Two invented servers that share the project ID `p1`.
    private static let sources = [
        LabProjectSource(
            owner: home, name: "Home",
            projects: [
                Project(id: "p2", name: "Garden", position: 2),
                Project(id: "p1", name: "Kitchen", position: 1),
                Project(id: "p3", name: "Attic", position: 3, isArchived: true),
            ]
        ),
        LabProjectSource(
            owner: work, name: "Work",
            projects: [
                Project(id: "p1", name: "Launch", position: 1),
                Project(id: "p4", name: "Büro", position: 2),
            ]
        ),
    ]

    private static func ref(_ id: ProjectID, _ owner: RouteOwner) -> ProjectRef { ProjectRef(id, owner: owner) }

    private func names(_ rows: [LabSidebarContent.Row]) -> [String] { rows.map(\.name) }

    @Test("One section per source, by position, with owner labels and no archived projects")
    func sections() {
        let content = LabSidebarLayout().content(for: Self.sources)
        #expect(content.sources.map(\.name) == ["Home", "Work"])
        #expect(names(content.sources[0].rows) == ["Kitchen", "Garden"])
        #expect(names(content.sources[1].rows) == ["Launch", "Büro"])
        #expect(content.sources[1].rows.map(\.ownerName) == ["Work", "Work"])
        #expect(content.pinned.isEmpty)
        #expect(content.hidden.isEmpty)
    }

    @Test("A favorite names its owner and stays in its server's tree")
    func pins() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("p2", Self.home), true)
        layout.setPinned(Self.ref("p2", Self.home), true)
        let content = layout.content(for: Self.sources)
        #expect(names(content.pinned) == ["Launch", "Garden"])
        #expect(content.pinned.map(\.ownerName) == ["Work", "Home"])
        #expect(names(content.sources[0].rows) == ["Kitchen", "Garden"])
        #expect(content.sources[0].rows.map(\.isPinned) == [false, true], "Work's p1 is the favorite, not Home's")
        #expect(names(content.sources[1].rows) == ["Launch", "Büro"])
        #expect(content.sources[1].rows.map(\.isPinned) == [true, false])

        layout.setPinned(Self.ref("p1", Self.work), false)
        #expect(names(layout.content(for: Self.sources).pinned) == ["Garden"])
    }

    @Test("Nothing of a missing source or a missing project shows, and it is kept")
    func missingSources() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("gone", Self.home), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        layout.addView(name: "Mine", projects: [Self.ref("p1", Self.work)], id: "v1")

        let homeOnly = layout.content(for: [Self.sources[0]])
        #expect(homeOnly.pinned.isEmpty)
        #expect(homeOnly.hidden.isEmpty)
        #expect(homeOnly.sources.isEmpty, "The view's only member is on the missing server")
        #expect(homeOnly.isEmpty)
        #expect(layout.content(for: []).isEmpty)

        let both = layout.content(for: Self.sources)
        #expect(names(both.pinned) == ["Launch"])
        #expect(names(both.hidden) == ["Büro"])
    }

    @Test("Two sources of one owner: only the first counts")
    func duplicateOwner() {
        let twice = [Self.sources[0], LabProjectSource(owner: Self.home, name: "Copy", projects: [Project(id: "x", name: "X")])]
        let content = LabSidebarLayout().content(for: twice)
        #expect(content.sources.map(\.name) == ["Home"])
    }

    @Test("Hidden projects leave their section and the pins, and come back")
    func hiding() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setHidden(Self.ref("p1", Self.home), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        var content = layout.content(for: Self.sources)
        #expect(content.pinned.isEmpty)
        #expect(names(content.sources[0].rows) == ["Garden"])
        #expect(names(content.hidden) == ["Kitchen", "Büro"])

        layout.setHidden(Self.ref("p1", Self.home), false)
        content = layout.content(for: Self.sources)
        #expect(names(content.pinned) == ["Kitchen"])
        #expect(names(content.hidden) == ["Büro"])
    }

    @Test("Reordering one source leaves the other alone; new projects follow")
    func reordering() {
        var layout = LabSidebarLayout()
        let shown = [Self.ref("p1", Self.home), Self.ref("p2", Self.home)]
        layout.moveProjects(of: Self.sources[0], shown: shown, fromOffsets: [1], toOffset: 0)
        #expect(names(layout.content(for: Self.sources).sources[0].rows) == ["Garden", "Kitchen"])
        #expect(names(layout.content(for: Self.sources).sources[1].rows) == ["Launch", "Büro"])

        var grown = Self.sources
        grown[0].projects.append(Project(id: "p0", name: "Early", position: 0))
        #expect(names(layout.content(for: grown).sources[0].rows) == ["Garden", "Kitchen", "Early"])
    }

    @Test("Reordering the shown rows keeps hidden rows in their slots")
    func reorderingAroundHidden() {
        let source = LabProjectSource(
            owner: Self.home, name: "Home",
            projects: (1...4).map { Project(id: ProjectID(rawValue: "p\($0)"), name: "N\($0)", position: Double($0)) }
        )
        var layout = LabSidebarLayout()
        layout.setHidden(Self.ref("p2", Self.home), true)
        let shown = layout.content(for: [source]).sources[0].rows.map(\.ref)
        layout.moveProjects(of: source, shown: shown, fromOffsets: [2], toOffset: 0)
        #expect(names(layout.content(for: [source]).sources[0].rows) == ["N4", "N1", "N3"])
        layout.setHidden(Self.ref("p2", Self.home), false)
        #expect(names(layout.content(for: [source]).sources[0].rows) == ["N4", "N2", "N1", "N3"])
    }

    @Test("Pins reorder across servers; rows of another list are refused")
    func reorderingPins() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setPinned(Self.ref("p4", Self.work), true)
        layout.movePinned(shown: layout.pinned, fromOffsets: [0], toOffset: 3)
        #expect(names(layout.content(for: Self.sources).pinned) == ["Launch", "Büro", "Kitchen"])

        let before = layout
        layout.movePinned(shown: [Self.ref("p2", Self.home)], fromOffsets: [0], toOffset: 1)
        #expect(layout == before)
    }

    @Test("A view shows the projects added to it and those matching its filter")
    func views() {
        var layout = LabSidebarLayout()
        #expect(layout.addView(name: "  ") == nil)
        layout.addView(name: " Focus ", filter: "buro", id: "v1")
        #expect(layout.activeView?.name == "Focus")
        layout.setProject(Self.ref("p1", Self.home), inView: "v1", true)
        layout.setPinned(Self.ref("p1", Self.work), true)

        var content = layout.content(for: Self.sources)
        #expect(content.pinned.isEmpty, "The pinned project is not in the view")
        #expect(names(content.sources.flatMap(\.rows)) == ["Kitchen", "Büro"])

        layout.setProject(Self.ref("p1", Self.home), inView: "v1", false)
        content = layout.content(for: Self.sources)
        #expect(names(content.sources.flatMap(\.rows)) == ["Büro"])

        layout.renameView("v1", to: "Office")
        layout.renameView("v1", to: "")
        #expect(layout.views.map(\.name) == ["Office"])

        layout.activateView(nil)
        #expect(layout.content(for: Self.sources).sources.count == 2)
        layout.activateView("unknown")
        #expect(layout.activeView == nil)
        layout.activateView("v1")
        layout.removeView("v1")
        #expect(layout.activeView == nil)
        #expect(layout.views.isEmpty)
    }

    @Test("A view without members or a filter shows nothing")
    func emptyView() {
        var layout = LabSidebarLayout()
        layout.addView(name: "Empty", id: "v1")
        #expect(layout.content(for: Self.sources).isEmpty)
    }

    @Test("The filter narrows every section, ignoring case and accents")
    func filter() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setHidden(Self.ref("p2", Self.home), true)
        let content = layout.content(for: Self.sources, filter: " BURO ")
        #expect(content.pinned.isEmpty)
        #expect(names(content.sources.flatMap(\.rows)) == ["Büro"])
        #expect(content.hidden.isEmpty)
        #expect(names(layout.content(for: Self.sources, filter: "gar").hidden) == ["Garden"])
    }

    @Test("Forgetting an owner drops its references only")
    func forgetting() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("p1", Self.home), true)
        layout.setPinned(Self.ref("p1", Self.work), true)
        layout.setHidden(Self.ref("p4", Self.work), true)
        layout.addView(name: "Both", projects: [Self.ref("p1", Self.home), Self.ref("p1", Self.work)], id: "v1")
        layout.forget(Self.work)
        #expect(layout.pinned == [Self.ref("p1", Self.home)])
        #expect(layout.hidden.isEmpty)
        #expect(layout.views[0].projects == [Self.ref("p1", Self.home)])
    }

    @Test("The layout survives a relaunch; other versions and damaged data give an empty one")
    func storage() throws {
        let suite = "LabSidebarModelTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LabSidebarStore(defaults: defaults, key: "labs")

        let model = LabSidebarModel(store: store)
        #expect(model.layout == LabSidebarLayout())
        model.update { _ in }
        #expect(defaults.data(forKey: "labs") == nil, "Nothing is written without a change")
        model.update {
            $0.setPinned(Self.ref("p1", Self.work), true)
            $0.setHidden(Self.ref("p2", Self.home), true)
            $0.addView(name: "Focus", filter: "la", id: "v1")
        }
        #expect(LabSidebarModel(store: store).layout == model.layout)

        let data = try #require(defaults.data(forKey: "labs"))
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\"version\":1"))
        for key in ["excludedSpaces", "foldedServers", "foldedProjects"] {
            #expect(!text.contains(key), "As stored before these existed, which still loads")
        }
        for name in ["Launch", "Garden", "Home", "Work"] {
            #expect(!text.contains(name), "No project or server name is stored")
        }

        defaults.set(Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":2").utf8), forKey: "labs")
        #expect(store.load() == LabSidebarLayout())
        defaults.set(Data("{".utf8), forKey: "labs")
        #expect(store.load() == LabSidebarLayout())
    }
}

/// The project tree of each server: nesting, folding and the choice of workspaces.
@Suite("Lab sidebar tree")
@MainActor
struct LabSidebarTreeTests {
    private static let home = RouteOwner.account(AccountID(rawValue: "a-home"))
    private static let work = RouteOwner.account(AccountID(rawValue: "a-work"))

    /// House > (Kitchen > Sink, Attic), Office (in the workspace Team) > Desk, Street. Desk
    /// carries no workspace of its own, Street one the account is not in.
    private static let projects = [
        Project(id: "street", name: "Street", position: 3, workspaceID: "foreign"),
        Project(id: "desk", name: "Desk", position: 0, parentID: "office"),
        Project(id: "office", name: "Office", position: 2, workspaceID: "team"),
        Project(id: "attic", name: "Attic", position: 2, parentID: "house"),
        Project(id: "sink", name: "Sink", position: 0, parentID: "kitchen"),
        Project(id: "kitchen", name: "Kitchen", position: 1, parentID: "house"),
        Project(id: "house", name: "House", position: 1),
    ]
    private static let workspaces = [
        Workspace(id: "default", name: "Personal", isDefault: true),
        Workspace(id: "team", name: "Team"),
    ]
    /// Two servers with the same projects and workspaces, IDs included.
    private static let sources = [
        LabProjectSource(owner: home, name: "Home", projects: projects, workspaces: workspaces),
        LabProjectSource(owner: work, name: "Work", projects: projects, workspaces: workspaces),
    ]
    private static let everything = ["House", "Kitchen", "Sink", "Attic", "Office", "Desk", "Street"]

    private static func ref(_ id: ProjectID, _ owner: RouteOwner) -> ProjectRef { ProjectRef(id, owner: owner) }

    private func rows(
        _ layout: LabSidebarLayout, _ owner: RouteOwner, filter: String = "",
        sources: [LabProjectSource] = Self.sources
    ) -> [LabSidebarContent.Row] {
        layout.content(for: sources, filter: filter).sources.first { $0.owner == owner }?.rows ?? []
    }

    private func names(
        _ layout: LabSidebarLayout, _ owner: RouteOwner, filter: String = "",
        sources: [LabProjectSource] = Self.sources
    ) -> [String] {
        rows(layout, owner, filter: filter, sources: sources).map(\.name)
    }

    @Test("Sub-projects follow their parent at any depth; only parents fold")
    func nesting() {
        let tree = rows(LabSidebarLayout(), Self.home)
        #expect(tree.map(\.name) == Self.everything)
        #expect(tree.map(\.depth) == [0, 1, 2, 1, 0, 1, 0])
        #expect(tree.map(\.isExpanded) == [true, true, nil, nil, true, nil, nil])
    }

    @Test("A sub-project whose parent is hidden or not in the view is at the top level")
    func missingParent() {
        var layout = LabSidebarLayout()
        layout.setHidden(Self.ref("kitchen", Self.home), true)
        let tree = rows(layout, Self.home)
        #expect(tree.first { $0.name == "Sink" }?.depth == 0)
        #expect(tree.first { $0.name == "Attic" }?.depth == 1)

        layout.addView(name: "Attics", filter: "attic", id: "v1")
        #expect(names(layout, Self.home) == ["Attic"])
        #expect(rows(layout, Self.home).map(\.depth) == [0])
    }

    @Test("Projects in a parent cycle still show once each")
    func cycle() {
        let source = LabProjectSource(
            owner: Self.home, name: "Home",
            projects: [
                Project(id: "a", name: "A", position: 1, parentID: "b"),
                Project(id: "b", name: "B", position: 2, parentID: "a"),
            ])
        #expect(names(LabSidebarLayout(), Self.home, sources: [source]) == ["A", "B"])
    }

    @Test("Folding a project hides everything below it, on its own server only")
    func foldingProjects() {
        var layout = LabSidebarLayout()
        layout.toggleProject(Self.ref("kitchen", Self.home))
        #expect(names(layout, Self.home) == ["House", "Kitchen", "Attic", "Office", "Desk", "Street"])
        layout.toggleProject(Self.ref("house", Self.home))
        #expect(names(layout, Self.home) == ["House", "Office", "Desk", "Street"])
        #expect(rows(layout, Self.home).map(\.isExpanded) == [false, true, nil, nil])
        #expect(names(layout, Self.work) == Self.everything)

        layout.toggleProject(Self.ref("house", Self.home))
        #expect(
            names(layout, Self.home) == ["House", "Kitchen", "Attic", "Office", "Desk", "Street"],
            "Unfolding the parent keeps the folded child folded")
        layout.toggleProject(Self.ref("kitchen", Self.home))
        #expect(layout == LabSidebarLayout(), "Nothing is left behind")
    }

    @Test("A search looks into folded projects and servers")
    func searchingFolded() {
        var layout = LabSidebarLayout()
        layout.toggleServer(Self.home)
        layout.toggleProject(Self.ref("house", Self.home))
        layout.toggleProject(Self.ref("kitchen", Self.home))
        #expect(names(layout, Self.home, filter: "sink") == ["Sink"])
        #expect(layout.showsProjects(of: Self.home, filter: "sink"))
        #expect(!layout.showsProjects(of: Self.home, filter: "  "))

        let all = rows(layout, Self.home, filter: "i")
        #expect(all.map(\.name) == ["Kitchen", "Sink", "Attic", "Office"])
        #expect(all.allSatisfy { $0.isExpanded == nil }, "Nothing folds during a search")
    }

    @Test("Folding a server leaves the other server and the favorites alone")
    func foldingServers() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("sink", Self.home), true)
        layout.toggleProject(Self.ref("house", Self.home))
        layout.toggleServer(Self.home)
        #expect(!layout.showsProjects(of: Self.home))
        #expect(layout.showsProjects(of: Self.work))

        let favorites = layout.content(for: Self.sources).pinned
        #expect(favorites.map(\.ref) == [Self.ref("sink", Self.home)])
        #expect(favorites.map(\.depth) == [0])
        #expect(favorites.map(\.isExpanded) == [nil])

        layout.toggleServer(Self.home)
        #expect(layout.showsProjects(of: Self.home))
    }

    @Test("Any number of workspaces shows per server; sub-projects follow their top project")
    func workspaceFilters() {
        var layout = LabSidebarLayout()
        layout.setPinned(Self.ref("desk", Self.home), true)
        layout.setIncluded("team", on: Self.home, false)
        #expect(names(layout, Self.home) == ["House", "Kitchen", "Sink", "Attic", "Street"])
        #expect(names(layout, Self.work) == Self.everything, "Team of the other server is another workspace")
        #expect(layout.content(for: Self.sources).pinned.map(\.name) == ["Desk"], "A favorite stays reachable")

        layout.setIncluded("default", on: Self.home, false)
        #expect(names(layout, Self.home).isEmpty)
        layout.setIncluded("team", on: Self.home, true)
        #expect(names(layout, Self.home) == ["Office", "Desk"], "A workspace the account is not in reads as the default")
        layout.setIncluded("default", on: Self.home, true)
        #expect(names(layout, Self.home) == Self.everything)
        layout.setPinned(Self.ref("desk", Self.home), false)
        #expect(layout == LabSidebarLayout(), "Nothing is left behind")
    }

    @Test("An account left with one workspace shows everything, whatever was excluded")
    func singleWorkspace() {
        var layout = LabSidebarLayout()
        layout.setIncluded("default", on: Self.home, false)
        var source = Self.sources[0]
        source.workspaces = [Self.workspaces[0]]
        #expect(names(layout, Self.home, sources: [source]) == Self.everything)
        source.workspaces = []
        #expect(names(layout, Self.home, sources: [source]) == Self.everything)
    }

    @Test("Move Up and Move Down go past a sibling with all of its sub-projects")
    func movingAmongSiblings() throws {
        var layout = LabSidebarLayout()
        func move(_ name: String, up: Bool) throws {
            let shown = rows(layout, Self.home)
            let index = try #require(shown.firstIndex { $0.name == name })
            let offset = try #require(LabSidebarContent.offset(movingRowAt: index, up: up, in: shown))
            layout.moveProjects(of: Self.sources[0], shown: shown.map(\.ref), fromOffsets: [index], toOffset: offset)
        }
        try move("Office", up: true)
        #expect(names(layout, Self.home) == ["Office", "Desk", "House", "Kitchen", "Sink", "Attic", "Street"])
        try move("Kitchen", up: false)
        #expect(names(layout, Self.home) == ["Office", "Desk", "House", "Attic", "Kitchen", "Sink", "Street"])
        try move("Office", up: false)
        #expect(names(layout, Self.home) == ["House", "Attic", "Kitchen", "Sink", "Office", "Desk", "Street"])
        #expect(names(layout, Self.work) == Self.everything)

        let shown = rows(layout, Self.home)
        func offset(_ name: String, up: Bool) throws -> Int? {
            LabSidebarContent.offset(
                movingRowAt: try #require(shown.firstIndex { $0.name == name }), up: up, in: shown)
        }
        #expect(try offset("House", up: true) == nil)
        #expect(try offset("Street", up: false) == nil)
        #expect(try offset("Attic", up: true) == nil, "The first sub-project does not leave its parent")
        #expect(try offset("Kitchen", up: false) == nil, "The last one does not either")
        #expect(LabSidebarContent.offset(movingRowAt: 99, up: true, in: shown) == nil)
    }

    @Test("Reordering around a folded project keeps the order inside it")
    func movingAroundFolded() {
        var layout = LabSidebarLayout()
        layout.toggleProject(Self.ref("house", Self.home))
        let shown = rows(layout, Self.home).map(\.ref)
        layout.moveProjects(of: Self.sources[0], shown: shown, fromOffsets: [0], toOffset: shown.count)
        #expect(names(layout, Self.home) == ["Office", "Desk", "Street", "House"])
        layout.toggleProject(Self.ref("house", Self.home))
        #expect(names(layout, Self.home) == ["Office", "Desk", "Street", "House", "Kitchen", "Sink", "Attic"])
    }

    @Test("Folding, workspaces and favorites survive a relaunch, per owner")
    func relaunch() throws {
        let suite = "LabSidebarTreeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LabSidebarStore(defaults: defaults, key: "labs")
        LabSidebarModel(store: store).update {
            $0.setPinned(Self.ref("sink", Self.work), true)
            $0.toggleServer(Self.work)
            $0.toggleProject(Self.ref("house", Self.home))
            $0.setIncluded("team", on: Self.home, false)
        }

        let layout = LabSidebarModel(store: store).layout
        #expect(layout.pinned == [Self.ref("sink", Self.work)])
        #expect(!layout.isExpanded(Self.work))
        #expect(layout.isExpanded(Self.home))
        #expect(names(layout, Self.home) == ["House", "Street"])
        #expect(names(layout, Self.work) == Self.everything)
    }

    @Test("Forgetting an owner drops its folding and workspaces only")
    func forgetting() {
        var kept = LabSidebarLayout()
        kept.toggleServer(Self.home)
        kept.toggleProject(Self.ref("house", Self.home))
        kept.setIncluded("team", on: Self.home, false)
        var layout = kept
        layout.toggleServer(Self.work)
        layout.toggleProject(Self.ref("house", Self.work))
        layout.setIncluded("team", on: Self.work, false)
        layout.forget(Self.work)
        #expect(layout == kept)
        layout.forget(Self.home)
        #expect(layout == LabSidebarLayout())
    }
}

/// The Labs String Catalog (App/Shared/Labs/Labs.xcstrings), read from the repository:
/// every string has English and German text with the same placeholders.
@Suite("Lab sidebar strings")
struct LabSidebarStringsTests {
    private static let catalog: [String: [String: String]]? = {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        guard let data = try? Data(contentsOf: url.appendingPathComponent("App/Shared/Labs/Labs.xcstrings")),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
        }
    }()

    @Test("Every string has English and German text with the same placeholders")
    func translated() throws {
        let catalog = try #require(Self.catalog, "App/Shared/Labs/Labs.xcstrings is readable")
        #expect(!catalog.isEmpty)
        for (key, values) in catalog {
            #expect(values["en"]?.isEmpty == false, "\(key) has English text")
            #expect(values["de"]?.isEmpty == false, "\(key) has German text")
            for language in ["en", "de"] {
                #expect((values[language] ?? "").contains("%@") == key.contains("%@"), "\(key) in \(language)")
            }
        }
    }

    @Test("Every key the view uses is in the catalog")
    func keysUsed() throws {
        let catalog = try #require(Self.catalog)
        var url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        let source = try String(contentsOf: url.appendingPathComponent("App/Shared/Labs/LabSidebarText.swift"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #"Text\("((?:[^"\\]|\\.)*)", tableName: "Labs"\)"#)
        let matches = pattern.matches(in: source, range: NSRange(source.startIndex..., in: source))
        #expect(!matches.isEmpty)
        for match in matches {
            let literal = String(source[try #require(Range(match.range(at: 1), in: source))])
            let key = literal.replacingOccurrences(of: #"\\\([^)]*\)"#, with: "%@", options: .regularExpression)
            #expect(catalog[key] != nil, "\(key) is in Labs.xcstrings")
        }
        #expect(catalog.count == matches.count, "The catalog has no unused strings")
    }
}

extension LabSidebarModelTests {
    @Test("Local groups keep matching IDs distinct across reordering, folding, removal and relaunch")
    func favoriteGroups() throws {
        let suite = "LabGroups-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LabSidebarStore(defaults: defaults)
        let home = Self.ref("p1", Self.home)
        let work = Self.ref("p1", Self.work)
        var layout = LabSidebarLayout()
        #expect(layout.addGroup(name: " ") == nil)
        let firstID = layout.addGroup(name: "First")
        let secondID = layout.addGroup(name: "Second")
        let first = try #require(firstID)
        let second = try #require(secondID)
        layout.setPinned(home, true)
        layout.setPinned(work, true)
        layout.movePin(home, to: first)
        layout.movePin(work, to: second)
        layout.moveGroup(second, up: true)
        layout.moveGroup(second, up: true)
        layout.renameGroup(second, to: " Work ")
        layout.toggleGroup(second)
        layout.renameServer(Self.work, to: " Office ")
        layout.renameServer(Self.home, to: "Personal")
        store.save(layout)
        layout = store.load()
        #expect(layout.groups.map(\.name) == ["Work", "First"])
        #expect(layout.groups.first?.collapsed == true)
        #expect(layout.alias(for: Self.work) == "Office")
        #expect(layout.groupID(for: home) == first)
        #expect(layout.groupID(for: work) == second)
        layout.forget(Self.work)
        #expect(layout.alias(for: Self.work) == nil)
        #expect(layout.groupID(for: work) == nil)
        #expect(layout.groupID(for: home) == first)
        layout.removeGroup(first)
        #expect(layout.groupID(for: home) == nil)
        #expect(layout.pinned == [home])
        layout.movePin(home, to: second)
        layout.setPinned(home, false)
        #expect(layout.groupID(for: home) == nil)
        layout.resetSidebar()
        #expect(layout.alias(for: Self.home) == "Personal")
        layout.renameServer(Self.home, to: " ")
        #expect(layout == LabSidebarLayout())
    }

    @Test("Flat projects keep visible origins, offline pins and a way back from hidden sections")
    func flatAndHiddenSections() throws {
        var sources = Self.sources
        sources[0].projects[1].name = "Launch"
        sources[0].isOffline = true
        sources[0].projects[0].parentID = "p1"
        var layout = LabSidebarLayout()
        let home = Self.ref("p1", Self.home)
        let work = Self.ref("p1", Self.work)
        layout.setPinned(home, true)
        layout.setPinned(work, true)
        layout.toggleProject(home)
        layout.isFlat = true
        layout.showList(.inbox, false)
        layout.showList(.today, false)
        layout = try JSONDecoder().decode(LabSidebarLayout.self, from: JSONEncoder().encode(layout))
        #expect(!layout.showsList(.today))
        #expect(!layout.showsList(.inbox))
        let flat = layout.content(for: sources)
        #expect(flat.sources.first?.rows.map(\.depth) == [0, 0])
        #expect(flat.pinned.map(\.name) == ["Launch", "Launch"])
        #expect(flat.pinned.map(\.ownerName) == ["Home", "Work"])
        #expect(flat.pinned.map(\.isOffline) == [true, false])
        layout.showServer(Self.home, false)
        layout.showServer(Self.work, false)
        layout.setHidden(Self.ref("p2", Self.home), true)
        let hidden = layout.content(for: sources)
        #expect(hidden.sources.isEmpty)
        #expect(hidden.pinned.map(\.ref) == [home, work])
        #expect(hidden.hidden.map(\.name) == ["Garden"])
        #expect(layout.content(for: [sources[1]]).pinned.map(\.ref) == [work])
        layout.resetSidebar()
        #expect(layout == LabSidebarLayout())
    }
}
