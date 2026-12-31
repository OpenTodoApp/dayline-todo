import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// The notes and the title in the task detail: formatted when reading, raw when typing
/// (issue #391), and never an end-to-end encrypted value (issue #401).
@Suite("Task detail notes")
@MainActor
struct TaskDetailNotesTests {
    init() async { await rushIsOver() }

    nonisolated static let now = Fixtures.referenceDate
    nonisolated static let cipherTitle = "enc:v1:dGl0bGUtY2lwaGVydGV4dA"
    nonisolated static let cipherNotes = "enc:v1:bm90ZXMtY2lwaGVydGV4dA"
    nonisolated static let project = Project(id: "writable", name: "Synthetic project")

    /// A writable project with a plain task, one whose title and note are encrypted, one
    /// with only an encrypted note, and one whose note is a document.
    private func makeRepository() -> FixtureRepository {
        let tasks = [
            TaskItem(id: "plain", title: "Plain", notes: "# Heading\n\n- **bold** item", projectID: Self.project.id, createdAt: Self.now),
            TaskItem(
                id: "sealed", title: Self.cipherTitle, notes: Self.cipherNotes, projectID: Self.project.id,
                createdAt: Self.now, position: 2),
            TaskItem(
                id: "sealed-note", title: "Readable title", notes: Self.cipherNotes, projectID: Self.project.id,
                createdAt: Self.now, position: 3),
            TaskItem(
                id: "document", title: "Document", notes: "A **document** note", projectID: Self.project.id,
                createdAt: Self.now, position: 4, serverFacts: TaskServerFacts(hasNoteDocument: true)),
        ]
        return FixtureRepository(
            projects: [Self.project], tasks: tasks, calendar: Fixtures.referenceCalendar, now: { Self.now })
    }

    private func open(_ id: TaskID, _ repository: FixtureRepository) async -> (TaskDetailModel, [Task<Void, Never>]) {
        let (lists, run) = makeLists(repository)
        let model = lists.detailModel(id)
        let modelRun = Task { await model.run() }
        _ = await eventually { model.phase == .loaded }
        return (model, [run, modelRun])
    }

    // MARK: Issue #401

    @Test("Encrypted title and note: placeholders, empty drafts, no ciphertext anywhere the fields read")
    func encryptedPresentation() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("sealed", repository)
        defer { for run in runs { run.cancel() } }
        let task = try #require(detail.task)
        #expect(!detail.isReadOnly, "The project is writable; only the encrypted fields are closed")

        // What the title field and the notes field are bound to.
        #expect(detail.titleDraft == "")
        #expect(detail.notesDraft == "")
        #expect(task.editableTitle == "")
        #expect(task.editableNotes == "")
        #expect(!task.canEditTitle)
        #expect(!task.canEditNotes)

