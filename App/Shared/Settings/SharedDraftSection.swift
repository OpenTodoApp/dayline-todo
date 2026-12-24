import Accessibility
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A sealed share that couldn't be imported is counted but never opened here.
/// Ordinary drafts from earlier builds can be shortened before saving. A share whose workspace is
/// gone gets another Inbox of its account here (issue #60). What an encrypted account's extensions
/// saved before it was encrypted is decided here too, while the account is unlocked (issue #81).
/// Tasks from Siri and Shortcuts wait in the same queue, and nothing in it tells them from a share.
/// So the texts name no source, except for sealed shares, which only the share sheet makes.
struct SharedDraftSection: View {
    /// Says why something still waits. A test listens here.
    var announce: @MainActor (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    var body: some View {
        let review = AppExtensionLink.shared.shareReview
        if review.sealedIssueCount > 0 {
            Section {
                LabeledContent {
                    Text(review.sealedIssueCount, format: .number)
                } label: {
                    Text("Tasks not added from the share sheet", tableName: "Settings")
                }
                .accessibilityIdentifier("settings-share-intake-failed")
            } footer: {
                Text(
                    "Check the Inbox and share any missing tasks again. Signing out deletes the waiting copies on this device.",
                    tableName: "Settings")
            }
        }
        if let editor = review.editor {
            SharedDraftEditor(editor: editor, waiting: review.earlierShareCount, announce: announce)
                .id(editor.command.id)
        }
        if !review.earlierWidgetChanges.isEmpty {
            EarlierWidgetChangeList(changes: review.earlierWidgetChanges, announce: announce)
        }
    }
}

/// What the footer says after a refusal. VoiceOver stays on the button, away from the footer, so the
/// window the user decided in announces the same text once.
private let discardFailure = LocalizedStringResource(
    "Couldn’t discard this. It’s still waiting on this device.", table: "Settings")

extension ShareReview.Editor {
    /// Why the last attempt to save left the share waiting. It never contains anything of the share.
    var saveFailure: LocalizedStringResource? {
        if failed {
            return LocalizedStringResource(
                "Couldn’t update the waiting task. Copy your edits before leaving.", table: "Settings")
        }
        switch earlierResult {
        case .kept:
            return LocalizedStringResource(
                "Couldn’t add the task. It’s still waiting on this device. Sync, then try again.", table: "Settings")
        case .changesNotSaved:
            return LocalizedStringResource(
                "This task was already added, so your changes weren’t saved. Edit the task itself, then discard this copy.",
                table: "Settings")
        case .deletedSince:
            return LocalizedStringResource(
                "This task was already added and has since been deleted. It stays deleted, and this text wasn’t saved. To keep the text, create a new task, then discard this copy.",
                table: "Settings")
        case .added, .alreadyAdded, nil: return nil
        }
    }
}

extension View {
    /// VoiceOver's name for a filled field on iPhone and iPad, where the label only shows while the
    /// field is empty. The Mac's form keeps the label beside the field and names it itself.
    @ViewBuilder fileprivate func fieldName(_ name: Text) -> some View {
        #if os(iOS)
        accessibilityLabel(name)
        #else
        self
        #endif
    }
}

private struct SharedDraftEditor: View {
    @Bindable var editor: ShareReview.Editor
    /// How many shares from before the encryption wait, this one included.
    let waiting: Int
    let announce: @MainActor (String) -> Void
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var copied = false
    @State private var confirmsDiscard = false
    @State private var discardFailed = false

