#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The sync status above a list (docs/design.md, "States every screen must handle"):
/// offline or server unreachable with the last sync and pending changes, failed
/// changes with Retry, or a problem that needs the user. Text first; colour and
/// symbol only add to it. Sits in the content on a semantic fill, not glass.
struct MacStatusBanner: View {
    let banner: StatusBanner
    let retry: @MainActor () async -> Void

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    title.font(.headline)
                    ForEach(Array(details.enumerated()), id: \.offset) { _, detail in
                        detail.foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbolName)
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)

            if banner.offersRetry {
                Button(ErrorAction.retry.title(locale: locale)) {
                    Task { await retry() }
                }
                .accessibilityIdentifier("status-banner-retry")
            }
        }
        .statusBannerSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("status-banner")
    }

    private var title: Text {
        switch banner {
        case let .notSynced(count, _):
            Text("\(count) changes not synced", tableName: "Mac")
        case .offline:
            Text(verbatim: ErrorPresentation(.offline, locale: locale).title)
        case .serverUnreachable:
            Text(verbatim: ErrorPresentation(.tunnelUnavailable(), locale: locale).title)
        case let .needsAttention(error):
            Text(verbatim: ErrorPresentation(error, locale: locale).title)
        }
    }

    private var details: [Text] {
        switch banner {
        case let .notSynced(_, error):
            return error.map { [Text(verbatim: ErrorPresentation($0, locale: locale).title)] } ?? []
        case let .offline(lastSyncedAt, pending), let .serverUnreachable(lastSyncedAt, pending):
            var lines: [Text] = []
            if let lastSyncedAt {
                lines.append(Text("Last synced \(formatted(lastSyncedAt))", tableName: "Mac"))
            }
            if pending > 0 {
                lines.append(Text("\(pending) pending changes", tableName: "Mac"))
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

/// The lists don't show everything the local copy holds: it can't be read (with Retry), or
/// some tasks in it are damaged (with Dismiss). Nothing while all is well.
struct MacLocalDataBanner: View {
    let status: StatusModel

    @Environment(\.locale) private var locale

    var body: some View {
        if let notice = status.localDataNotice {
            let presentation = LocalDataNoticePresentation(notice, locale: locale)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: presentation.title).font(.headline)
                        Text(verbatim: presentation.detail).foregroundStyle(.secondaryText)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(StatusTint(.attention))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
                .frame(maxWidth: .infinity, alignment: .leading)

                Button(presentation.actionTitle) { status.act(on: notice) }
                    .accessibilityIdentifier("local-data-notice-action")
            }
            .statusBannerSurface()
            .typesettingLanguage(locale.language)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("local-data-notice-banner")
        }
    }
}

/// ``MacLoadingList``, under the notice while the local copy can't be read: nothing arrives
/// until then.
struct MacLocalLoadingList: View {
    let status: StatusModel

    var body: some View {
        if status.localDataNotice != nil {
            VStack(spacing: 0) {
                MacLocalDataBanner(status: status).padding()
                MacLoadingList()
            }
        } else {
            MacLoadingList()
        }
    }
}

/// Shared projects after a server restore (issue #81): removed from this device because the
/// account no longer has access to them, held back on it because their ownership isn't
/// confirmed, or both. Names no project; shows until Dismiss, also after a relaunch. Dismiss
/// only hides it.
struct MacRestoreAccessNoticeBanner: View {
    let notice: RestoreAccessNotice
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = RestoreAccessNoticePresentation(
            hasUnconfirmedOwnership: notice.hasUnconfirmedOwnership,
            hasRemovedProjects: notice.hasRemovedProjects, locale: locale)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title).font(.headline)
                    ForEach(presentation.details, id: \.self) { detail in
                        Text(verbatim: detail).foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: presentation.symbolName)
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .accessibilityIdentifier("restore-access-notice-dismiss")
        }
        .statusBannerSurface()
        .typesettingLanguage(locale.language)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("restore-access-notice-banner")
    }
}

