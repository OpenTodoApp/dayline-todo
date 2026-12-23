import OpenTodoFeatures
import SwiftUI
import UniformTypeIdentifiers

/// "Review Unsynced Changes" in the "Encrypted sync paused" banner: changes that hold back
/// encrypted sync and can only be discarded together (issue #81,
/// docs/blocked-upload-recovery.md). ``BlockedEditButton`` covers a single title or note.
///
/// Nothing about the changes shows before the user asks. Another retry, account, lock or the
/// background closes the review, and closing it changes nothing. While it is open, sync starts
/// nothing by itself (``BlockedReviewPresentation``).
struct BlockedGroupButton: View {
    let session: any PausedSyncSession
    /// How often the user tapped Try Again.
    let retries: Int
    @Environment(\.scenePhase) private var phase
    @Environment(\.locale) private var locale
    @State private var presentation = BlockedReviewPresentation<BlockedGroupReview>()

    var body: some View {
        VStack {
            if let failure = presentation.failure {
                Text(verbatim: BlockedGroupFailure(failure).message(locale: locale))
                    .accessibilityIdentifier("accountUnlock.groupFailure")
            }
            if let id = session.blockedGroupID {
                Text("These changes can’t be uploaded. They are still on this device.", tableName: "BlockedUploads")
                Button {
                    Task { announce(await presentation.open(id, from: source)) }
                } label: {
                    Text("Review Unsynced Changes", tableName: "BlockedUploads")
                        .pausedBannerHitArea()
                }
                .disabled(presentation.isBusy)
                .accessibilityIdentifier("accountUnlock.reviewGroup")
            }
        }
        .onChange(of: session.blockedGroupID) { _, id in presentation.offerChanged(to: id) }
        .onChange(of: retries) { presentation.clearFailure() }
        .onChange(of: phase) { _, phase in
            if phase == .background { presentation.close() }
        }
        .onDisappear { presentation.close() }
        .sheet(
            item: Binding(
                get: { presentation.review },
                set: { if $0 == nil { presentation.close() } })
        ) { group in
            BlockedGroupSheet(review: group) {
                Task { announce(await presentation.discard(group, from: source)) }
            }
        }
    }

    private var source: BlockedReviewPresentation<BlockedGroupReview>.Source {
        let session = session
        return .init(
            offered: { session.blockedGroupID },
            hold: { await session.holdAutomaticSync(reviewing: $0) },
            load: { await session.reviewBlockedGroup($0) },
            discard: { await session.discardBlockedGroup($0) })
    }

    private func announce(_ failure: BlockedReviewFailure?) {
        guard let failure else { return }
        AccessibilityNotification.Announcement(BlockedGroupFailure(failure).message(locale: locale)).post()
    }
}

private enum BlockedGroupFailure {
    case load, discard

    init(_ failure: BlockedReviewFailure) {
        switch failure {
        case .load: self = .load
        case .discard: self = .discard
        }
    }

    func message(locale: Locale) -> String {
        switch self {
        case .load:
            BlockedGroupText.string(
                LocalizedStringResource(
                    "The changes could not be loaded. Try syncing again.", table: "BlockedUploads"), locale)
        case .discard:
            BlockedGroupText.string(
                LocalizedStringResource(
                    "The changes could not be discarded. Try syncing again.", table: "BlockedUploads"), locale)
        }
    }
}

/// Every change of the group in full, and the one choice there is: discard all of it or
/// leave all of it queued. There is no way to send or approve anything from here.
struct BlockedGroupSheet: View {
    let review: BlockedGroupReview
    let discard: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var confirming = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    reason
                    Text(
                        "These changes belong together. Dayline can only discard them together.",
                        tableName: "BlockedUploads")
                    if review.isShared {
                        Text(
                            "Discarding only changes this device. It won’t remove anything already shared.",
                            tableName: "BlockedUploads")
                    }
                }
                ForEach(review.edits) { edit in
                    Section {
                        ForEach(edit.items) { item in
                            BlockedItemView(item: item)
                        }
                    } header: {
                        Text(verbatim: BlockedGroupText.heading(edit, locale))
                    }
                }
                Section {
                    BlockedReviewCopy(
                        identifier: "blockedGroup", text: { BlockedGroupText.plainText(review, locale) }
                    ) {
                        Text("Copy All Changes", tableName: "BlockedUploads")
                    }
                    Button(role: .destructive) {
                        confirming = true
                    } label: {
                        Text("Discard All Changes", tableName: "BlockedUploads")
                    }
                    .accessibilityIdentifier("blockedGroup.discard")
                    .confirmationDialog(
                        Text("Discard all changes in this review?", tableName: "BlockedUploads"),
                        isPresented: $confirming, titleVisibility: .visible
                    ) {
                        Button(role: .destructive) {
                            discard()
                        } label: {
                            Text("Discard All Changes", tableName: "BlockedUploads")
                        }
                        Button(role: .cancel) {
                        } label: {
                            Text("Cancel", tableName: "AccountUnlock")
                        }
                    } message: {
                        Text(
                            "This removes the changes from this device and can’t be undone. Copy anything you want to keep first.",
                            tableName: "BlockedUploads")
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Unsynced Changes", tableName: "BlockedUploads"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        Text("Cancel", tableName: "AccountUnlock")
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 480)
        #endif
    }

    @ViewBuilder private var reason: some View {
        switch review.reason {
        case .unsupported:
            Text("Encrypted sync can’t send at least one of these changes.", tableName: "BlockedUploads")
        case .tooLarge:
            Text("At least one of these changes is too large after encryption.", tableName: "BlockedUploads")
        case .sharingNotApproved:
            Text(
                "At least one of these changes is not approved for its shared project.",
                tableName: "BlockedUploads")
        }
    }
}

