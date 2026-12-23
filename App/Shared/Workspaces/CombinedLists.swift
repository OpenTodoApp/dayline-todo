import OpenTodoCredentials
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

struct CombinedListsButton: View {
    @Environment(\.serverAccounts) private var accounts
    // The surrounding screen owns the sheet. Rebuilding a lazy sidebar row must
    // not recreate the sheet's query, saved view editor or scroll position.
    @Binding var presentation: Bool

    var body: some View {
        if accounts?.session?.canShowCombinedLists == true {
            Button {
                presentation = true
            } label: {
                Label {
                    Text("Combined Lists", tableName: "Servers")
                } icon: {
                    Image(systemName: "square.stack.3d.up")
                }
            }
            .accessibilityIdentifier("combined-lists")
        }
    }
}

extension View {
    /// The Combined Lists sheet. It closes when the session can't show them any more.
    func combinedListsSheet(isPresented: Binding<Bool>) -> some View {
        modifier(CombinedListsSheet(isPresented: isPresented))
    }
}

/// Implements `View.combinedListsSheet(isPresented:)`.
private struct CombinedListsSheet: ViewModifier {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                if let accounts, let session = accounts.session {
                    CombinedLists(session: session, store: accounts.serverViews) { request in
                        isPresented = false
                        navigation?.open(request, accounts: accounts)
                    }
                    #if os(macOS)
                    .frame(minWidth: 480, idealWidth: 560, minHeight: 450, idealHeight: 600)
                    #endif
                }
            }
            .onChange(of: accounts?.session?.canShowCombinedLists) { _, canShow in
                if canShow != true { isPresented = false }
            }
    }
}

private struct CombinedLists: View {
    let session: AccountSession
    let store: ServerViewStore
    let open: (ServerNavigation.Request) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var list = CombinedTaskList.inbox
    @State private var search = ""
    @State private var refresh = UUID()
    @State private var editor: CombinedViewDraft?
    @State private var deleting: WorkspaceViews.Saved?

    private var query: CombinedListResults.Request {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return CombinedListResults.Request(
            list: term.isEmpty ? list : .search(term),
            servers: session.enrolledAccounts.filter { $0.account.encryptionEnabled == false },
            active: session.account.map { .account($0.id) }, refresh: refresh)
    }

    /// Every server is checked against ``query`` when it is shown: ``follow(_:)`` drops what
    /// is no longer allowed only after the view has updated.
    @State private var results = CombinedListResults()

    /// Nothing read earlier stays on screen while the sheet closes.
    private var readable: CombinedListResults {
        session.canShowCombinedLists ? results : CombinedListResults()
    }

    /// `nil` while the saved views can't be read. The lists are read as soon as they can.
    private var reading: CombinedListResults.Request? {
        store.isAvailable ? query : nil
    }

    /// Holds through a refresh. Calendar rows that come and go above the tasks would move
    /// the list under the reader.
    private var hasSelection: Bool {
        let (results, request) = (readable, query)
        return visible.contains { server in
            results.shown(for: server, in: request)?.selected(in: store.views).isEmpty == false
        }
    }

    private var visible: [StoredAccount] {
        let views = store.views
        if views.selection == .all { return query.servers }
        let owners = Set(views.selectedView?.sources.map(\.owner) ?? [])
        return query.servers.filter { owners.contains(.account($0.id)) }
    }

