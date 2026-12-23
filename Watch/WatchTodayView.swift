import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// Today on the Watch: one vertical list (Digital Crown scrolls it), Overdue first,
/// then Today, then This Evening, then tasks dictated on this Watch; the freshness
/// footer under the last group. "+" opens capture, and so do the New Task complication
/// (WP-51, `ExtensionLink.quickAdd`) and the New Task control (audit G-20,
/// ``WatchQuickAddRequests``). No project tree, no token entry (docs/design.md).
///
/// Before the first snapshot from the iPhone it says "Waiting for iPhone"; when the two
/// apps speak different message schemas it asks to update the older one, above the
/// last Today it has. While the iPhone app is signed out it says "Signed out on iPhone"
/// and offers no capture; changes dropped at a sign-out or account switch are counted
/// ("2 changes not sent") until dismissed (issue #149). A list of an earlier day says so on
/// top. Lists, at the top left, leads to the Inbox, the next seven days and the favorite
/// projects (issue #97, ``WatchListsView``). Tasks dictated for no account wait under "Not
/// assigned yet": begun before an account was known, or for one the iPhone left meanwhile
/// (audit G-12). An encrypted account's tasks come from the iPhone while the app is in front, or
/// the list says why not (issue #81, ``WatchProtectedStatusView``).
///
/// In Always On the system dims the screen and the task titles are redacted
/// (`watchAppearance()`, audit G-5); the list adds no dimming of its own.
///
/// System components only, so watchOS draws them with Liquid Glass: list sections
/// with title-case headers and a section footer, a standard toolbar placement for "+".
struct WatchTodayView: View {
    let model: WatchTodayModel
    #if DEBUG
    /// The prototype's pretend iPhone, for the reachability switch (Debug builds only);
    /// `nil` with the real iPhone link.
    var simulation: SimulatedPhoneLink?
    #endif
    /// A tapped reminder notification asks to show its task (issue #27).
    var reminders: WatchReminderRouter?
    /// The New Task control asks to open dictation (audit G-20).
    var quickAdd: WatchQuickAddRequests?

    @Environment(\.isLuminanceReduced) private var isLuminanceReduced
    @State private var isCapturing = false
    /// Which account was open on the iPhone when the capture began: a task begun before one
    /// was known never goes into one that appeared meanwhile, and one begun for an account
    /// the iPhone left meanwhile is kept for no account (the draft stays open, audit G-12).
    @State private var captureAccount = WatchPhoneAccount.unknown
    /// That account was encrypted: the words are for the iPhone only, whatever opens meanwhile.
    @State private var capturesProtected = false
    @State private var path: [WatchRoute] = []

