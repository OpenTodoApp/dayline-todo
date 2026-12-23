import Accessibility
import OpenTodoDesignSystem
import OpenTodoFeatures
#if DEBUG
import OpenTodoRepository
#endif
import SwiftUI

/// Under the notes of the iPhone task detail and the Mac inspector (issue #27): what
/// happened to a note draft that could not simply be saved.
///
/// - The stored note changed while the user was editing it, as when another device saved
///   a revision (``TaskDetailModel/noteConflict``): the notice says so, the draft stays in
///   the notes field unsaved, and **Compare Versions…** opens both versions
///   (``NoteDraftConflictSheet``). Neither replaces the other until the user chooses.
/// - The note became read-only while the user was typing
///   (``TaskDetailModel/unsavedNoteDraft``): the typed text is shown with **Copy Draft**
///   and **Discard Draft**; the note itself stays as it is stored.
///
/// The screens show it only while the model has one of the two. The state is the task
/// detail's model's, so it belongs to one task of one account and goes with them.
///
/// The words come from ``NoteDraftConflictPresentation`` and
/// ``UnsavedNoteDraftPresentation`` (tested on Linux in English and German); the user's
/// text is shown verbatim.
struct NoteDraftNotice: View {
    let model: TaskDetailModel
    /// Opens both versions of a changed note.
    let onCompare: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.taskEditDrafts) private var taskEditDrafts

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let conflict = model.noteConflict {
                let text = NoteDraftConflictPresentation(
                    draft: conflict.draft, storedNotes: conflict.storedNotes, locale: locale)
                VStack(alignment: .leading, spacing: 8) {
                    NoteDraftNoticeWords(title: text.noticeTitle, detail: text.noticeDetail)
                        .accessibilityIdentifier("note-draft-conflict")
                    Button(action: onCompare) {
                        Text(verbatim: text.compareTitle)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("note-draft-compare")
                }
            }
            if let draft = model.unsavedNoteDraft {
                let text = UnsavedNoteDraftPresentation(draft: draft, locale: locale)
                VStack(alignment: .leading, spacing: 8) {
                    NoteDraftNoticeWords(title: text.title, detail: text.detail)
                        .accessibilityIdentifier("note-draft-unsaved")
                    Text(verbatim: text.draft)
                        .foregroundStyle(.secondaryText)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("note-draft-unsaved-text")
                    NoteDraftCopyButton(
                        title: text.copyTitle, copiedText: text.copiedText, text: text.draft,
                        identifier: "note-draft-unsaved-copy")
                    Button(role: .destructive) {
                        model.discardUnsavedNoteDraft()
                    } label: {
                        Text(verbatim: text.discardTitle)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("note-draft-unsaved-discard")
                }
            }
            Group {
                // Not written to the device in the clear: an encrypted note, or any draft of
                // a restricted session (issue #81, `TaskEditDraftStore.sessionOnly()`).
                if model.task?.areNotesEncrypted == true || taskEditDrafts?.isSessionOnly == true {
                    Text(
                        "This draft is only available in this window. Copy it before closing the window or quitting the app.",
                        tableName: "SignIn")
                } else {
                    Text(
                        "This draft is kept on this device until you decide. Signing out deletes it.",
                        tableName: "SignIn")
                }
            }
            .foregroundStyle(.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .typesettingLanguage(locale.language)
    }
}

/// A notice's words beside the attention symbol, read as one by VoiceOver.
private struct NoteDraftNoticeWords: View {
    let title: String
    let detail: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                Text(verbatim: detail)
                    .foregroundStyle(.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(StatusTint(.attention))
        }
        .accessibilityElement(children: .combine)
    }
}

/// An edit that was saved locally and later superseded by a web document.
/// Unlike unsaved typing this copy survives closing the window.
struct OfflineNoteNotice: View {
    let model: TaskDetailModel
    let note: TaskDetailModel.OfflineNote
    @Environment(\.locale) private var locale