/// Both types of review copy the complete value, even while the preview is folded.
struct BlockedReviewCopy: View {
    let identifier: String
    let text: () -> String
    let label: () -> Text
    @Environment(\.locale) private var locale
    @State private var copied = false
    @State private var copyFailed = false

    var body: some View {
        Button {
            copy()
        } label: {
            if copied {
                Text("Copied", tableName: "Settings")
            } else {
                label()
            }
        }
        .accessibilityIdentifier("\(identifier).copy")
        if copyFailed {
            Text("Couldn’t copy the text. Try again.", tableName: "BlockedUploads")
                .accessibilityIdentifier("\(identifier).copyFailure")
        }
    }

    private func copy() {
        copied = BlockedGroupText.copyLocally(text())
        copyFailed = !copied
        let label =
            copied
            ? LocalizedStringResource("Copied", table: "Settings")
            : LocalizedStringResource("Couldn’t copy the text. Try again.", table: "BlockedUploads")
        let message = BlockedGroupText.string(label, locale)
        AccessibilityNotification.Announcement(message).post()
    }
}

private struct BlockedItemView: View {
    let item: BlockedGroupReview.Item
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: BlockedGroupText.heading(item, locale))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ForEach(item.changes) { change in
                BlockedChangeView(change: change, showsRestored: !item.isRemoved)
            }
            if item.isRemoved {
                // An earlier attempt may have arrived although its answer was lost.
                Text(
                    "Discarding removes this item from this device. If the server already received it, it stays there.",
                    tableName: "BlockedUploads"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if !item.details.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(item.details) { change in
                            BlockedChangeView(change: change, showsRestored: !item.isRemoved)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("More Fields", tableName: "BlockedUploads")
                }
            }
        }
        .privacySensitive()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Keep large values out of the initial layout until the user asks for the rest.
struct BlockedReviewText: View {
    let text: String
    @State private var showsAll = false

    var body: some View {
        let preview = BlockedEditReview.preview(of: text)
        Text(verbatim: showsAll ? text : preview)
        if !showsAll && preview != text {
            Button {
                showsAll = true
            } label: {
                Text("Show Full Text", tableName: "BlockedUploads")
            }
            .buttonStyle(.borderless)
        }
    }
}