    /// The groups of the list, in order. This Evening follows Today (owner decision Q5,
    /// issue #113); with an older iPhone app, whose snapshot does not mark evening tasks,
    /// they are listed under Today.
    private enum ListGroup: Hashable {
        /// The apps speak different message schemas: which one to update.
        case update(WatchUpdateNotice)
        /// This many changes were dropped, unsent, at a sign-out or account switch.
        case discarded(Int)
        /// Changes kept on the Watch could not be read.
        case unreadable
        /// The snapshot is of an earlier day; `true` when it does not cover today.
        case stale(isOutdated: Bool)
        /// The iPhone app is signed out.
        case signedOut
        /// The iPhone app keeps the open account's content to itself, or its tasks are not on the
        /// Watch right now (issue #81).
        case withheld
        /// No snapshot from the iPhone yet.
        case waitingForPhone
        case nothingPlanned
        case overdue
        case today
        case evening
        case addedToInbox
        case unassigned
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                sections
                #if DEBUG
                if let simulation {
                    Section("Prototype") {
                        WatchSimulationControls(link: simulation)
                    }
                }
                #endif
            }
            // Headers as written, in title case (docs/design.md "Lists"), never
            // uppercased by the system.
            .textCase(nil)
            .transaction { transaction in
                if isLuminanceReduced {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
            .navigationTitle(Text("Today"))
            .navigationDestination(for: WatchRoute.self) { route in
                switch route {
                case let .lists(scope): WatchListsView(model: model, scope: scope, path: $path)
                case let .list(id, scope): WatchListView(model: model, id: id, scope: scope, path: $path)
                case let .task(route): WatchTaskDetailView(model: model, route: route)
                }
            }
            // Another account or workspace, a project no longer shared: its screens close.
            .onChange(of: WatchRoute.valid(path, account: model.phoneAccount, lists: model.routeLists)) { _, valid in
                if valid != path { path = valid }
            }
            .onChange(of: reminders?.pending, initial: true) { _, pending in
                guard pending != nil, let route = reminders?.take(), route.account == model.phoneAccount else {
                    return
                }
                path = [.task(route)]
            }
            .toolbar {
                if let lists = model.lists {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            path = [.lists(WatchListScope(account: model.phoneAccount, lists: lists))]
                        } label: {
                            Label {
                                Text("Lists", tableName: "WatchLists")
                            } icon: {
                                Image(systemName: "list.bullet")
                            }
                        }
                    }
                }
                // No capture while the iPhone app is signed out: there is no account to
                // add the task to.
                if model.acceptsChanges {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            beginCapture()
                        } label: {
                            Label("Add task", systemImage: "plus")
                                .onAccentLabel()
                        }
                    }
                }
            }
            .onOpenURL { url in
                // The New Task complication (WP-51): straight to dictation, over Today.
                guard ExtensionLink(url: url) == .quickAdd else { return }
                openCapture()
            }
            .onChange(of: quickAdd?.isPending, initial: true) { _, pending in
                // The New Task control (audit G-20): the same as the complication.
                guard pending == true, quickAdd?.take() == true else { return }
                openCapture()
            }
            .sheet(isPresented: $isCapturing, onDismiss: { model.endCapture() }) {
                WatchCaptureView(
                    read: { model.dictation($0) }, dayStartMinutes: model.dayStartMinutes,
                    isUnassigned: !sendsCapture
                        && (captureAccount.key == nil || captureAccount != model.phoneAccount),
                    onSend: protectedSender,
                    onAdd: { model.capture($0, startedFor: captureAccount) }
                )
                .redacted(reason: sendsCapture && model.protected.isConcealed ? .privacy : [])
            }
        }
        .watchProtectedFailure(of: model.protected)
    }

    /// Whether the task goes to the iPhone at once, and is never kept on the Watch: begun for an
    /// encrypted account, or for one encrypted since.
    private var sendsCapture: Bool {
        capturesProtected || (model.protected.isActive && captureAccount == model.phoneAccount)
    }

    private var protectedSender: (@MainActor @Sendable (WatchDictation) async -> WatchCaptureRefusal?)? {
        guard sendsCapture else { return nil }
        return { await model.captureProtected($0, startedFor: captureAccount) }
    }

    private func beginCapture() {
        // A second Quick Add request must not retarget an open draft after an account switch.
        guard !isCapturing else { return }
        captureAccount = model.phoneAccount
        capturesProtected = model.protected.isActive
        isCapturing = true
    }

    /// Dictation over Today, from the New Task complication or control.
    private func openCapture() {
        path = []
        // Signed out on the iPhone: the list says so, and there is nothing to add to.
        guard model.acceptsQuickCapture else { return }
        beginCapture()
    }

    var sections: some View {
        let content = model.content
        let groups = Self.groups(for: content, updateNotice: model.updateNotice)
        return ForEach(groups, id: \.self) { group in
            Section {
                rows(of: group, in: content)
            } header: {
                header(of: group)
            } footer: {
                if group == groups.last {
                    WatchFreshnessFooter(
                        // No "Updated" time before the first snapshot or while signed
                        // out: it would mean nothing.
                        updatedAt: content.isWaitingForPhone || content.isPhoneSignedOut
                            || content.isPhoneWithheld
                            ? nil : content.updatedAt,
                        hiddenCount: content.hiddenCount,
                        // The status of an encrypted account says it already.
                        isPhoneReachable: model.isPhoneReachable || model.protected.hidesTasks
                    )
                }
            }
        }
    }

    /// The groups that have something to show. Never empty: before the first snapshot
    /// "Waiting for iPhone", while signed out "Signed out on iPhone", and an empty Today
    /// shows "Nothing planned for today".
    private static func groups(for content: WatchTodayContent, updateNotice: WatchUpdateNotice?) -> [ListGroup] {
        var groups: [ListGroup] = []
        if let updateNotice { groups.append(.update(updateNotice)) }
        if let discarded = content.discarded { groups.append(.discarded(discarded.count)) }
        if content.hasUnreadableChanges { groups.append(.unreadable) }
        if content.isPhoneSignedOut {
            groups.append(.signedOut)
        } else if content.isPhoneWithheld {
            groups.append(.withheld)
        } else if content.isWaitingForPhone {
            groups.append(.waitingForPhone)
        } else {
            if content.freshness != .current { groups.append(.stale(isOutdated: content.freshness == .outdated)) }
            // Too old to know: not "nothing planned".
            if content.isTodayEmpty, content.freshness != .outdated { groups.append(.nothingPlanned) }
            if !content.overdue.isEmpty { groups.append(.overdue) }
            if !content.today.isEmpty { groups.append(.today) }
            if !content.evening.isEmpty { groups.append(.evening) }
        }
        if !content.unassigned.isEmpty { groups.append(.unassigned) }
        if !content.addedToInbox.isEmpty { groups.append(.addedToInbox) }
        return groups
    }

    @ViewBuilder
    private func header(of group: ListGroup) -> some View {
        switch group {
        case .update, .discarded, .unreadable, .stale, .signedOut, .withheld, .waitingForPhone, .nothingPlanned:
            EmptyView()
        case .overdue: Text("Overdue")
        case .today: Text("Today")
        case .evening: WatchLabel("This Evening", systemImage: "moon.stars")
        case .addedToInbox: WatchText("Added to Inbox")
        case .unassigned: WatchText("Not assigned yet")
        }
    }

    @ViewBuilder
    private func rows(of group: ListGroup, in content: WatchTodayContent) -> some View {
        switch group {
        case let .update(notice):
            WatchUpdateNoticeView(notice: notice)
        case let .discarded(count):
            WatchDiscardedNoticeView(count: count)
            Button {
                model.dismissDiscarded()
            } label: {
                Text("OK")
            }
        case .unreadable:
            WatchUnreadableNoticeView()
            Button {
                model.dismissUnreadable()
            } label: {
                Text("OK")
            }
        case let .stale(isOutdated):
            WatchStaleNoticeView(updatedAt: content.updatedAt, isOutdated: isOutdated)
        case .signedOut:
            WatchSignedOutView()
        case .withheld:
            if model.protected.isActive {
                WatchProtectedStatusView(model.protected)
            } else {
                WatchWithheldView()
            }
        case .waitingForPhone:
            WatchWaitingForPhoneView()
            // Dictation works without the iPhone: the task waits on the Watch.
            Button {
                beginCapture()
            } label: {
                WatchButtonLabel("Add task", systemImage: "plus")
            }
        case .nothingPlanned:
            // Today's symbol (owner decision Q2), as on the iPhone's Today tab.
            WatchLabel("Nothing planned for today", systemImage: "sun.max")
                .font(.headline)
            Button {
                beginCapture()
            } label: {
                WatchButtonLabel("Add task", systemImage: "plus")
            }
        case .overdue: rows(content.overdue)
        case .today: rows(content.today)
        case .evening: rows(content.evening)
        case .addedToInbox: rows(content.addedToInbox)
        case .unassigned: unassignedRows(in: content)
        }
    }

    /// The tasks of no account: what that means, Add to Inbox once an account is open, and
    /// each task with Delete (swipe, VoiceOver action, and in the task).
    @ViewBuilder
    private func unassignedRows(in content: WatchTodayContent) -> some View {
        WatchUnassignedNoticeView(canAssign: content.assignmentOffer != nil)
        if let offer = content.assignmentOffer {
            Button {
                model.assign(offer)
            } label: {
                WatchButtonLabel("Add to Inbox", systemImage: "tray.and.arrow.down")
            }
        }
        let account = model.phoneAccount
        ForEach(content.unassigned) { row in
            let route = WatchTaskRoute(id: row.id, account: account)
            taskLink(row, route: route)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        delete(row)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
                .accessibilityAction(named: Text("Delete")) { delete(row) }
        }
    }

    private func delete(_ row: WatchTodayContent.Row) {
        if let id = row.unassignedCommandID { model.deleteUnassigned(id) }
    }

    /// A row that opens its task: a button that pushes it on the navigation path, as a
    /// value-based `NavigationLink` would. A link outside the `NavigationStack` (the snapshot
    /// tests draw the sections without one) looks disabled and would hide how rows look
    /// (audit G-16).
    private func taskLink(_ row: WatchTodayContent.Row, route: WatchTaskRoute) -> some View {
        Button {
            guard route.account == model.phoneAccount else { return }
            path.append(.task(route))
        } label: {
            WatchTaskRow(row: row, today: model.day)
                // The text of a row, not of a control: never in the accent.
                .foregroundStyle(Color.primary)
        }
    }

    private func rows(_ rows: [WatchTodayContent.Row]) -> some View {
        let account = model.phoneAccount
        return ForEach(rows) { row in
            let route = WatchTaskRoute(id: row.id, account: account)
            taskLink(row, route: route)
                .accessibilityAction(named: row.isCompleted ? Text("Mark as not done") : Text("Complete")) {
                    model.setCompletion(of: route, shown: row, to: !row.isCompleted)
                }
        }
    }
}

