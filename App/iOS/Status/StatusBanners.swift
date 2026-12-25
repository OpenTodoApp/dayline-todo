#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// Status surfaces in the content layer (docs/design.md "Visual language", "Not
// allowed" and "States every screen must handle"; issue #67). Banners sit above a
// list's rows, inside the list, on a semantic fill (`.fill.tertiary`), never on glass.
// Apple keeps Liquid Glass for "a distinct functional layer for controls and
// navigation elements" ("Adopting Liquid Glass"), and the HIG says: "Don't use Liquid
// Glass in the content layer ... Instead, use standard materials for elements in the
// content layer" (Human Interface Guidelines, "Materials"). Text first; the attention
// tint and the symbol only add to it.

/// The banners above a task list's rows, as the list's first section: a change that
/// couldn't be stored, shared projects lost in a server restore, a stopped move between shared
/// projects, tasks with unsent changes that the server deleted, then the sync status. No section
/// when there is none of them.
///
/// The failed write comes from the window's ``UndoCoordinator`` in the environment
/// (``SwiftUI/View/writeFailureBanners(_:)``).
struct ListStatusSection: View {
    let status: StatusModel

    @Environment(UndoCoordinator.self) private var undo: UndoCoordinator?

    var body: some View {
        if ListStatusBanners.isVisible(status: status, undo: undo) {
            Section {
                ListStatusBanners.Stack(status: status, undo: undo)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
    }
}

/// The same banners above content they can't scroll with (an empty state, the timeline, the
/// Trash), with the standard padding. With too little height they scroll on their own
/// (``PinnedStatusBanners``). Nothing (and no padding) when there is neither.
struct ListStatusBanners: View {
    let status: StatusModel

    @Environment(UndoCoordinator.self) private var undo: UndoCoordinator?

    var body: some View {
        if Self.isVisible(status: status, undo: undo) {
            PinnedStatusBanners {
                Stack(status: status, undo: undo)
                    .padding()
            }
        }
    }

    static func isVisible(status: StatusModel, undo: UndoCoordinator?) -> Bool {
        status.banner != nil || undo?.failure != nil || status.purgeNotice != nil
            || !status.refusedStructureChanges.isEmpty || status.localDataNotice != nil
            || status.restoreAccessNotice != nil || status.stoppedMoveNotice != nil
    }

    /// The failed write first (the user just did it), then what the lists can't show of the
    /// local copy, the shared projects lost in a server restore and a stopped move between
    /// shared projects (issue #81), the purge notice, the refused changes to projects, sections
    /// and labels (issue #26), then the sync status.
    struct Stack: View {
        let status: StatusModel
        let undo: UndoCoordinator?

        var body: some View {
            VStack(spacing: 8) {
                if let undo, let failure = undo.failure {
                    WriteFailureBanner(failure: failure, undo: undo)
                }
                if let notice = status.localDataNotice {
                    LocalDataNoticeBanner(notice: notice) { status.act(on: notice) }
                }
                if let notice = status.restoreAccessNotice {
                    RestoreAccessNoticeBanner(notice: notice) { await status.dismissRestoreAccessNotice(notice) }
                }
                if let notice = status.stoppedMoveNotice {
                    StoppedMoveNoticeBanner { await status.dismissStoppedMoveNotice(notice) }
                }
                if let notice = status.purgeNotice {
                    PurgeNoticeBanner(notice: notice) { await status.dismissPurgeNotice() }
                }
                ForEach(status.refusedStructureChanges) { change in
                    RefusedStructureBanner(status: status, change: change)
                }
                if let banner = status.banner {
                    StatusBannerView(banner: banner) { await status.retryFailedChanges() }
                }
            }
        }
    }
}

/// The sync status above a list (docs/design.md, "States every screen must handle"):
/// offline or server unreachable with the last sync and pending changes, failed
/// changes with Retry, or a problem that needs the user.
struct StatusBannerView: View {
    let banner: StatusBanner
    let retry: @MainActor () async -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.accountBannerName) private var serverName

    var body: some View {
        StatusBannerSurface(hasActions: banner.offersRetry) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    // Which server, with several; without a network it's none in particular.
                    if let serverName, !isOffline {
                        Text(verbatim: serverName).font(.subheadline.weight(.medium))
                    }
                    title.font(.headline)
                    ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                        detail
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbolName)
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .combine)
        } actions: {
            if banner.offersRetry {
                Button(ErrorAction.retry.title(locale: locale)) {
                    Task { await retry() }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("status-banner-retry")
            }
        }
        .accessibilityIdentifier("status-banner")
    }

    private var title: Text {
        switch banner {
        case let .notSynced(count, _):
            Text("\(count) changes not synced", tableName: "Status")
        case .offline:
            Text(verbatim: ErrorPresentation(.offline, locale: locale).title)
        case .serverUnreachable:
            Text(verbatim: ErrorPresentation(.tunnelUnavailable(), locale: locale).title)
        case let .needsAttention(error):
            Text(verbatim: ErrorPresentation(error, locale: locale).title)
        }
    }

    private var isOffline: Bool {
        if case .offline = banner { true } else { false }
    }

    private var details: [Text] {
        switch banner {
        case let .notSynced(_, error):
            return error.map { [Text(verbatim: ErrorPresentation($0, locale: locale).title)] } ?? []
        case let .offline(lastSyncedAt, pending), let .serverUnreachable(lastSyncedAt, pending):
            var lines: [Text] = []
            if let lastSyncedAt {
                lines.append(Text("Last synced \(formatted(lastSyncedAt))", tableName: "Status"))
            }
            if pending > 0 {
                lines.append(Text("\(pending) pending changes", tableName: "Status"))
            }
            return lines
        case let .needsAttention(error):
            return ErrorPresentation(error, locale: locale).message.map { [Text(verbatim: $0)] } ?? []
        }
    }

    private var symbolName: String {
        switch banner {
        case .notSynced: "exclamationmark.triangle"
        case .offline: ErrorPresentation(.offline).symbolName
        case .serverUnreachable: ErrorPresentation(.tunnelUnavailable()).symbolName
        case let .needsAttention(error): ErrorPresentation(error).symbolName
        }
    }

    /// "14:02" today, otherwise with the date.
    private func formatted(_ date: Date) -> String {
        let style = Date.FormatStyle(
            date: calendar.isDateInToday(date) ? .omitted : .abbreviated,
            time: .shortened,
            locale: locale,
            calendar: calendar,
            timeZone: calendar.timeZone)
        return date.formatted(style)
    }
}