/// A move between two shared projects, or its undo, was stopped or has an unknown outcome, so the
/// task may be in both, or one copy already in the Trash (issue #81). Names no task or project;
/// shows until Dismiss, also after a relaunch.
struct MacStoppedMoveNoticeBanner: View {
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = StoppedMoveNoticePresentation(locale: locale)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title).font(.headline)
                    Text(verbatim: presentation.detail).foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .accessibilityIdentifier("stopped-move-notice-dismiss")
        }
        .statusBannerSurface()
        .typesettingLanguage(locale.language)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("stopped-move-notice-banner")
    }
}

/// Tasks with changes that weren't sent yet were deleted on the server: it purged them,
/// or their shared project left the account (issue #299). Their changes are gone, so
/// there is nothing to retry; the notice shows once, until Dismiss.
struct MacPurgeNoticeBanner: View {
    let notice: PurgeNotice
    let dismiss: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = PurgeNoticePresentation(taskCount: notice.taskCount, locale: locale)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title).font(.headline)
                    Text(verbatim: presentation.detail).foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "trash.slash")
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await dismiss() }
            } label: {
                Text(verbatim: presentation.dismissTitle)
            }
            .accessibilityIdentifier("purge-notice-dismiss")
        }
        .statusBannerSurface()
        .typesettingLanguage(locale.language)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("purge-notice-banner")
    }
}

/// The notices and the sync banner above Projects and the Trash, which keep them fixed. All in
/// one ``PinnedStatusBanners``: with one of them outside it, a small window left the others no
/// height, and no Dismiss.
struct MacPinnedStatusBanners: View {
    let status: StatusModel
    /// The edges where each banner has padding.
    var edges: Edge.Set = [.horizontal, .top]

    var body: some View {
        if status.localDataNotice != nil || status.restoreAccessNotice != nil || status.stoppedMoveNotice != nil
            || status.purgeNotice != nil || status.banner != nil
        {
            PinnedStatusBanners {
                if status.localDataNotice != nil {
                    MacLocalDataBanner(status: status)
                        .padding(edges)
                }
                if let notice = status.restoreAccessNotice {
                    MacRestoreAccessNoticeBanner(notice: notice) { await status.dismissRestoreAccessNotice(notice) }
                        .padding(edges)
                }
                if let notice = status.stoppedMoveNotice {
                    MacStoppedMoveNoticeBanner { await status.dismissStoppedMoveNotice(notice) }
                        .padding(edges)
                }
                if let notice = status.purgeNotice {
                    MacPurgeNoticeBanner(notice: notice) { await status.dismissPurgeNotice() }
                        .padding(edges)
                }
                if let banner = status.banner {
                    MacStatusBanner(banner: banner) { await status.retryFailedChanges() }
                        .padding(edges)
                }
            }
        }
    }
}

/// A change to a project, a section or a label that the server refused (issue #26): the
/// lists show the server's version again, and "Show…" opens what the user entered
/// (``RefusedStructureSheet``). The notice stays until the change is discarded or entered
/// again.
struct MacRefusedStructureBanner: View {
    let status: StatusModel
    let change: RefusedStructureChange

    @Environment(\.locale) private var locale
    @State private var isShowingChange = false

    var body: some View {
        let presentation = RefusedStructurePresentation(
            change, canCorrect: status.structure?.canCorrect(change) ?? false,
            protectsName: status.structure?.protectsName(change) ?? false, locale: locale)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: presentation.title).font(.headline)
                    Text(verbatim: presentation.reason).foregroundStyle(.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "xmark.octagon")
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                isShowingChange = true
            } label: {
                Text(verbatim: presentation.showTitle)
            }
            .accessibilityIdentifier("refused-structure-show")
        }
        .statusBannerSurface()
        .typesettingLanguage(locale.language)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("refused-structure-banner")
        .sheet(isPresented: $isShowingChange) {
            RefusedStructureSheet(status: status, change: change) { isShowingChange = false }
        }
    }
}

