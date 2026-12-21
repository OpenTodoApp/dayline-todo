import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The Labs sidebar across several servers: `Section`s to place inside a `List` (it has
/// none of its own). The favorites of all servers, one collapsible project tree per server
/// with its own choice of workspaces, a Views section (filter field, saved views), and the
/// hidden projects on request. A favorite also stays in its server's tree.
///
/// Favorites, order, folding, hidden projects and views are kept on this device (``LabSidebarStore``)
/// as references; only projects of `sources` are shown (``LabSidebarLayout/content(for:filter:)``).
struct LabSidebar: View {
    private let sources: [LabProjectSource]
    private let onOpen: (ProjectRef) -> Void
    private let model: LabSidebarModel

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var filter = ""
    @State private var showsHidden = false
    @State private var naming: Naming?
    @State private var name = ""

    #if os(iOS)
    /// The smallest side of a control in a row.
    private static let controlSize: CGFloat = 44
    #else
    private static let controlSize: CGFloat = 24
    #endif
    private static let rowInset: CGFloat = 2

    #if os(macOS)
    private struct FavoriteID: Hashable { let ref: ProjectRef }
    #endif

    private enum Naming: Equatable {
        case new
        case rename(String)
    }

    init(sources: [LabProjectSource], model: LabSidebarModel, onOpen: @escaping (ProjectRef) -> Void) {
        self.sources = sources
        self.model = model
        self.onOpen = onOpen
    }

    var body: some View {
        let content = model.layout.content(for: sources, filter: filter)

        let favorites = content.pinned.filter { model.layout.groupID(for: $0.ref) == nil }
        if !favorites.isEmpty {
            Section {
                favoriteRows(favorites)
            } header: {
                LabSidebarText.pinned
            }
        }
        ForEach(model.layout.groups) { group in
            let rows = content.pinned.filter { model.layout.groupID(for: $0.ref) == group.id }
            let searching = !filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Section {
                Button {
                    model.update { $0.toggleGroup(group.id) }
                } label: {
                    HStack {
                        chevron(expanded: !group.collapsed || searching)
                        Text(verbatim: group.name).font(.headline)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Self.controlSize)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(searching)
                .accessibilityValue(foldingValue(!group.collapsed || searching))
                .accessibilityIdentifier("lab-group-\(group.id)")
                if !group.collapsed || searching {
                    favoriteRows(rows)
                }
            }
        }

        if model.layout.isFlat {
            Section {
                ForEach(content.sources.flatMap(\.rows)) { row in
                    projectRow(row, in: .tree)
                }
            } header: {
                LabSidebarText.allProjects
            }
        } else {
            ForEach(sources.filter { model.layout.showsServer($0.owner) }, id: \.owner) { source in
                let rows = content.sources.first { $0.owner == source.owner }?.rows ?? []
                serverSection(source, rows: rows)
            }
        }

        Section {
            NavigationLink {
                LabSidebarEditor(model: model, sources: sources)
            } label: {
                LabSidebarText.edit
            }
            .accessibilityIdentifier("lab-edit-sidebar")
        }

        Section {
            TextField(text: $filter, prompt: LabSidebarText.filterPrompt) { LabSidebarText.filterPrompt }
                .autocorrectionDisabled()
                .accessibilityIdentifier("lab-filter")
            viewRow(nil, isActive: content.activeView == nil)
            ForEach(content.views) { view in
                viewRow(view, isActive: content.activeView?.id == view.id)
            }
            Button {
                name = ""
                naming = .new
            } label: {
                Label {
                    LabSidebarText.newView
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("lab-new-view")
            .alert(
                naming == .new ? LabSidebarText.newViewTitle : LabSidebarText.renameViewTitle,
                isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })
            ) {
                TextField(text: $name) { LabSidebarText.viewName }
                Button(role: .cancel) {
                } label: {
                    LabSidebarText.cancel
                }
                Button {
                    saveName()
                } label: {
                    LabSidebarText.save
                }
            } message: {
                if naming == .new { LabSidebarText.newViewMessage }
            }
            if showsHidden || !content.hidden.isEmpty {
                Toggle(isOn: $showsHidden) { LabSidebarText.showHidden }
                    .accessibilityIdentifier("lab-show-hidden")
            }
        } header: {
            LabSidebarText.views
        }

        if sources.isEmpty {
            Section {
                LabSidebarText.noProjects
                    .foregroundStyle(.secondary)
            }
        }

        if showsHidden, !content.hidden.isEmpty {
            Section {
                ForEach(content.hidden) { row in
                    projectRow(row, in: .hidden)
                }
            } header: {
                LabSidebarText.hidden
            }
        }
    }

    private func favoriteRows(_ rows: [LabSidebarContent.Row]) -> some View {
        let shown = rows.map(\.ref)
        let move: (IndexSet, Int) -> Void = { from, to in
            model.update { $0.movePinned(shown: shown, fromOffsets: from, toOffset: to) }
        }
        return ForEach(rows) { row in
            projectRow(row, in: .favorites, rows: rows, move: move)
                #if os(macOS)
            // Mac lists flatten sections. A pinned row also occurs in the tree.
            .id(FavoriteID(ref: row.ref))
                #endif
        }
        .onMove(perform: move)
    }

    // MARK: Servers

    private func serverSection(_ source: LabProjectSource, rows: [LabSidebarContent.Row]) -> some View {
        let expanded = model.layout.showsProjects(of: source.owner, filter: filter)
        let shown = rows.map(\.ref)
        let move: (IndexSet, Int) -> Void = { from, to in
            model.update { $0.moveProjects(of: source, shown: shown, fromOffsets: from, toOffset: to) }
        }
        return Section {
            HStack(spacing: 8) {
                Button {
                    model.update { $0.toggleServer(source.owner) }
                } label: {
                    HStack(spacing: 8) {
                        chevron(expanded: expanded)
                        Text(verbatim: source.name).font(.headline)
                        if source.isOffline { Text("Offline", tableName: "MultiServer").font(.caption) }
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: Self.controlSize)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                // A search shows what is folded, so folding would change nothing.
                .disabled(expanded && !model.layout.isExpanded(source.owner))
                .accessibilityValue(foldingValue(expanded))
                .accessibilityIdentifier("lab-server-\(source.owner.storageValue)")
                if source.workspaces.count > 1 { workspaceMenu(source) }
            }
            .listRowInsets(.vertical, Self.rowInset)
            if expanded {
                ForEach(rows) { row in
                    projectRow(row, in: .tree, rows: rows, move: move)
                }
                .onMove(perform: move)
                if rows.isEmpty { LabSidebarText.noProjects.foregroundStyle(.secondary) }
            }
        }
    }

    /// The workspaces the server's tree shows, any number of them. The workspace of Today
    /// and the Inbox is chosen elsewhere and stays as it is.
    private func workspaceMenu(_ source: LabProjectSource) -> some View {
        let showsAll = source.workspaces.allSatisfy { model.layout.includes($0.id, on: source.owner) }
        return Menu {
            ForEach(source.workspaces) { space in
                Toggle(
                    isOn: Binding(
                        get: { model.layout.includes(space.id, on: source.owner) },
                        set: { value in model.update { $0.setIncluded(space.id, on: source.owner, value) } }
                    )
                ) {
                    WorkspaceText.name(of: space)
                }
            }
        } label: {
            Label {
                LabSidebarText.treeWorkspaces
            } icon: {
                Image(
                    systemName: showsAll
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .frame(minWidth: Self.controlSize, minHeight: Self.controlSize)
            .contentShape(.rect)
        }
        #if os(iOS)
        // Several workspaces can be switched in one go. The Mac has no such menu.
        .menuActionDismissBehavior(.disabled)
        #endif
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityValue(Text(verbatim: source.name))
        .accessibilityIdentifier("lab-workspaces-\(source.owner.storageValue)")
    }

    private func chevron(expanded: Bool) -> some View {
        Image(systemName: "chevron.forward")
            .font(.caption.bold())
            .foregroundStyle(.secondary)
            .rotationEffect(.degrees(expanded ? (layoutDirection == .rightToLeft ? -90 : 90) : 0))
            .frame(minWidth: 14)
    }

    private func foldingValue(_ expanded: Bool) -> Text {
        expanded ? Text("Expanded", tableName: "QuickAdd") : Text("Collapsed", tableName: "QuickAdd")
    }

    // MARK: Saved views

    /// A saved view's row, or "All Projects" for `nil`.
    @ViewBuilder
    private func viewRow(_ view: LabSavedView?, isActive: Bool) -> some View {
        let row = Button {
            model.update { $0.activateView(view?.id) }
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    if let view {
                        Text(verbatim: view.name).lineLimit(1)
                        if !view.filter.isEmpty {
                            LabSidebarText.viewFilter(view.filter)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        LabSidebarText.allProjects
                    }
                }
                Spacer(minLength: 0)
                if isActive {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("lab-view-\(view?.id ?? "all")")

        if let view {
            row
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        model.update { $0.removeView(view.id) }
                    } label: {
                        LabSidebarText.deleteView
                    }
                }
                .contextMenu {
                    Button {
                        name = view.name
                        naming = .rename(view.id)
                    } label: {
                        LabSidebarText.rename
                    }
                    Button(role: .destructive) {
                        model.update { $0.removeView(view.id) }
                    } label: {
                        LabSidebarText.deleteView
                    }
                }
        } else {
            row
        }
    }

    private func saveName() {
        switch naming {
        case .new:
            model.update { $0.addView(name: name, filter: filter) }
        case let .rename(id):
            model.update { $0.renameView(id, to: name) }
        case nil:
            break
        }
        naming = nil
    }

    // MARK: Project rows

    /// The sections a project can be in at the same time.
    private enum Place: String {
        case favorites = "favorite"
        case tree = "project"
        case hidden
    }

    /// A project's row. `rows` and `move` are its section's rows and reordering; `nil`
    /// for a section without an order (the hidden projects).
    private func projectRow(
        _ row: LabSidebarContent.Row, in place: Place, rows: [LabSidebarContent.Row] = [],
        move: ((IndexSet, Int) -> Void)? = nil
    ) -> some View {
        let key = "\(row.ref.owner.storageValue)-\(row.ref.value.rawValue)"
        return HStack(spacing: 8) {
            if place == .tree && !model.layout.isFlat { disclosure(row, key: key) }
            Button {
                onOpen(row.ref)
            } label: {
                HStack(spacing: 8) {
                    ProjectColorDot(row.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(projectName: row.name)
                        if place != .tree || model.layout.isFlat {
                            Text(verbatim: row.ownerName).font(.caption).foregroundStyle(.secondary)
                            if row.isOffline { Text("Offline", tableName: "MultiServer").font(.caption) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: Self.controlSize)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(projectName: row.name))
            .accessibilityValue(origin(row))
            .accessibilityIdentifier("lab-\(place.rawValue)-\(key)")
            if !row.isHidden {
                Button {
                    togglePin(row)
                } label: {
                    Image(systemName: row.isPinned ? "star.fill" : "star")
                        .contentTransition(reduced ? .opacity : .symbolEffect(.replace))
                        .symbolEffect(.bounce, value: !reduced && row.isPinned)
                        .foregroundStyle(row.isPinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(minWidth: Self.controlSize, minHeight: Self.controlSize)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isPinned ? LabSidebarText.unpin : LabSidebarText.pin)
                .accessibilityValue(Text("\(Text(projectName: row.name)) · \(origin(row))"))
                .accessibilityIdentifier("lab-\(place.rawValue)-star-\(key)")
            }
        }
        .padding(.leading, CGFloat(min(row.depth, 6)) * 16)
        .listRowInsets(.vertical, Self.rowInset)
        .swipeActions(edge: .leading) {
            if !row.isHidden { pinButton(row) }
        }
        .swipeActions(edge: .trailing) {
            hideButton(row)
        }
        .contextMenu {
            if !row.isHidden { pinButton(row) }
            hideButton(row)
            if row.isPinned && !model.layout.groups.isEmpty {
                Menu {
                    Button {
                        model.update { $0.movePin(row.ref, to: nil) }
                    } label: {
                        LabSidebarText.pinned
                    }
                    ForEach(model.layout.groups) { group in
                        Button {
                            model.update { $0.movePin(row.ref, to: group.id) }
                        } label: {
                            Text(verbatim: group.name)
                        }
                        .disabled(model.layout.groupID(for: row.ref) == group.id)
                    }
                } label: {
                    LabSidebarText.moveToGroup
                }
            }
            if let move, let index = rows.firstIndex(where: { $0.ref == row.ref }) {
                let up = LabSidebarContent.offset(movingRowAt: index, up: true, in: rows)
                let down = LabSidebarContent.offset(movingRowAt: index, up: false, in: rows)
                Divider()
                Button {
                    if let up { move([index], up) }
                } label: {
                    Label {
                        LabSidebarText.moveUp
                    } icon: {
                        Image(systemName: "arrow.up")
                    }
                }
                .disabled(up == nil)
                Button {
                    if let down { move([index], down) }
                } label: {
                    Label {
                        LabSidebarText.moveDown
                    } icon: {
                        Image(systemName: "arrow.down")
                    }
                }
                .disabled(down == nil)
            }
            if !model.layout.views.isEmpty {
                Divider()
                Menu {
                    ForEach(model.layout.views) { view in
                        let isMember = view.projects.contains(row.ref)
                        Button {
                            model.update { $0.setProject(row.ref, inView: view.id, !isMember) }
                        } label: {
                            if isMember {
                                Label {
                                    Text(verbatim: view.name)
                                } icon: {
                                    Image(systemName: "checkmark")
                                }
                            } else {
                                Text(verbatim: view.name)
                            }
                        }
                    }
                } label: {
                    LabSidebarText.addToView
                }
            }
        }
    }

    /// Shows or hides a project's sub-projects. A project without any keeps the space, so
    /// the names of siblings line up.
    @ViewBuilder
    private func disclosure(_ row: LabSidebarContent.Row, key: String) -> some View {
        if let expanded = row.isExpanded {
            // The hit area reaches into the leading margin, as in the Projects list.
            let reach = max(0, Self.controlSize - 14)
            Button {
                model.update { $0.toggleProject(row.ref) }
            } label: {
                chevron(expanded: expanded)
                    .frame(minHeight: Self.controlSize)
                    .padding(.leading, reach)
                    .contentShape(.rect)
                    .padding(.leading, -reach)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LabSidebarText.subprojects(of: StructureNamePresentation.text(.project, row.name)))
            .accessibilityValue(foldingValue(expanded))
            .accessibilityIdentifier("lab-disclosure-\(key)")
        } else {
            chevron(expanded: false)
                .hidden()
        }
    }

    private func origin(_ row: LabSidebarContent.Row) -> Text {
        let name = Text(verbatim: row.ownerName)
        let offline = Text("Offline", tableName: "MultiServer")
        return row.isOffline ? Text("\(name) · \(offline)") : name
    }

    private func togglePin(_ row: LabSidebarContent.Row) {
        model.update { $0.setPinned(row.ref, !row.isPinned) }
    }

    private func pinButton(_ row: LabSidebarContent.Row) -> some View {
        Button {
            togglePin(row)
        } label: {
            Label {
                row.isPinned ? LabSidebarText.unpin : LabSidebarText.pin
            } icon: {
                Image(systemName: row.isPinned ? "star.slash" : "star")
            }
        }
        .tint(.orange)
    }

    private func hideButton(_ row: LabSidebarContent.Row) -> some View {
        Button {
            model.update { $0.setHidden(row.ref, !row.isHidden) }
        } label: {
            Label {
                row.isHidden ? LabSidebarText.show : LabSidebarText.hide
            } icon: {
                Image(systemName: row.isHidden ? "eye" : "eye.slash")
            }
        }
    }
}

/// Always reachable, even when every standard list and server tree is hidden.
private struct LabSidebarEditor: View {
    let model: LabSidebarModel
    let sources: [LabProjectSource]
    @State private var naming = false
    @State private var editing: UUID?
    @State private var name = ""
    @State private var resetting = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: listBinding(.today)) { Text("Today", tableName: "MultiServer") }
                Toggle(isOn: listBinding(.inbox)) { Text("Inbox", tableName: "MultiServer") }
                Toggle(
                    isOn: Binding(
                        get: { model.layout.isFlat },
                        set: { value in model.update { $0.isFlat = value } }
                    )
                ) { LabSidebarText.flat }
                .accessibilityIdentifier("lab-flat-projects")
            }
            ForEach(sources, id: \.owner) { source in
                Section {
                    Toggle(
                        isOn: Binding(
                            get: { model.layout.showsServer(source.owner) },
                            set: { value in model.update { $0.showServer(source.owner, value) } }
                        )
                    ) { Text(verbatim: source.name) }
                    if source.workspaces.count > 1 {
                        ForEach(source.workspaces) { workspace in
                            Toggle(
                                isOn: Binding(
                                    get: { model.layout.includes(workspace.id, on: source.owner) },
                                    set: { value in
                                        model.update { $0.setIncluded(workspace.id, on: source.owner, value) }
                                    }
                                )
                            ) { WorkspaceText.name(of: workspace) }
                            .padding(.leading)
                        }
                    }
                }
            }
            Section {
                ForEach(model.layout.groups) { group in
                    HStack {
                        Text(verbatim: group.name)
                        Spacer()
                        Menu {
                            Button {
                                name = group.name
                                editing = group.id
                                naming = true
                            } label: {
                                LabSidebarText.rename
                            }
                            Button {
                                model.update { $0.moveGroup(group.id, up: true) }
                            } label: {
                                LabSidebarText.moveUp
                            }
                            .disabled(group.id == model.layout.groups.first?.id)
                            Button {
                                model.update { $0.moveGroup(group.id, up: false) }
                            } label: {
                                LabSidebarText.moveDown
                            }
                            .disabled(group.id == model.layout.groups.last?.id)
                            Button(role: .destructive) {
                                model.update { $0.removeGroup(group.id) }
                            } label: {
                                LabSidebarText.deleteGroup
                            }
                        } label: {
                            Label(group.name, systemImage: "ellipsis.circle")
                        }
                        .labelStyle(.iconOnly)
                    }
                }
                Button {
                    name = ""
                    editing = nil
                    naming = true
                } label: {
                    LabSidebarText.newGroup
                }
                .accessibilityIdentifier("lab-new-group")
            } header: {
                LabSidebarText.pinned
            }
            Section {
                Button(role: .destructive) {
                    resetting = true
                } label: {
                    LabSidebarText.reset
                }
                .confirmationDialog(LabSidebarText.reset, isPresented: $resetting) {
                    Button(role: .destructive) {
                        model.update { $0.resetSidebar() }
                    } label: {
                        LabSidebarText.reset
                    }
                } message: {
                    LabSidebarText.resetMessage
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(LabSidebarText.edit)
        .alert(editing == nil ? LabSidebarText.newGroup : LabSidebarText.renameGroup, isPresented: $naming) {
            TextField(text: $name) { LabSidebarText.groupName }
            Button(role: .cancel) {
            } label: {
                LabSidebarText.cancel
            }
            Button {
                model.update { layout in
                    if let editing {
                        layout.renameGroup(editing, to: name)
                    } else {
                        layout.addGroup(name: name)
                    }
                }
            } label: {
                LabSidebarText.save
            }
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func listBinding(_ list: LabSidebarLayout.StandardList) -> Binding<Bool> {
        Binding(
            get: { model.layout.showsList(list) },
            set: { value in model.update { $0.showList(list, value) } }
        )
    }
}