/// A change or undo that couldn't be stored, above the list it came from: what
/// failed, why, and Retry (which sends the same command, so the input is kept) or
/// Dismiss. In the content layer rather than a floating toast or a modal alert, so the
/// list stays usable and the user decides when to act (docs/design.md "Write failed":
/// input is never dropped).
struct WriteFailureBanner: View {
    let failure: WriteFailure
    let undo: UndoCoordinator

    @Environment(\.locale) private var locale
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    var body: some View {
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    WriteFailureText.headline(for: failure)
                        .font(.headline)
                    detail
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .combine)
        } actions: {
            if failure.canRetry {
                Button(ErrorAction.retry.title(locale: locale)) {
                    Task { await undo.retry() }
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("write-failure-retry")
            }
            Button {
                undo.dismissFailure()
            } label: {
                Text("Dismiss", tableName: "Status")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("write-failure-dismiss")
        }
        .accessibilityIdentifier("write-failure-banner")
    }

    private var detail: Text {
        switch failure.reason {
        case let .error(error):
            Text(verbatim: ErrorPresentation(error, locale: locale).title)
        case .conflict:
            Text("The task changed in the meantime.", tableName: "Status")
        case let .unsupported(write):
            EncryptedSession.refusedOccurrence(in: failure, isEncrypted: isEncryptedSession)
                ?? UnsupportedWriteText.text(for: write, isUndated: failure.refusedOccurrence == .undated)
        case .needsConnection:
            Text(
                "Completing or skipping a repeating task needs a connection to your server. Nothing was changed.",
                tableName: "Status")
        case .readOnly:
            Text("Your role in this shared project doesn't allow this change.", tableName: "Status")
        case .storage:
            Text(verbatim: StorageFailurePresentation.detail(locale: locale))
        case .unmergedNote:
            Text(
                "Some note text would be left behind. Open the task and its subtasks in the OpenTodo web app, then sync before moving them.",
                tableName: "AccountUnlock")
        case .transferPaused:
            Text("Encrypted sync paused", tableName: "AccountUnlock")
        case .incompleteMove:
            Text(
                "The task may be in both projects. Dayline deleted nothing. Check both projects before you try again.",
                tableName: "AccountUnlock")
        }
    }
}

/// The lists don't show everything the local copy holds: it can't be read (with Retry), or
/// some tasks in it are damaged (with Dismiss).
struct LocalDataNoticeBanner: View {
    let notice: LocalDataNotice
    let act: @MainActor () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = LocalDataNoticePresentation(notice, locale: locale)
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    Text(verbatim: presentation.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        } actions: {
            Button(presentation.actionTitle, action: act)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("local-data-notice-action")
        }
        .typesettingLanguage(locale.language)
        .accessibilityIdentifier("local-data-notice-banner")
    }
}

/// Tasks with changes that weren't sent yet were deleted on the server: it purged them,
/// or their shared project left the account (issue #299). Their changes are gone, so
/// there is nothing to retry; the notice shows once, until Dismiss.
struct PurgeNoticeBanner: View {
    let notice: PurgeNotice
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = PurgeNoticePresentation(taskCount: notice.taskCount, locale: locale)
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    Text(verbatim: presentation.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "trash.slash")
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        } actions: {
            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("purge-notice-dismiss")
        }
        .typesettingLanguage(locale.language)
        .accessibilityIdentifier("purge-notice-banner")
    }
}