    var body: some View {
        let text = UnsavedNoteDraftPresentation(draft: note.text, locale: locale)
        VStack(alignment: .leading, spacing: 8) {
            NoteDraftNoticeWords(
                title: String(localized: "Your offline note is still on this device.", table: "SignIn", locale: locale),
                detail: String(
                    localized:
                        "The web app converted this note to a document. Copy your draft before moving the task or signing out.",
                    table: "SignIn", locale: locale))
            Text(verbatim: note.text)
                .foregroundStyle(.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("offline-note-text")
            NoteDraftCopyButton(
                title: text.copyTitle, copiedText: text.copiedText, text: note.text, identifier: "offline-note-copy")
            if model.discardOfflineNoteFailed {
                let message = String(
                    localized: "The draft could not be discarded. Try again.", table: "SignIn", locale: locale)
                Text(verbatim: message)
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear { AccessibilityNotification.Announcement(message).post() }
            }
            Button(role: .destructive) {
                Task { await model.discardOfflineNote(note) }
            } label: {
                Text(verbatim: text.discardTitle)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("offline-note-discard")
        }
        .id(note.id)
    }
}

/// Copies one version's text to the clipboard and says "Copied" for a moment.
private struct NoteDraftCopyButton: View {
    let title: String
    let copiedText: String
    /// What is copied: the text as typed.
    let text: String
    let identifier: String

    @State private var copied = false

    var body: some View {
        Button {
            Task { await copy() }
        } label: {
            Label {
                Text(verbatim: copied ? copiedText : title)
            } icon: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(identifier)
    }

    private func copy() async {
        SettingsPasteboard.copy(text)
        copied = true
        AccessibilityNotification.Announcement(copiedText).post()
        try? await Task.sleep(for: TransientUIDuration.acknowledgementForLaunch)
        copied = false
    }
}

/// Both versions of a note that changed while the user was editing it (issue #27), as
/// raw text, each with a Copy action, and the choice between them: **Keep My Draft**
/// saves the draft in place of the saved version (Undo brings that one back), **Keep
/// Saved Version** drops the draft. Cancel keeps both: the notice stays and nothing is
/// saved.
struct NoteDraftConflictSheet: View {
    let presentation: NoteDraftConflictPresentation
    let onKeep: @MainActor (NoteDraftVersion) async -> Void
    let onCancel: () -> Void

    @Environment(\.locale) private var locale
    @State private var isKeeping = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(verbatim: presentation.explanation)
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }

                version(presentation.draft, name: "draft")
                version(presentation.stored, name: "stored")

                Section {
                    Button {
                        keep(.draft)
                    } label: {
                        Text(verbatim: presentation.keepDraftTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isKeeping)
                    .accessibilityIdentifier("note-draft-keep-draft")
                } footer: {
                    Text(verbatim: presentation.keepDraftFooter)
                }

                Section {
                    Button(role: .destructive) {
                        keep(.stored)
                    } label: {
                        Text(verbatim: presentation.keepStoredTitle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .disabled(isKeeping)
                    .accessibilityIdentifier("note-draft-keep-stored")
                } footer: {
                    Text(verbatim: presentation.keepStoredFooter)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(Text(verbatim: presentation.title))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: onCancel) {
                        Text(verbatim: presentation.cancelTitle)
                    }
                    .accessibilityIdentifier("note-draft-cancel")
                }
            }
        }
        .typesettingLanguage(locale.language)
        #if os(iOS)
        // Full height: the two versions are what the sheet is for.
        .presentationDetents([.large])
        #else
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    /// One version under its heading: the text as typed, selectable, and its Copy action.
    private func version(_ version: NoteDraftConflictPresentation.Version, name: String) -> some View {
        Section {
            Text(verbatim: version.text)
                .foregroundStyle(version.isEmpty ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("note-draft-\(name)-text")
            if !version.isEmpty {
                NoteDraftCopyButton(
                    title: version.copyTitle, copiedText: presentation.copiedText, text: version.text,
                    identifier: "note-draft-\(name)-copy")
            }
        } header: {
            Text(verbatim: version.title)
        }
    }

    private func keep(_ version: NoteDraftVersion) {
        isKeeping = true
        Task {
            await onKeep(version)
            isKeeping = false
        }
    }
}

extension View {
    /// Presents ``NoteDraftConflictSheet`` for `model`'s ``TaskDetailModel/noteConflict``
    /// while `isPresented`: the Mac inspector, opened by "Compare Versions…". On iPhone and
    /// iPad the window presents it with the detail's other sheets, so it outlasts a change
    /// of layout.
    func noteDraftConflictSheet(_ model: TaskDetailModel, isPresented: Binding<Bool>) -> some View {
        modifier(NoteDraftConflictSheetModifier(model: model, isPresented: isPresented))
    }
}

private struct NoteDraftConflictSheetModifier: ViewModifier {
    let model: TaskDetailModel
    @Binding var isPresented: Bool

    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content
            .sheet(
                isPresented: Binding(
                    get: { isPresented && model.noteConflict != nil },
                    set: { isPresented = $0 })
            ) {
                if let conflict = model.noteConflict {
                    NoteDraftConflictSheet(
                        presentation: NoteDraftConflictPresentation(
                            draft: conflict.draft, storedNotes: conflict.storedNotes, locale: locale),
                        // The choice is for the versions shown: after another change the
                        // model keeps both and the sheet shows the new ones.
                        onKeep: { version in await model.resolveNoteConflict(conflict, keeping: version) },
                        onCancel: { isPresented = false })
                }
            }
            // Nothing left to choose (settled, the versions agree again, or the task is
            // gone): a later change must not reopen the sheet on its own.
            .onChange(of: model.noteConflict == nil) { _, isSettled in
                if isSettled { isPresented = false }
            }
    }
}

#if DEBUG
extension View {
    /// A remote edit arriving while the fixture detail holds an unsaved draft (#27).
    @MainActor
    func fixtureNoteConflict(_ model: TaskDetailModel, lists: TaskLists) -> some View {
        task(id: model.phase) {
            guard ProcessInfo.processInfo.arguments.contains("--fixture-note-conflict"),
                let repository = (lists.repository as? WorkspaceScopedRepository)?.base as? FixtureRepository,
                model.phase == .loaded, var task = model.task, task.notes != "Water after sunset"
            else { return }
            await repository.setOffline(true)
            model.notesDraft = "Water the plants"
            await model.commitNotes()
            guard await repository.pendingCommands().count == 1, model.task?.notes == "Water the plants" else {
                await repository.setOffline(false)
                return
            }
            model.notesDraft = "Water before breakfast"
            await repository.setOffline(false)
            guard await repository.pendingCommands().isEmpty, model.noteConflict == nil else { return }
            task.notes = "Water after sunset"
            await repository.receiveRevision(task)
        }
    }
}
#endif