private struct BlockedChangeView: View {
    let change: BlockedGroupReview.Change
    let showsRestored: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: BlockedGroupText.name(change.field, locale))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            BlockedReviewText(text: BlockedGroupText.value(change.value, locale))
            if showsRestored {
                Text(verbatim: BlockedGroupText.restored(change, locale))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// The words of a group review, as strings: "Copy All Changes" uses the same ones.
enum BlockedGroupText {
    static func string(_ resource: LocalizedStringResource, _ locale: Locale) -> String {
        var localized = resource
        localized.locale = locale
        return String(localized: localized)
    }

    static func heading(_ edit: BlockedGroupReview.Edit, _ locale: Locale) -> String {
        let number = string(LocalizedStringResource("Edit \(edit.id)", table: "BlockedUploads"), locale)
        return number + " · " + moment(edit.madeAt, locale)
    }

    static func heading(_ item: BlockedGroupReview.Item, _ locale: Locale) -> String {
        let kind = string(name(item.kind), locale)
        return item.name.map { kind + ": " + $0 } ?? kind
    }

    /// The value the field goes back to: it stays on this device, so an excerpt will do.
    static func restored(_ change: BlockedGroupReview.Change, _ locale: Locale) -> String {
        let text = value(change.restored, locale)
        let excerpt = text.prefix(160)
        let shown = String(excerpt) + (excerpt.endIndex == text.endIndex ? "" : "…")
        return string(LocalizedStringResource("After discarding: \(shown)", table: "BlockedUploads"), locale)
    }

    static func value(_ value: BlockedGroupReview.Value, _ locale: Locale) -> String {
        switch value {
        case .none: string(LocalizedStringResource("None", table: "TaskDetail"), locale)
        case .text(let text): text
        case .priority(let level):
            // 4 is the server's "no priority" (`TaskItem.defaultPriority`).
            level == 4
                ? string(LocalizedStringResource("No Priority", table: "TaskDetail"), locale)
                : string(LocalizedStringResource("Priority \(level)", table: "TaskDetail"), locale)
        case .moment(let date): moment(date, locale)
        case .flag(let isOn):
            isOn
                ? string(LocalizedStringResource("Yes", table: "BlockedUploads"), locale)
                : string(LocalizedStringResource("No", table: "BlockedUploads"), locale)
        case .encrypted: string(LocalizedStringResource("Encrypted", table: "TaskDetail"), locale)
        }
    }

    static func name(_ field: BlockedGroupReview.Field, _ locale: Locale) -> String {
        let name: LocalizedStringResource
        switch field {
        case .title: name = LocalizedStringResource("Title")
        case .notes: name = LocalizedStringResource("Notes")
        case .name: name = LocalizedStringResource("Name", table: "Structure")
        case .text: name = LocalizedStringResource("Text", table: "SubtaskSuggestions")
        case .date: name = LocalizedStringResource("Date", table: "TaskDetail")
        case .deadline: name = LocalizedStringResource("Deadline", table: "TaskDetail")
        case .start: name = LocalizedStringResource("Start", table: "BlockedUploads")
        case .evening: name = LocalizedStringResource("This Evening", table: "TaskDetail")
        case .dayPart: name = LocalizedStringResource("Time of Day", table: "BlockedUploads")
        case .sector: name = LocalizedStringResource("Period", table: "Reporting")
        case .priority: name = LocalizedStringResource("Priority", table: "TaskDetail")
        case .labels: name = LocalizedStringResource("Labels", table: "TaskDetail")
        case .project: name = LocalizedStringResource("Project", table: "TaskDetail")
        case .section: name = LocalizedStringResource("Section", table: "TaskDetail")
        case .parent: name = LocalizedStringResource("Parent Task", table: "BlockedUploads")
        case .location: name = LocalizedStringResource("Location", table: "TaskDetail")
        case .workspace: name = LocalizedStringResource("Workspace", table: "Workspaces")
        case .assignee: name = LocalizedStringResource("Assignee", table: "Teams")
        case .completed: name = LocalizedStringResource("Completed", table: "Reporting")
        case .deleted: name = LocalizedStringResource("Deleted", table: "Reporting")
        case .created: name = LocalizedStringResource("Created", table: "BlockedUploads")
        case .position: name = LocalizedStringResource("Position", table: "BlockedUploads")
        case .color: name = LocalizedStringResource("Colour", table: "Structure")
        case .archived: name = LocalizedStringResource("Archived", table: "Projects")
        case .reminderTime: name = LocalizedStringResource("Reminder Time", table: "BlockedUploads")
        case .minutesBefore: name = LocalizedStringResource("Minutes Before", table: "BlockedUploads")
        // The protocol's own name: nothing is left out for want of a word.
        case .other(let field): return field
        }
        return string(name, locale)
    }

    private static func name(_ kind: BlockedGroupReview.Kind) -> LocalizedStringResource {
        switch kind {
        case .task: LocalizedStringResource("Task")
        case .project: LocalizedStringResource("Project", table: "TaskDetail")
        case .section: LocalizedStringResource("Section", table: "TaskDetail")
        case .label: LocalizedStringResource("Label", table: "Projects")
        case .place: LocalizedStringResource("Location", table: "TaskDetail")
        case .reminder: LocalizedStringResource("Reminder", table: "TaskDetail")
        case .comment: LocalizedStringResource("Comment", table: "BlockedUploads")
        case .setting: LocalizedStringResource("Setting", table: "BlockedUploads")
        case .other: LocalizedStringResource("Other Item", table: "BlockedUploads")
        }
    }

    private static func moment(_ date: Date, _ locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))
    }

    /// The whole group as text, so that its content outlives the discard. Unlike the review it
    /// lists every field of an item in one place.
    static func plainText(_ review: BlockedGroupReview, _ locale: Locale) -> String {
        review.edits.map { edit in
            let items = edit.items.map { item in
                let lines = (item.changes + item.details).map { change in
                    name(change.field, locale) + ": " + value(change.value, locale)
                }
                return ([heading(item, locale)] + lines).joined(separator: "\n")
            }
            return ([heading(edit, locale)] + items).joined(separator: "\n\n")
        }.joined(separator: "\n\n\n")
    }

    /// Copies private text without handing it to Universal Clipboard: what the user copies
    /// from an encrypted account stays on this device until they paste it.
    static func copyLocally(_ text: String) -> Bool {
        #if os(iOS)
        let board = UIPasteboard.general
        return checkedCopy(
            changeCount: { board.changeCount }, hasText: { board.hasStrings },
            write: {
                board.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
            })
        #elseif os(macOS)
        NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        return NSPasteboard.general.setString(text, forType: .string)
        #endif
    }

    #if os(iOS)
    /// UIKit gives no write result. Check that the pasteboard changed and now has
    /// text without reading back anything copied in another app.
    static func checkedCopy(changeCount: () -> Int, hasText: () -> Bool, write: () -> Void) -> Bool {
        let before = changeCount()
        write()
        return changeCount() != before && hasText()
    }
    #endif
}