#if DEBUG
/// Prototype only: switches the pretend iPhone's reachability, so changes can be seen
/// staying "Saved on Watch".
struct WatchSimulationControls: View {
    let link: SimulatedPhoneLink
    @State private var isReachable: Bool

    init(link: SimulatedPhoneLink) {
        self.link = link
        _isReachable = State(initialValue: link.isPhoneReachable)
    }

    var body: some View {
        Toggle("iPhone reachable", isOn: $isReachable)
            .onChange(of: isReachable) { _, reachable in
                link.setPhoneReachable(reachable)
            }
    }
}

#Preview("Today") {
    let link = SimulatedPhoneLink()
    WatchTodayView(
        model: WatchTodayModel(
            snapshot: WatchFixtureFeed.todaySnapshot(language: .english, now: Date(), calendar: .autoupdatingCurrent),
            link: link
        ),
        simulation: link
    )
}

#Preview("Heute, iPhone nicht erreichbar") {
    let link = SimulatedPhoneLink(isPhoneReachable: false)
    WatchTodayView(
        model: WatchTodayModel(
            snapshot: WatchFixtureFeed.todaySnapshot(language: .german, now: Date(), calendar: .autoupdatingCurrent),
            link: link
        ),
        simulation: link
    )
    .environment(\.locale, Locale(identifier: "de"))
}