    var body: some View {
        let draft = editor.draft
        // At the largest text sizes an ordinary title takes more than four lines, and what is
        // past the limit is hidden without a hint.
        let largeText = textSize.isAccessibilitySize
        Section {
            if editor.isEarlier {
                Text(
                    "Saved before this account was encrypted. Add it to your tasks or discard it.",
                    tableName: "Settings")
                if waiting > 1 {
                    LabeledContent {
                        Text(waiting, format: .number)
                    } label: {
                        Text("Tasks waiting", tableName: "Settings")
                    }
                }
            }
            if editor.places.isEmpty {
                if !editor.isEarlier {
                    Text(
                        "This task is waiting on this device. Edit it to fit before saving.",
                        tableName: "Settings")
                }
            } else {
                Text("Workspace no longer available", tableName: "Servers")
            }
            TextField(text: $editor.title, axis: .vertical) {
                Text("Task title", tableName: "Settings")
            }
            .lineLimit(1...(largeText ? 8 : 4))
            .fieldName(Text("Task title", tableName: "Settings"))
            TextField(text: $editor.notes, axis: .vertical) {
                Text("Task notes", tableName: "Settings")
            }
            .lineLimit(2...(largeText ? 8 : 6))
            .fieldName(Text("Task notes", tableName: "Settings"))
            ForEach(draft.fieldsTooLongToSync, id: \.self) { field in
                switch field {
                case .title: Text("The title is too long to sync.", tableName: "Settings")
                case .notes: Text("The notes are too long to sync.", tableName: "Settings")
                }
            }
            if let due = editor.command.due { WaitingDueRow(due: due) }
            if !editor.places.isEmpty {
                Picker(selection: $editor.place) {
                    ForEach(editor.places) { place in
                        (place.workspace.map { WorkspaceText.name(of: $0) } ?? Text("Inbox", tableName: "Servers"))
                            .tag(Optional(place.id))
                    }
                } label: {
                    Text("Choose Destination", tableName: "Servers")
                }
                .pickerStyle(.inline)
                .accessibilityIdentifier("settings-share-destination")
            }
            // An encrypted account's text does not leave the app from here.
            if !editor.isEarlier { copyButton }
            Button {
                resolve {
                    let link = AppExtensionLink.shared
                    if editor.isEarlier {
                        editor.earlierResult = nil
                        editor.earlierResult = await link.addEarlierShare(
                            editor.command, with: draft, destination: editor.place)
                    } else {
                        let isRevised = await link.reviseShare(
                            editor.command, with: draft, destination: editor.place)
                        editor.failed = !isRevised
                    }
                    return editor.saveFailure
                }
            } label: {
                Text("Save to Inbox", tableName: "Settings")
            }
            .disabled(!draft.canSave || editor.needsPlace)
            .accessibilityIdentifier("settings-share-save")
            if editor.isEarlier { discardButton }
        } header: {
            Text("Review Waiting Task", tableName: "Settings")
        } footer: {
            if let failure = discardFailed ? discardFailure : editor.saveFailure { Text(failure) }
        }
        .disabled(editor.saving)
    }

    private var copyButton: some View {
        Button {
            SettingsPasteboard.copy(editor.notes.isEmpty ? editor.title : editor.title + "\n\n" + editor.notes)
            copied = true
            AccessibilityNotification.Announcement(String(localized: "Copied", table: "Settings")).post()
        } label: {
            if copied {
                Text("Copied", tableName: "Settings")
            } else {
                Text("Copy Text", tableName: "Settings")
            }
        }
        .onChange(of: editor.title) { copied = false }
        .onChange(of: editor.notes) { copied = false }
    }

    private var discardButton: some View {
        Button(role: .destructive) {
            confirmsDiscard = true
        } label: {
            Text("Discard…", tableName: "Settings")
        }
        .accessibilityIdentifier("settings-share-discard")
        .confirmationDialog(
            Text("Discard this waiting task?", tableName: "Settings"), isPresented: $confirmsDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                resolve {
                    let isGone = await AppExtensionLink.shared.discardEarlierSaves([editor.command])
                    discardFailed = !isGone
                    return isGone ? nil : discardFailure
                }
            } label: {
                Text("Discard", tableName: "Settings")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", tableName: "Servers")
            }
        } message: {
            if editor.earlierResult?.needsAttention == true {
                Text("Only this waiting copy is deleted. Your tasks stay as they are.", tableName: "Settings")
            } else {
                Text("It will be deleted from this device and can’t be restored.", tableName: "Settings")
            }
        }
    }

    /// One decision at a time, in every window that shows this share.
    /// - Parameter action: returns why the share still waits.
    private func resolve(_ action: @escaping @MainActor () async -> LocalizedStringResource?) {
        guard !editor.saving else { return }
        editor.saving = true
        editor.failed = false
        discardFailed = false
        Task {
            let failure = await action()
            editor.saving = false
            // After a lock or a switch, or once another share is shown, there is no footer to read.
            guard let failure, AppExtensionLink.shared.shareReview.editor === editor else { return }
            announce(String(localized: failure))
        }
    }
}