/// A change, undo or redo that couldn't be stored. The input is kept; Retry sends the
/// same command again. For a bulk action on several tasks (issue #194) it is one banner
/// for every change that failed ("Couldn't save 2 changes"), with one Retry, and it says
/// when a repeating task's completion needs a connection (issue #221).
struct MacWriteFailureBanner: View {
    let failure: WriteFailure
    let undo: UndoCoordinator
    /// The list's rows, to tell a repeating task's completion.
    var tasks: [TaskItem] = []

    @Environment(\.locale) private var locale
    @Environment(\.isEncryptedSession) private var isEncryptedSession

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: Self.headline(for: failure)).font(.headline)
                    detail.foregroundStyle(.secondaryText)
                    if needsConnection {
                        Text("Completing a repeating task needs a connection to your server.", tableName: "Selection")
                            .foregroundStyle(.secondaryText)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
            }
            .accessibilityElement(children: .combine)
            .frame(maxWidth: .infinity, alignment: .leading)

            if failure.canRetry {
                Button(ErrorAction.retry.title(locale: locale)) {
                    Task { await undo.retry() }
                }
                .accessibilityIdentifier("write-failure-retry")
            }
            Button {
                undo.dismissFailure()
            } label: {
                Text("Dismiss", tableName: "Mac")
            }
        }
        .statusBannerSurface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("write-failure-banner")
    }

    static func headline(for failure: WriteFailure) -> String {
        if failure.isUndo { return String(localized: "Couldn't undo the change", table: "Mac") }
        if failure.isRedo { return String(localized: "Couldn't redo the change", table: "Mac") }
        if failure.changeCount > 1 {
            return String(localized: "Couldn't save \(failure.changeCount) changes", table: "Selection")
        }
        return String(localized: "Couldn't save the change", table: "Mac")
    }

    /// A kept change completes a repeating task, which goes through the server, and the
    /// failure is one Retry can help with (a connection, a timeout).
    /// Not for one change that failed for want of a connection: its detail says so already.
    private var needsConnection: Bool {
        if case .needsConnection = failure.reason, failure.changeCount == 1 { return false }
        return failure.canRetry && failure.completesRepeatingTask(among: tasks)
    }

    private var detail: Text {
        switch failure.reason {
        case let .error(error):
            Text(verbatim: ErrorPresentation(error, locale: locale).title)
        case .conflict:
            Text("The task changed in the meantime.", tableName: "Mac")
        case let .unsupported(write):
            EncryptedSession.refusedOccurrence(in: failure, isEncrypted: isEncryptedSession)
                ?? unsupportedDetail(write)
        case let .needsConnection(error):
            if failure.changeCount > 1 {
                // Several changes, some of them stored: the line below names the repeating tasks.
                Text(verbatim: ErrorPresentation(error, locale: locale).title)
            } else {
                Text(
                    "Completing or skipping a repeating task needs a connection to your server. Nothing was changed.",
                    tableName: "Mac")
            }
        case .readOnly:
            Text("Your role in this shared project doesn't allow this change.", tableName: "Mac")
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

    /// Why this client did not make a change; the same texts as the iPhone's alert.
    private func unsupportedDetail(_ write: UnsupportedWrite) -> Text {
        switch write {
        case .seriesDateTaken:
            Text("That date already has an occurrence of this repeating task.", tableName: "Mac")
        case .recurringSeriesWithOpenOccurrences:
            Text(
                "This repeating task still has open occurrences. Change it in the OpenTodo web app.",
                tableName: "Mac")
        case .recurringCompletion where failure.refusedOccurrence == .undated:
            Text("This repeating task has no date. Complete it in the OpenTodo web app.", tableName: "Mac")
        case .recurringDueChange:
            Text("Remove the date of this repeating task in the OpenTodo web app.", tableName: "Mac")
        // Issue #159: the same texts as the iPhone's.
        case .readOnlyProject:
            Text("You can only view this project, so its tasks can't be changed.", tableName: "Teams")
        default:
            Text("This app can't make this change yet.", tableName: "Mac")
        }
    }

}

extension View {
    /// The result of a completion with its Undo, at the bottom of the window (issue #410):
    /// "Completed: Buy milk", "Completed 3 tasks" for several in a row, and a repeating
    /// task's occurrence with the next one, as on the iPhone. It goes after a few seconds
    /// and stays while VoiceOver is on (`UndoCoordinator.toast`). Other actions keep
    /// their name in Edit › Undo only. Without the Undo button (``UndoButtonPreference``) the
    /// text alone says what happened.
    /// - Parameter undo: Undoes the shown step: the same step as Edit › Undo and ⌘Z
    ///   (``MacUndoRegistrar/undo(_:)``).
    func macUndoStatus(_ coordinator: UndoCoordinator, undo: @escaping @MainActor (UndoToast) -> Void) -> some View {
        modifier(MacUndoStatusModifier(coordinator: coordinator, undo: undo))
    }
}

/// Implements `View.macUndoStatus(_:undo:)`. The status sits in the system's bottom bar
/// slot (`safeAreaBar`), like "Complete the parent too?", so rows scroll under it.
private struct MacUndoStatusModifier: ViewModifier {
    let coordinator: UndoCoordinator
    let undo: @MainActor (UndoToast) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @AppStorage(UndoButtonPreference.key) private var showsButton = UndoButtonPreference.defaultValue

    func body(content: Content) -> some View {
        let step = coordinator.toast.flatMap { $0.action.isCompletion ? $0 : nil }
        content
            .safeAreaBar(edge: .bottom) {
                if let step {
                    MacUndoStatus(step: step) { undo(step) }
                        // Reduce Motion: the status appears and goes without moving.
                        .transition(
                            reduceMotion
                                ? AnyTransition.identity
                                : AnyTransition.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .snappy, value: step)
            .onChange(of: voiceOverEnabled && showsButton, initial: true) { _, waits in
                // VoiceOver users need Undo to stay until they reach it.
                coordinator.autoDismissesToast = !waits
            }
    }
}

/// "Completed: Buy milk" with Undo. The text is the one VoiceOver hears when the task
/// is completed (``UndoActionText``), so it is not announced a second time.
private struct MacUndoStatus: View {
    let step: UndoToast
    let undo: @MainActor () -> Void

    @AppStorage(UndoButtonPreference.key) private var showsButton = UndoButtonPreference.defaultValue

    var body: some View {
        HStack(spacing: 12) {
            Label {
                Text(verbatim: UndoActionText.announcement(for: step.action))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The text is the element's label: combined, the Mac reports the label empty and
            // the text as its value. The symbol is decoration.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: UndoActionText.announcement(for: step.action)))
            .accessibilityIdentifier("undo-status-message")

            if showsButton {
                Button(action: undo) {
                    Text("Undo", tableName: "Mac")
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("undo-button")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undo-status")
    }
}

/// Placeholder rows for the first load (docs/design.md "Loading"): redacted task rows
/// with the anatomy and size of real rows (``TaskRowPlaceholder``, the iPhone's
/// placeholders), with the Mac row's spacing (``MacTaskRow``), so nothing moves when the
/// tasks arrive. Later updates never blank a list. VoiceOver hears "Loading" once.
struct MacLoadingList: View {
    var body: some View {
        List {
            ForEach(0..<8, id: \.self) { index in
                TaskRowPlaceholder(index)
                    .padding(.vertical, 4)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Loading", tableName: "Mac"))
        .accessibilityIdentifier("loading-list")
    }
}

/// No local copy and no server: says why, with the actions that can help: Retry, or
/// Sign in where the error needs a new sign-in (``UnavailableActions``, issue #126). Never
/// an empty list that looks like "nothing to do".
struct MacUnavailableView: View {
    let error: AppError
    let retry: @MainActor () async -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let presentation = ErrorPresentation(error, locale: locale)
        ContentUnavailableView {
            Label(presentation.title, systemImage: presentation.symbolName)
        } description: {
            if let message = presentation.message {
                Text(verbatim: message)
            }
        } actions: {
            UnavailableActions(error: error, retry: retry)
        }
        .accessibilityIdentifier("unavailable-view")
    }
}
#endif
