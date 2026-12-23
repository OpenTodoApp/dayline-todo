import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoRepository
import SwiftUI

struct TrashScreen: View {
    static var title: Text { Text("Trash", tableName: "Trash") }
    let lists: TaskLists
    @State private var items: [TrashItem]?
    @State private var unavailable = false
    @State private var restoring: Set<TrashItem.ID> = []
    @State private var error: TrashRestoreError?

    var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            SignInAgainBanners()
            #endif
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(Self.title)
        .task {
            for await rows in lists.repository.trash() { items = rows }
            if !Task.isCancelled, items == nil { unavailable = true }
        }
        .alert(
            Text("Couldn’t restore item", tableName: "Trash"),
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button(role: .cancel) {
                error = nil
            } label: {
                Text("OK", tableName: "Trash")
            }
        } message: {
            switch error {
            case .forbidden:
                Text("Your role doesn’t allow you to restore this item.", tableName: "Trash")
            case .unavailable, nil:
                Text("This item could no longer be restored. Check Trash and try again.", tableName: "Trash")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch ListPhase(hasLoaded: items != nil, isEmpty: items?.isEmpty ?? true, status: lists.status.status) {
        case .loading where unavailable:
            ContentUnavailableView {
                Label {
                    Text("Trash is unavailable", tableName: "Trash")
                } icon: {
                    Image(systemName: "trash")
                }
            }
        case .loading:
            ProgressView { Text("Loading Trash…", tableName: "Trash") }
        case .waitingForSignIn:
            WaitingForSignInView()
        case let .unavailable(error):
            #if os(iOS)
            UnavailableView(error: error) { await lists.status.retryFailedChanges() }
            #else
            MacUnavailableView(error: error) { await lists.status.retryFailedChanges() }
            #endif
        case .empty, .content:
            #if os(iOS)
            ListStatusBanners(status: lists.status)
            #else
            if lists.status.localDataNotice != nil {
                MacLocalDataBanner(status: lists.status)
                    .padding(.horizontal)
            }
            if let notice = lists.status.restoreAccessNotice {
                MacRestoreAccessNoticeBanner { await lists.status.dismissRestoreAccessNotice(notice) }
                    .padding(.horizontal)
            }
            if let notice = lists.status.stoppedMoveNotice {
                MacStoppedMoveNoticeBanner { await lists.status.dismissStoppedMoveNotice(notice) }
                    .padding(.horizontal)
            }
            if let notice = lists.status.purgeNotice {
                MacPurgeNoticeBanner(notice: notice) { await lists.status.dismissPurgeNotice() }
                    .padding(.horizontal)
            }
            if let banner = lists.status.banner {
                MacStatusBanner(banner: banner) { await lists.status.retryFailedChanges() }
                    .padding(.horizontal)
            }
            #endif
            TrashList(items: items ?? [], restoring: restoring) { item in
                Task { await restore(item) }
            }
            .syncRefreshable()
        }
    }

    private func restore(_ item: TrashItem) async {
        guard restoring.insert(item.id).inserted else { return }
        defer { restoring.remove(item.id) }
        do {
            // Withdraws an Undo that is still on offer for this item's deletion (#393).
            try await lists.restoreFromTrash(item)
            if item.restoresCopy {
                AccessibilityNotification.Announcement(
                    String(localized: "Copy restored to Inbox", table: "Trash")
                ).post()
            } else {
                AccessibilityNotification.Announcement(String(localized: "Item restored", table: "Trash")).post()
            }
        } catch is CancellationError {
            return
        } catch {
            self.error = error as? TrashRestoreError ?? .unavailable
        }
    }
}

/// The same native list on both platforms, with a separate action target per writable row.
struct TrashList: View {
    let items: [TrashItem]
    var restoring: Set<TrashItem.ID> = []
    let restore: (TrashItem) -> Void

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("Trash is empty", tableName: "Trash")
                } icon: {
                    Image(systemName: "trash")
                }
            }
            .accessibilityIdentifier("trash-empty")
        } else {
            List(items) { item in
                TrashRow(item: item, isRestoring: restoring.contains(item.id)) { restore(item) }
            }
            #if os(iOS)
            .listKind(.navigation)
            #endif
            .accessibilityIdentifier("trash-list")
        }
    }
}

private struct TrashRow: View {
    let item: TrashItem
    let isRestoring: Bool
    let restore: () -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone

    var body: some View {
        let layout =
            textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        layout {
            details
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.canRestore {
                Menu {
                    if item.restoresCopy {
                        Button(action: restore) { Text("Restore a copy to Inbox", tableName: "Trash") }
                    } else {
                        Button(action: restore) { Text("Restore", tableName: "Trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.borderless)
                .fixedSize()
                .disabled(isRestoring)
                .accessibilityLabel(Text("Actions for \(title)", tableName: "Trash"))
                .accessibilityIdentifier("trash-actions-\(item.id.accessibilitySuffix)")
            }
        }
        .padding(.vertical, 4)
    }

    private var details: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title)
                if let projectName = item.projectName {
                    Text(projectName: projectName)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                Text("Deleted \(deletionDate)", tableName: "Trash")
                    .font(.subheadline)
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(kind)
    }

    private var deletionDate: String {
        var style = Date.FormatStyle().day().month().year().hour().minute().locale(locale)
        style.timeZone = timeZone
        return item.deletedAt.formatted(style)
    }

    private var kind: Text {
        switch item.id {
        case .task: Text("Task", tableName: "Trash")
        case .project: Text("Project", tableName: "Trash")
        }
    }

    private var title: String {
        if item.hasEncryptedTitle { return String(localized: "Encrypted item", table: "Trash") }
        if item.title.isEmpty { return String(localized: "Untitled item", table: "Trash") }
        return item.title
    }

    private var symbol: String {
        switch item.id {
        case .task: "checklist"
        case .project: "folder"
        }
    }
}