#Preview("Empty") {
    let link = SimulatedPhoneLink()
    WatchTodayView(
        model: WatchTodayModel(
            snapshot: WatchFixtureFeed.todaySnapshot(
                language: .english, now: Date(), calendar: .autoupdatingCurrent, empty: true),
            link: link
        ),
        simulation: link
    )
}

#Preview("Waiting for iPhone") {
    let link = SimulatedPhoneLink(isPhoneReachable: false)
    WatchTodayView(model: WatchTodayModel(snapshot: .none, link: link), simulation: link)
}

#Preview("Signed out on iPhone, 2 changes not sent") {
    let link = SimulatedPhoneLink()
    let store = WatchTodayStore.inMemory(
        snapshot: WatchFixtureFeed.todaySnapshot(language: .english, now: Date(), calendar: .autoupdatingCurrent))
    let _ = store.complete("task-preview-1")
    let _ = store.addFromDictation("Call the plumber")
    let _ = store.receive(.snapshot(.signedOut(at: Date())))
    WatchTodayView(model: WatchTodayModel(store: store, link: link), simulation: link)
}

#Preview("iPhone-App veraltet") {
    let link = SimulatedPhoneLink()
    let store = WatchTodayStore.inMemory(
        snapshot: WatchFixtureFeed.todaySnapshot(language: .german, now: Date(), calendar: .autoupdatingCurrent))
    // A message from an iPhone app with an older schema.
    let _ = store.receive(.incompatible(peerVersion: WatchSchema.version - 1))
    WatchTodayView(model: WatchTodayModel(store: store, link: link), simulation: link)
        .environment(\.locale, Locale(identifier: "de"))
}
#endif