/// The due date the task is saved with, for reading only. It stands as on every other task, with the
/// time in the user's zone and the original one beside it.
private struct WaitingDueRow: View {
    let due: Due

    @Environment(\.calendar) private var calendar
    @Environment(\.locale) private var locale
    /// The Mac's Settings window has the account's day start only from here.
    @Environment(\.repository) private var repository

    var body: some View {
        MinuteTimeline { now in
            // A past date is named as on a completed task: "Overdue for 3 days" would hide the
            // date and the time that are saved.
            let presentation = DuePresentation(
                due: due, now: now, calendar: calendar, locale: locale, isCompleted: true,
                dayStartMinutes: repository.dayStartMinutes)
            LabeledContent {
                Text(verbatim: presentation.displayText).foregroundStyle(.secondaryText)
            } label: {
                Text("Due Date", tableName: "QuickAdd")
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("settings-share-due")
        }
    }
}

/// What was tapped in the widget before the account was encrypted. The tasks may have changed since,
/// so nothing here applies a tap: the user looks at the tasks and clears the list.
private struct EarlierWidgetChangeList: View {
    let changes: [EarlierWidgetChange]
    let announce: @MainActor (String) -> Void
    /// The entries the question is about; one that turns up later is not deleted with them.
    @State private var asked: [EarlierWidgetChange] = []
    @State private var confirmsDiscard = false
    @State private var isDiscarding = false
    @State private var failed = false

    var body: some View {
        Section {
            ForEach(changes) { EarlierWidgetChangeRow(change: $0) }
            Button(role: .destructive) {
                asked = changes
                confirmsDiscard = true
            } label: {
                Text("Discard…", tableName: "Settings")
            }
            .accessibilityIdentifier("settings-widget-changes-discard")
            .confirmationDialog(
                Text("Discard these widget changes?", tableName: "Settings"), isPresented: $confirmsDiscard,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    guard !isDiscarding else { return }
                    isDiscarding = true
                    let entries = asked
                    Task {
                        let link = AppExtensionLink.shared
                        let areGone = await link.discardEarlierSaves(entries.map(\.command))
                        failed = !areGone
                        isDiscarding = false
                        // A lock or a switch has cleared the list, or shows another account's.
                        let listed = Set(link.shareReview.earlierWidgetChanges.map(\.id))
                        guard !areGone, entries.contains(where: { listed.contains($0.id) }) else { return }
                        announce(String(localized: discardFailure))
                    }
                } label: {
                    Text("Discard", tableName: "Settings")
                }
                Button(role: .cancel) {
                } label: {
                    Text("Cancel", tableName: "Servers")
                }
            } message: {
                Text("This only clears the list. Your tasks stay as they are.", tableName: "Settings")
            }
        } header: {
            Text("Widget Changes Not Applied", tableName: "Settings")
        } footer: {
            if failed {
                Text(discardFailure)
            } else {
                Text(
                    "Tapped in the widget before this account was encrypted. Dayline won’t apply these changes. Check the tasks, change them yourself if needed, then discard the list.",
                    tableName: "Settings")
            }
        }
        .disabled(isDiscarding)
    }
}

private struct EarlierWidgetChangeRow: View {
    let change: EarlierWidgetChange

    var body: some View {
        let date = change.command.issuedAt.formatted(date: .abbreviated, time: .shortened)
        VStack(alignment: .leading) {
            switch change.task {
            case let .open(title), let .completed(title): Text(verbatim: title)
            case .missing: Text("Task isn’t on this device", tableName: "Settings")
            }
            Group {
                if change.completes {
                    Text("Completed in the widget: \(date)", tableName: "Settings")
                } else {
                    Text("Reopened in the widget: \(date)", tableName: "Settings")
                }
                switch change.task {
                case .open: Text("The task is open now.", tableName: "Settings")
                case .completed: Text("The task is completed now.", tableName: "Settings")
                case .missing: EmptyView()
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }
}