        // What the screens show in their place.
        let mode = TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: false, isReadOnly: false)
        #expect(mode == .encrypted)
        // Not even a tap opens an editor.
        #expect(TaskDetailNotesMode(task: task, draft: "", isEditing: true, isReadOnly: false) == .encrypted)
        for locale in [Locale(identifier: "en"), Locale(identifier: "de")] {
            for placeholder in EncryptedValuePlaceholder.allCases {
                let text = placeholder.text(locale: locale)
                #expect(!text.isEmpty)
                #expect(!text.contains("enc:"))
            }
        }
    }

    @Test("A readable title beside an encrypted note stays editable; the note is a placeholder")
    func encryptedNoteOnly() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("sealed-note", repository)
        defer { for run in runs { run.cancel() } }
        let task = try #require(detail.task)
        #expect(detail.titleDraft == "Readable title")
        #expect(task.canEditTitle)
        #expect(detail.notesDraft == "")
        #expect(TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: false, isReadOnly: false) == .encrypted)
    }

    @Test("Leaving the fields of an encrypted task writes nothing and keeps the stored values")
    func encryptedValuesAreNotWritten() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("sealed", repository)
        defer { for run in runs { run.cancel() } }
        // The Mac inspector commits both fields when it closes; the drafts are empty.
        await detail.commitTitle()
        await detail.commitNotes()
        #expect(detail.titleDraft == "")
        #expect(detail.notesDraft == "")
        // Typed text (were a field ever enabled) is not saved either.
        detail.titleDraft = "Typed over"
        detail.notesDraft = "Typed over"
        await detail.commitTitle()
        await detail.commitNotes()
        #expect(detail.titleDraft == "")
        #expect(detail.notesDraft == "")
        let stored = try #require(await repository.task("sealed"))
        #expect(stored.title == Self.cipherTitle)
        #expect(stored.notes == Self.cipherNotes)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("The repository still refuses a write to an encrypted title or note")
    func repositoryProtection() async throws {
        let repository = makeRepository()
        let task = try #require(await repository.task("sealed"))
        var retitled = task
        retitled.title = "Plain"
        var renoted = task
        renoted.notes = nil
        for edited in [retitled, renoted] {
            let command = try #require(Command.update(task, to: edited))
            await #expect(throws: CommandError.self) { _ = try await repository.perform(command) }
        }
        #expect(await repository.task("sealed") == task)
    }

    @Test("A draft follows the task when its value becomes encrypted, and back")
    func becomesEncrypted() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("plain", repository)
        defer { for run in runs { run.cancel() } }
        #expect(detail.notesDraft == "# Heading\n\n- **bold** item")
        var sealed = try #require(await repository.task("plain"))
        sealed.title = Self.cipherTitle
        sealed.notes = Self.cipherNotes
        // Another device turned on encryption: the values arrive as ciphertext.
        let plain = try #require(detail.task)
        let command = try #require(Command.update(plain, to: sealed))
        try await repository.perform(command)
        #expect(await eventually { detail.task?.areNotesEncrypted == true })
        #expect(detail.titleDraft == "")
        #expect(detail.notesDraft == "")
    }

    // MARK: Issue #391

    @Test("Notes are formatted when reading and raw when editing; empty notes show the field")
    func modes() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("plain", repository)
        defer { for run in runs { run.cancel() } }
        let task = try #require(detail.task)
        func mode(draft: String, isEditing: Bool, isReadOnly: Bool = false) -> TaskDetailNotesMode {
            TaskDetailNotesMode(task: task, draft: draft, isEditing: isEditing, isReadOnly: isReadOnly)
        }
        #expect(mode(draft: detail.notesDraft, isEditing: false) == .formatted(canEdit: true))
        #expect(mode(draft: detail.notesDraft, isEditing: true) == .editor(isEnabled: true))
        // A viewer reads the formatted notes; a tap opens nothing.
        #expect(mode(draft: detail.notesDraft, isEditing: false, isReadOnly: true) == .formatted(canEdit: false))
        #expect(mode(draft: detail.notesDraft, isEditing: true, isReadOnly: true) == .formatted(canEdit: false))
        // No notes: the "Notes" field, as before.
        #expect(mode(draft: "", isEditing: false) == .editor(isEnabled: true))
        #expect(mode(draft: " \n ", isEditing: false) == .editor(isEnabled: true))
        #expect(mode(draft: "", isEditing: false, isReadOnly: true) == .editor(isEnabled: false))
    }

    @Test("A note that is a document is formatted and stays read-only")
    func documentNote() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("document", repository)
        defer { for run in runs { run.cancel() } }
        let task = try #require(detail.task)
        #expect(detail.notesDraft == "A **document** note")
        #expect(TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: false, isReadOnly: false)
            == .formatted(canEdit: false))
        #expect(TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: true, isReadOnly: false)
            == .formatted(canEdit: false))
        await detail.commitNotes()
        #expect(await repository.pendingCommands().isEmpty)
        #expect(await repository.task("document")?.notes == "A **document** note")
    }

    @Test("View, edit, view without a change keeps the raw text byte for byte and writes nothing")
    func rawTextPreserved() async throws {
        let raw = "# Trip \r\n\r\n- [ ] **charger**  \n\t1. [hotel](https://example.com)\n\n```\n code \n```\n> quote\\\n  trailing  \n\n"
        let task = TaskItem(id: "raw", title: "Raw", notes: raw, createdAt: Self.now)
        let repository = FixtureRepository(
            projects: [], tasks: [task], calendar: Fixtures.referenceCalendar, now: { Self.now })
        let (detail, runs) = await open("raw", repository)
        defer { for run in runs { run.cancel() } }

        // View: the formatted notes are made from the draft, which is the stored text.
        #expect(Array(detail.notesDraft.utf8) == Array(raw.utf8))
        #expect(!NotesMarkdown(detail.notesDraft).isEmpty)
        // Edit: the editor is bound to the same draft. Leaving it without typing commits.
        #expect(TaskDetailNotesMode(task: task, draft: detail.notesDraft, isEditing: true, isReadOnly: false)
            == .editor(isEnabled: true))
        await detail.commitNotes()
        // View again.
        #expect(Array(detail.notesDraft.utf8) == Array(raw.utf8))
        let stored = try #require(await repository.task("raw"))
        #expect(Array((stored.notes ?? "").utf8) == Array(raw.utf8))
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("An edit saves the raw text as typed")
    func editSavesRawText() async throws {
        let repository = makeRepository()
        let (detail, runs) = await open("plain", repository)
        defer { for run in runs { run.cancel() } }
        detail.notesDraft = "## New\n\n1. *one*\n"
        await detail.commitNotes()
        #expect(await repository.task("plain")?.notes == "## New\n\n1. *one*\n")
    }
}