    var body: some View {
        NavigationStack {
            List {
                if store.isAvailable { controls }
                if !store.isAvailable {
                    Text("Saved views are unavailable.", tableName: "Servers")
                } else if visible.isEmpty {
                    Text("No workspaces selected", tableName: "Servers")
                } else if session.canShowCombinedLists {
                    if hasSelection {
                        CombinedCalendar(list: query.list)
                    }
                    ForEach(visible) { server in
                        serverSection(server, result: readable.shown(for: server, in: query))
                    }
                }
                if session.canShowCombinedLists && visible.contains(where: { $0.id != session.account?.id }) {
                    Text("Only the selected server syncs. Refresh reads the local copies.", tableName: "Servers")
                        .font(.footnote)
                        .foregroundStyle(.secondaryText)
                }
                if session.enrolledAccounts.count > query.servers.count {
                    Text("Only accounts without encryption are shown.", tableName: "Servers")
                        .foregroundStyle(.secondaryText)
                }
            }
            .navigationTitle(
                typeSize.isAccessibilitySize
                    ? Text("Lists", tableName: "Servers") : Text("Combined Lists", tableName: "Servers")
            )
            .searchable(text: $search, prompt: Text("Search", tableName: "Servers"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        #if os(iOS)
                        Label {
                            Text("Close", tableName: "Servers")
                        } icon: {
                            Image(systemName: "xmark")
                        }
                        .labelStyle(.iconOnly)
                        #else
                        Text("Close", tableName: "Servers")
                        #endif
                    }
                }
                ToolbarItem {
                    captureMenu
                }
                ToolbarItem {
                    Button {
                        refresh = UUID()
                    } label: {
                        Label {
                            Text("Refresh", tableName: "Servers")
                        } icon: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .task(id: reading) {
            if let reading { await follow(reading) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            refresh = UUID()
        }
        .onChange(of: phase) { _, value in
            if value == .active { refresh = UUID() }
        }
        .sheet(item: $editor) { draft in
            ViewEditor(draft: draft, store: store, request: query, results: readable)
        }
        .alert(
            Text("Delete View", tableName: "Servers"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { view in
            Button(role: .destructive) {
                store.remove(view.id)
            } label: {
                Text("Delete View", tableName: "Servers")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", tableName: "Servers")
            }
        } message: { view in
            Text(verbatim: view.name)
        }
    }

    private struct Destination: Identifiable {
        let id: WorkspaceRef
        let label: Text
    }

    /// Only answered servers supply destinations. A pending server or missing
    /// member of a saved view makes the selection partial. In All Workspaces
    /// the sole remaining Inbox can seed a new draft once every server answers.
    /// A draft already in progress keeps its own workspace.
    private var destinations: [Destination] {
        guard store.isAvailable else { return [] }
        let (results, request) = (readable, query)
        return visible.flatMap { server -> [Destination] in
            guard server.status == .active, let result = results.answer(of: server, to: request) else { return [] }
            let name = ServerFavorites.shared.displayName(for: server)
            return result.selected(in: store.views).map { source in
                let label = source.workspace.map { Text("\(name) · \(WorkspaceText.name(of: $0))") }
                return Destination(id: source.id, label: label ?? Text(verbatim: name))
            }
        }
    }

    /// What Default for New Tasks shows as chosen.
    private enum DefaultChoice: Hashable {
        case ask
        case inbox(WorkspaceRef)
        /// There is a default that is not offered here, or it was lost. Showing Ask Every Time
        /// as chosen would be wrong, and choosing the row that is already chosen may do nothing.
        case unavailable
    }

    private func defaultChoice(among options: [Destination]) -> DefaultChoice {
        if store.lostCaptureDefault { return .unavailable }
        guard let source = store.views.captureDefault else { return .ask }
        return options.contains { $0.id == source } ? .inbox(source) : .unavailable
    }

    private func setDefault(_ choice: DefaultChoice) {
        switch choice {
        case .ask: store.setCaptureDefault(nil)
        case let .inbox(source): store.setCaptureDefault(source)
        case .unavailable: break
        }
    }

    private var captureMenu: some View {
        let options = destinations
        let ids = options.map(\.id)
        let (results, request) = (readable, query)
        let partial =
            visible.contains { server in
                server.status != .active || results.answer(of: server, to: request)?.isUnavailable != false
            } || !(store.views.selectedView?.sources.isSubset(of: Set(ids)) ?? true)
        // A lost default says that another Inbox was meant, also when only one is left.
        let suggested = store.lostCaptureDefault ? nil : store.views.initialInbox(in: ids, partial: partial)
        let choices = Group {
            Section {
                ForEach(options) { option in
                    Button {
                        capture(option.id)
                    } label: {
                        option.label
                    }
                }
            } header: {
                Text("Choose Destination", tableName: "Servers")
            }
            Menu {
                Picker(
                    selection: Binding(get: { defaultChoice(among: options) }, set: { setDefault($0) })
                ) {
                    Text("Ask Every Time", tableName: "Servers").tag(DefaultChoice.ask)
                    ForEach(options) { option in
                        option.label.tag(DefaultChoice.inbox(option.id))
                    }
                    if defaultChoice(among: options) == .unavailable {
                        Text("Unavailable", tableName: "Servers").tag(DefaultChoice.unavailable)
                    }
                } label: {
                    Text("Default for New Tasks", tableName: "Servers")
                }
                .pickerStyle(.inline)
            } label: {
                Text("Default for New Tasks", tableName: "Servers")
            }
        }
        let label = Label {
            Text("New Task", tableName: "QuickAdd")
        } icon: {
            Image(systemName: "plus")
        }
        return Group {
            if let suggested {
                Menu {
                    choices
                } label: {
                    label
                } primaryAction: {
                    capture(suggested)
                }
            } else {
                Menu {
                    choices
                } label: {
                    label
                }
            }
        }
        .accessibilityIdentifier("combined-add")
        .disabled(options.isEmpty)
    }

    private func capture(_ source: WorkspaceRef) {
        guard destinations.contains(where: { $0.id == source }) else { return }
        open(.init(source: source, action: .capture))
    }

    // The standard menu picker truncates the selected value at large text sizes.
    // Keep the native selection and checkmarks, but let the row wrap on iOS.
    @ViewBuilder private func choice<Value: Hashable>(
        _ title: Text, selection: Binding<Value>, options: [(Value, Text)]
    ) -> some View {
        let selected = options.first { $0.0 == selection.wrappedValue }?.1
        let unavailable = Text("Unavailable", tableName: "Servers")
        let picker = Picker(selection: selection) {
            if selected == nil { unavailable.tag(selection.wrappedValue) }
            ForEach(options, id: \.0) { value, label in
                label.tag(value)
            }
        } label: {
            title
        }
        #if os(iOS)
        let current = selected ?? unavailable
        Menu {
            picker.pickerStyle(.inline)
        } label: {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                title.foregroundStyle(.primary)
                if !typeSize.isAccessibilitySize { Spacer() }
                HStack {
                    current
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(title)
        .accessibilityValue(current)
        #else
        picker.pickerStyle(.menu)
        #endif
    }

    private var controls: some View {
        Section {
            choice(
                Text("Select a view", tableName: "Servers"),
                selection: Binding(get: { store.views.selection }, set: { store.select($0) }),
                options: [(.all, Text("All Workspaces", tableName: "Servers"))]
                    + store.views.saved.map { (.saved($0.id), Text(verbatim: $0.name)) }
            )
            .accessibilityIdentifier("combined-select")
            if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                choice(
                    Text("Lists", tableName: "Servers"), selection: $list,
                    options: [
                        (.inbox, Text("Inbox", tableName: "Servers")),
                        (.today, Text("Today", tableName: "Servers")),
                        (.upcoming, Text("Upcoming", tableName: "Servers")),
                        (.assigned, Text("Assigned to Me", tableName: "Servers")),
                    ]
                )
                .accessibilityIdentifier("combined-list")
            }
            let actions =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout())
            actions {
                Button {
                    editor = CombinedViewDraft(nil)
                } label: {
                    Text("New View", tableName: "Servers")
                }
                .accessibilityIdentifier("combined-new")
                if let view = store.views.selectedView {
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button {
                        editor = CombinedViewDraft(view)
                    } label: {
                        Text("Edit View", tableName: "Servers")
                    }
                    if !typeSize.isAccessibilitySize { Spacer() }
                    Button(role: .destructive) {
                        deleting = view
                    } label: {
                        Text("Delete View", tableName: "Servers")
                    }
                }
            }
            .buttonStyle(.borderless)
        }
        .disabled(!store.isAvailable)
    }

    private func serverSection(_ server: StoredAccount, result: CombinedServer?) -> some View {
        let name = ServerFavorites.shared.displayName(for: server)
        let view = store.views.selectedView
        let request = query
        let isSearched =
            if case .search = request.list { readable.hasAnswered(server, listOf: request) } else { false }
        return Section {
            // A system section header caps Dynamic Type on iOS. Keep the name and
            // status together in a regular row so both can reach the largest size.
            VStack(alignment: .leading) {
                Text(verbatim: name)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let result, !result.isUnavailable {
                    let layout =
                        typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    layout {
                        if !result.isLive {
                            Text("Local copy", tableName: "Servers")
                        }
                        if let date = result.lastSyncedAt {
                            Text("Last synced data", tableName: "Servers")
                            Text(date, format: .dateTime.month().day().hour().minute())
                        } else {
                            Text("Not synced yet", tableName: "Structure")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondaryText)
                    .accessibilityElement(children: .combine)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            if let result {
                if result.isUnavailable {
                    if server.status != .active {
                        ServerSwitchProblem.signIn.message
                    } else if server.id != session.account?.id {
                        Text("Open this server to update its local data.", tableName: "Servers")
                    } else {
                        ServerSwitchProblem.unavailable.message
                    }
                } else {
                    ForEach(result.selected(in: store.views)) { source in
                        sourceRows(source, serverName: name, isSearched: isSearched)
                    }
                    ForEach(result.missing(in: view), id: \.self) { _ in
                        Text("Workspace no longer available", tableName: "Servers")
                    }
                }
            } else {
                ProgressView { Text(verbatim: name) }
            }
        }
    }

    @ViewBuilder private func sourceRows(
        _ source: CombinedServer.Source, serverName: String, isSearched: Bool
    ) -> some View {
        let title = source.workspace.map { WorkspaceText.name(of: $0) } ?? Text(verbatim: serverName)
        HStack {
            title.font(.subheadline.bold())
            Spacer()
            Text(source.tasks.count, format: .number).monospacedDigit().foregroundStyle(.secondaryText)
                .font(.subheadline).fixedSize()
            if let workspace = source.workspace {
                Button {
                    open(.init(workspace: workspace.id, owner: source.id.owner))
                } label: {
                    Image(systemName: "arrow.up.forward.square")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                        .accessibilityLabel(Text("Open Workspace", tableName: "Servers"))
                        .accessibilityValue(Text("\(serverName) · \(title)"))
                }
                .buttonStyle(.borderless)
            }
        }
        if source.tasks.isEmpty, isSearched {
            Text("No matching tasks", tableName: "Servers").foregroundStyle(.secondaryText)
        }
        ForEach(source.tasks) { task in
            VStack(alignment: .leading, spacing: 6) {
                if let heading = source.headings[task.id] {
                    CombinedHeading(heading: heading)
                        .accessibilityIdentifier(
                            "combined-heading-\(source.id.owner.storageValue)-\(task.id.rawValue)")
                }
                Button {
                    open(.init(source: source.id, action: .task(task.id)))
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            if task.priority != TaskItem.defaultPriority { PriorityCue(priority: task.priority) }
                            Text(verbatim: task.title)
                        }
                        if let due = task.due { DueLabel(due: due, isCompleted: task.isCompleted) }
                        HStack {
                            Text(verbatim: serverName)
                            if source.workspace != nil { title }
                        }
                        .font(.caption).foregroundStyle(.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("combined-task-\(source.id.owner.storageValue)-\(task.id.rawValue)")
            }
        }
    }

    private func follow(_ request: CombinedListResults.Request) async {
        // Never keep rows across identities. During debounce the previous matches
        // stay, then each server is replaced as its new result arrives.
        results.prepare(for: request)
        if case .search = request.list {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        await session.followCombinedLists(request.list, servers: request.servers) { owner, result in
            guard !Task.isCancelled else { return }
            results.receive(result, from: owner, for: request, current: query)
        }
    }
}

private struct CombinedHeading: View {
    let heading: ServerListHeading
    @Environment(\.calendar) private var calendar

    var body: some View {
        switch heading {
        case .today(.overdue):
            ListHeading(Text("Overdue"))
        case .today(.today):
            ListHeading(Text("Today", tableName: "Servers"))
        case .today(.evening):
            ListHeading(Text("This Evening"), symbol: "moon.stars")
        case .upcoming(let day):
            if let date = DayStart.midnight.start(of: day, in: calendar) {
                ListHeading(
                    Text(date, format: .dateTime.weekday(.wide)),
                    detail: Text(date, format: .dateTime.day().month().year()))
            }
        }
    }
}

private struct ViewEditor: View {
    @State var draft: CombinedViewDraft
    let store: ServerViewStore
    let request: CombinedListResults.Request
    let results: CombinedListResults
    @State private var isRefused = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $draft.name) { Text("View name", tableName: "Servers") }
                        .accessibilityIdentifier("combined-name")
                } footer: {
                    Text("Changes to this view stay on this device.", tableName: "Servers")
                }
                ForEach(request.servers) { server in
                    section(server)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Choose workspaces", tableName: "Servers"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Text("Cancel", tableName: "Servers")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if draft.save(in: store) { dismiss() } else { isRefused = true }
                    } label: {
                        Text("Save", tableName: "Servers")
                    }
                    .disabled(!draft.canSave(on: request.servers))
                    .accessibilityIdentifier("combined-save")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
        .interactiveDismissDisabled(draft.isEdited)
        .alert(Text("Saved views are unavailable.", tableName: "Servers"), isPresented: $isRefused) {
            Button(role: .cancel) {
            } label: {
                Text("Close", tableName: "Servers")
            }
        }
    }

    private func section(_ server: StoredAccount) -> some View {
        let owner = RouteOwner.account(server.id)
        let result = results.shown(for: server, in: request)
        let name = ServerFavorites.shared.displayName(for: server)
        let available = result?.sources ?? []
        // Before the server answers, no workspace is known to be missing.
        let missing = result.map { draft.missing(from: $0, of: owner) } ?? []
        return Section {
            ForEach(available) { source in
                Toggle(isOn: includes(source.id)) {
                    if let space = source.workspace {
                        WorkspaceText.name(of: space)
                    } else {
                        Text(verbatim: name)
                    }
                }
                .accessibilityIdentifier("combined-\(server.id.rawValue)-\(source.id.value?.rawValue ?? "")")
            }
            if result == nil {
                ProgressView { Text(verbatim: name) }
            } else if available.isEmpty && missing.isEmpty {
                if server.status == .active {
                    ServerSwitchProblem.unavailable.message
                } else {
                    ServerSwitchProblem.signIn.message
                }
            }
            ForEach(missing, id: \.self) { ref in
                Toggle(isOn: includes(ref)) {
                    if available.isEmpty {
                        Text("Unavailable", tableName: "Servers")
                    } else {
                        Text("Workspace no longer available", tableName: "Servers")
                    }
                }
            }
        } header: {
            Text(verbatim: name)
        }
    }

    private func includes(_ source: WorkspaceRef) -> Binding<Bool> {
        Binding {
            draft.sources.contains(source)
        } set: { included in
            if included {
                draft.sources.insert(source)
            } else {
                draft.sources.remove(source)
            }
        }
    }
}

/// Device calendars belong to the window. Render them once, outside the server loop.
private struct CombinedCalendar: View {
    let list: CombinedTaskList
    @Environment(\.calendarEvents) private var events
    @Environment(\.accountDayStartMinutes) private var minutes
    @Environment(\.calendar) private var calendar

    var body: some View {
        if let events, list == .today || list == .upcoming {
            let today = DayStart(minutes: minutes).day(of: .now, in: calendar)
            let end = list == .today ? today : today.adding(days: 7)
            let days = list == .today ? [today] : events.eventDays(after: today).filter { $0 <= end }
            Group {
                ForEach(days, id: \.self) { day in
                    let rows = list.calendarRows(events.occurrences(on: day), today: today)
                    if !rows.isEmpty {
                        Section {
                            CalendarEventListRows(occurrences: rows)
                        } header: {
                            HStack {
                                Text("Calendar Events", tableName: "CalendarEvents")
                                if let date = DayStart.midnight.start(of: day, in: calendar) {
                                    Text(date, format: .dateTime.weekday().month().day())
                                }
                            }
                        }
                    }
                }
            }
            .calendarEventDays(events, through: end)
        }
    }
}

/// Default for New Tasks while a single account is signed in (issue #60). Combined Lists, where it
/// is chosen otherwise, is not there then, but Siri, Shortcuts and the share sheet still follow it:
/// it may be another workspace of this account, or was lost with the account that signed out.
/// Shown only then, so nothing changes for anybody who never set one.
struct SingleAccountDefaultSection: View {
    @Environment(\.serverAccounts) private var accounts
    /// The account's Inboxes; `nil` until they were read, and while its data can't be.
    @State private var inboxes: [IntentInbox]?
    /// Keeps the section on screen after Ask Every Time was chosen in it.
    @State private var wasNeeded = false

    var body: some View {
        if let accounts, let session = accounts.session, let account = session.account,
            session.enrolledAccounts.count == 1
        {
            let store = accounts.serverViews
            let isNeeded = store.lostCaptureDefault || store.views.captureDefault != nil
            if isNeeded || wasNeeded {
                Section {
                    picker(of: store)
                        .task(id: session.repository.map { ObjectIdentifier($0 as AnyObject) }) {
                            wasNeeded = true
                            inboxes = nil
                            guard let workspaces = session.repository?.workspaces() else { return }
                            for await _ in workspaces {
                                inboxes = await Self.offered(by: account.id, in: session)
                            }
                        }
                }
            }
        }
    }

    private func picker(of store: ServerViewStore) -> some View {
        let chosen = choice(in: store)
        return Picker(selection: Binding(get: { choice(in: store) }, set: { choose($0, in: store) })) {
            Text("Ask Every Time", tableName: "Servers").tag(IntentCaptureDefault.ask)
            ForEach(inboxes ?? [], id: \.id) { inbox in
                (inbox.workspace.map { WorkspaceText.name(of: $0) } ?? Text("Inbox", tableName: "Servers"))
                    .tag(IntentCaptureDefault.inbox(inbox.id))
            }
            if chosen == .lost {
                Text("Unavailable", tableName: "Servers").tag(IntentCaptureDefault.lost)
            } else if inboxes == nil, chosen != .ask {
                Text(verbatim: "…").tag(chosen)
            }
        } label: {
            Text("Default for New Tasks", tableName: "Servers")
        }
        .accessibilityIdentifier("settings-capture-default")
    }

    /// A default that is not among the Inboxes shows as unavailable, never as Ask Every Time.
    private func choice(in store: ServerViewStore) -> IntentCaptureDefault {
        if store.lostCaptureDefault { return .lost }
        guard let source = store.views.captureDefault else { return .ask }
        return inboxes?.contains { $0.id == source } ?? true ? .inbox(source) : .lost
    }

    private func choose(_ choice: IntentCaptureDefault, in store: ServerViewStore) {
        switch choice {
        case .ask: store.setCaptureDefault(nil)
        case let .inbox(source): store.setCaptureDefault(source)
        case .lost, .unreadable: break
        }
    }

    /// The same Inboxes Add Task offers, `nil` when they can't be read now. An encrypted account
    /// has none to choose.
    private static func offered(by account: AccountID, in session: AccountSession) async -> [IntentInbox]? {
        guard let repository = session.repository else { return nil }
        let target = IntentTarget(repository: repository, owner: .account(account))
        let options = try? await session.intentDestinations(for: target, preference: .lost)
        return options?.destinations.compactMap { destination in
            if case let .inbox(inbox) = destination { inbox } else { nil }
        }
    }
}
