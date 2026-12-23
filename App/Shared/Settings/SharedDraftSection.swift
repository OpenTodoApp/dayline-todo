import Accessibility
import OpenTodoExtensionBridge
import OpenTodoFeatures
import SwiftUI

/// A sealed share that couldn't be imported is counted but never opened here.
/// Ordinary drafts from earlier builds can be shortened before saving. A share whose workspace is
/// gone gets another Inbox of its account here (issue #60).
struct SharedDraftSection: View {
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
        } else if let editor = review.editor {
            SharedDraftEditor(editor: editor).id(editor.command.id)
        }
    }
}

private struct SharedDraftEditor: View {
    @Bindable var editor: ShareReview.Editor
    @State private var copied = false

    var body: some View {
        let draft = SharedTaskDraft(title: editor.title, notes: editor.notes)
        Section {
            if editor.places.isEmpty {
                Text(
                    "This shared task is waiting on this device. Edit it to fit before saving.", tableName: "Settings")
            } else {
                Text("Workspace no longer available", tableName: "Servers")
            }
            TextField(text: $editor.title, axis: .vertical) {
                Text("Task title", tableName: "Settings")
            }
            .lineLimit(1...4)
            TextField(text: $editor.notes, axis: .vertical) {
                Text("Task notes", tableName: "Settings")
            }
            .lineLimit(2...6)
            ForEach(draft.fieldsTooLongToSync, id: \.self) { field in
                switch field {
                case .title: Text("The title is too long to sync.", tableName: "Settings")
                case .notes: Text("The notes are too long to sync.", tableName: "Settings")
                }
            }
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
            Button {
                guard !editor.saving else { return }
                editor.saving = true
                Task {
                    editor.failed =
                        !(await AppExtensionLink.shared.reviseShare(
                            editor.command, with: draft, destination: editor.place))
                    editor.saving = false
                }
            } label: {
                Text("Save to Inbox", tableName: "Settings")
            }
            .disabled(!draft.canSave || editor.needsPlace)
        } header: {
            Text("Review Shared Task", tableName: "Settings")
        } footer: {
            if editor.failed {
                Text("Couldn’t update the shared task. Copy your edits before leaving.", tableName: "Settings")
            }
        }
        .disabled(editor.saving)
    }
}