/// Shared projects after a server restore (issue #81): removed from this device because the
/// account no longer has access to them, held back on it because their ownership isn't
/// confirmed, or both. Names no project; shows until Dismiss, also after a relaunch. Dismiss
/// only hides it.
struct RestoreAccessNoticeBanner: View {
    let notice: RestoreAccessNotice
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: notice.hasUnconfirmedOwnership,
            hasRemovedProjects: notice.hasRemovedProjects, locale: locale)
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    ForEach(presentation.details, id: \.self) { detail in
                        Text(verbatim: detail)
                            .font(.subheadline)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: presentation.symbolName)
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        } actions: {
            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("restore-access-notice-dismiss")
        }
        .typesettingLanguage(locale.language)
        .accessibilityIdentifier("restore-access-notice-banner")
    }
}

/// A move between two shared projects, or its undo, was stopped or has an unknown outcome, so the
/// task may be in both, or one copy already in the Trash (issue #81). Names no task or project;
/// shows until Dismiss, also after a relaunch.
struct StoppedMoveNoticeBanner: View {
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = StoppedMoveNoticePresentation(locale: locale)
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    Text(verbatim: presentation.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        } actions: {
            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("stopped-move-notice-dismiss")
        }
        .typesettingLanguage(locale.language)
        .accessibilityIdentifier("stopped-move-notice-banner")
    }
}

/// A change to a project, a section or a label that the server refused (issue #26): the
/// lists show the server's version again, and "Show…" opens what the user entered
/// (``RefusedStructureSheet``). The notice stays until the change is discarded or entered
/// again.
struct RefusedStructureBanner: View {
    let status: StatusModel
    let change: RefusedStructureChange

    @Environment(\.locale) private var locale
    @State private var isShowingChange = false

    var body: some View {
        let presentation = RefusedStructurePresentation(
            change, canCorrect: status.structure?.canCorrect(change) ?? false, locale: locale)
        StatusBannerSurface {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: presentation.title)
                        .font(.headline)
                    Text(verbatim: presentation.reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "xmark.octagon")
                    .foregroundStyle(StatusTint(.attention))
                    .font(.headline)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
        } actions: {
            Button {
                isShowingChange = true
            } label: {
                Text(verbatim: presentation.showTitle)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("refused-structure-show")
        }
        .typesettingLanguage(locale.language)
        .accessibilityIdentifier("refused-structure-banner")
        .sheet(isPresented: $isShowingChange) {
            RefusedStructureSheet(status: status, change: change) { isShowingChange = false }
        }
    }
}

/// The failed-write banner as the first section of a form (the task detail), where a
/// change made on that screen would otherwise fail out of sight. Nothing without a
/// failure.
struct WriteFailureSection: View {
    @Environment(UndoCoordinator.self) private var undo: UndoCoordinator?

    var body: some View {
        if let undo, let failure = undo.failure {
            Section {
                WriteFailureBanner(failure: failure, undo: undo)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
        }
    }
}

/// The headline of a failed write, for the banner and the VoiceOver announcement.
enum WriteFailureText {
    static func headline(for failure: WriteFailure) -> Text {
        if failure.isUndo { return Text("Couldn't undo the change", tableName: "Status") }
        if failure.isRedo { return Text("Couldn't redo the change", tableName: "Status") }
        return Text("Couldn't save the change", tableName: "Status")
    }

    static func announcement(for failure: WriteFailure) -> String {
        if failure.isUndo { return String(localized: "Couldn't undo the change", table: "Status") }
        if failure.isRedo { return String(localized: "Couldn't redo the change", table: "Status") }
        return String(localized: "Couldn't save the change", table: "Status")
    }
}

/// The shared look of the status banners: text and symbol, then the buttons (side by
/// side, stacked at accessibility text sizes), on the content layer's semantic fill.
private struct StatusBannerSurface<Content: View, Actions: View>: View {
    /// `false` leaves out the row of buttons and the space above it.
    var hasActions = true
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            content()
            if hasActions {
                layout {
                    actions()
                }
            }
        }
        .statusBannerSurface()
        .accessibilityElement(children: .contain)
    }
}

extension View {
    /// Makes `undo`'s failed writes available to the banners of every list and form
    /// below (``ListStatusBanners``, ``WriteFailureSection``) and announces each new
    /// failure to VoiceOver once, wherever it shows.
    func writeFailureBanners(_ undo: UndoCoordinator) -> some View {
        environment(undo)
            .onChange(of: undo.failure) { _, failure in
                guard let failure else { return }
                ActionAnnouncement.failure(WriteFailureText.announcement(for: failure)).post()
            }
    }
}
#endif
