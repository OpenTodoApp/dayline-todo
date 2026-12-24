import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Add to Note (issue #321): text that goes at the end of a note that became a document in
/// the OpenTodo web app, which Dayline shows read-only. The text is queued like any change
/// (one `appends.<id>` op, docs/server-contract.md "Add to note"), offline too, and the web
/// app adds it to the note the next time it opens it.
struct AddToNoteSheet: View {
    let model: NoteAppendsModel

    @State private var text = ""
    @State private var failure: StructureFailure?
    @State private var isSaving = false
    @FocusState private var isFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.sheetFocusesField) private var focusesField

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $text, prompt: Text("Text to add", tableName: "Structure").foregroundColor(.readablePrompt), axis: .vertical) {
                        Text("Text to add", tableName: "Structure")
                    }
                    .lineLimit(4...)
                    .focused($isFocused)
                    .accessibilityIdentifier("add-to-note-text")
                } footer: {
                    Text(
                        "It goes at the end of the note. The note itself is edited in the OpenTodo web app.",
                        tableName: "Structure")
                }
                if let failure {
                    Section {
                        Label {
                            Text(verbatim: StructureText.failure(failure, isAboutNote: true))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(StatusTint(.attention))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text("Add to Note", tableName: "Structure"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        barButtonLabel(Text("Cancel", tableName: "Structure"), systemImage: "xmark")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Add", tableName: "Structure"), action: add)
                    .disabled(isSaving || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("add-to-note-confirm")
                }
            }
        }
        #if os(macOS)
            .frame(minWidth: 400, minHeight: 280)
        #endif
        .onAppear { if focusesField { isFocused = true } }
        .task { await model.open() }
    }

    private func add() {
        isSaving = true
        Task {
            let failure = await model.add(text)
            isSaving = false
            if let failure {
                self.failure = failure
                ActionAnnouncement.failure(StructureText.failure(failure, isAboutNote: true)).post()
            } else {
                dismiss()
            }
        }
    }
}

/// Under a note that is a document: the text added to it that the web app has not taken
/// in yet, each part as plain text (as plain-text readers show pending appends, upstream
/// docs/sync.md v1.15.0, "Mergeable documents" rule 5), and the Add to Note button.
struct NoteAppendsView: View {
    let appends: [NoteAppend]
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(appends) { append in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: append.text)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if append.isPending {
                        Text("Not synced yet", tableName: "Structure")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Button(action: onAdd) {
                Label {
                    Text("Add to Note…", tableName: "Structure")
                } icon: {
                    Image(systemName: "text.append")
                }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("task-add-to-note")
        }
    }
}
