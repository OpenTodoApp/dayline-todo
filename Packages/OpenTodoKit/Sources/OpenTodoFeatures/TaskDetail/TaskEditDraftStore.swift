import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Text typed into a task's detail that is not saved yet, as it is kept on the device
/// (``TaskEditDraftStore``). One per open editor: the detail's fields and the comment
/// field each have their own.
public struct TaskEditDraft: Hashable, Codable, Identifiable, Sendable {
    /// An edit of a stored value.
    public struct Edit: Hashable, Codable, Sendable {
        public var text: String
        /// The stored value that ``text`` is an edit of. When the task holds another one
        /// by the time the draft is restored, the draft is not saved over it.
        public var base: String
        /// The edit already waited for the user's choice (``TaskDetailModel/noteConflict``).
        public var isHeld: Bool

        public init(text: String, base: String, isHeld: Bool = false) {
            self.text = text
            self.base = base
            self.isHeld = isHeld
        }
    }

    /// A subtask of ``subtasks`` whose write had started or failed, with the ID it was
    /// written with.
    public struct StartedSubtask: Hashable, Codable, Sendable {
        public var id: TaskID
        public var title: String

        public init(id: TaskID, title: String) {
            self.id = id
            self.title = title
        }
    }

    /// The editor that typed it.
    public let id: UUID
    public var taskID: TaskID
    public var title: Edit?
    public var notes: Edit?
    /// Text of a note that became read-only (``TaskDetailModel/unsavedNoteDraft``).
    public var unsavedNotes: String?
    /// Subtasks typed and not added: the field's text, and one whose write failed.
    public var subtasks: [String]
    /// Which of ``subtasks`` were being written or failed, so one that is stored by the time
    /// the draft comes back is not added again (audit C-6). `nil` for none, and in drafts of
    /// earlier versions.
    public var startedSubtasks: [StartedSubtask]?
    public var comment: String?

    public init(
        id: UUID, taskID: TaskID, title: Edit? = nil, notes: Edit? = nil, unsavedNotes: String? = nil,
        subtasks: [String] = [], startedSubtasks: [StartedSubtask]? = nil, comment: String? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.notes = notes
        self.unsavedNotes = unsavedNotes
        self.subtasks = subtasks
        self.startedSubtasks = startedSubtasks
        self.comment = comment
    }

    public var isEmpty: Bool {
        title == nil && notes == nil && unsavedNotes == nil && subtasks.isEmpty && comment == nil
    }

    /// How many edits it holds: each field's text, and each subtask (the sign-out question
    /// counts them, audit B-6).
    var editCount: Int {
        [title != nil, notes != nil, unsavedNotes != nil, comment != nil].count { $0 } + subtasks.count
    }

    /// Without the started subtasks whose ID is in `stored`.
    func removing(storedSubtasks stored: Set<TaskID>) -> TaskEditDraft {
        var draft = self
        for subtask in startedSubtasks ?? [] where stored.contains(subtask.id) {
            if let index = draft.subtasks.firstIndex(of: subtask.title) { draft.subtasks.remove(at: index) }
        }
        draft.startedSubtasks = startedSubtasks?.filter { !stored.contains($0.id) }
        if draft.startedSubtasks?.isEmpty == true { draft.startedSubtasks = nil }
        return draft
    }
}

/// A model with text fields whose unsaved text must survive the app ending.
@MainActor
protocol TaskEditor: AnyObject {
    var editorID: UUID { get }
    /// The editor is on screen, so its text is its own: no other editor takes it over.
    var isEditorOpen: Bool { get }
    /// A write it started has not finished.
    var isSavingEdits: Bool { get }
    /// What is typed and not saved, `nil` for nothing.
    var unfinishedEdit: TaskEditDraft? { get }
    /// Waits for the writes in progress and saves what may be saved without asking.
    func finishEdits(addsSubtask: Bool) async
    /// The editor goes on with the copy that takes its task's place (issue #334), as the
    /// task detail does. One that stays with the task it opened, as the comment field does
    /// (the screen builds the copy's own), hands its text over to the copy's editor.
    var followsCopy: Bool { get }
}

extension TaskEditor {
    var followsCopy: Bool { true }
}

/// The unsaved text of one account's task details: title, notes, "Add subtask" and the
/// comment field. The app writes it before it can be ended (the Mac's Quit, the iPhone and
/// iPad going to the background), and the task's next detail takes it back.
///
/// - **Saving comes first.** ``saveAll(addsSubtasks:)`` saves titles and notes like leaving
///   their field does. The file holds what is left: an edit whose write failed, a note
///   draft that meets another version (issue #27), a subtask still being typed, and every
///   comment. A comment is never sent on its own, because other people read it.
/// - **On disk before anything waits.** ``recordAll()`` writes synchronously, so the text
///   is safe even when the system ends the app during the saves.
/// - **One account.** The file is in the account's ``AccountDataFolder``. ``AccountSession``
///   closes the store with the account: from then on it holds, reads and writes nothing,
///   so a window still open on the old account cannot bring its text back or into another.
/// - **A file that can't be read** is not "no drafts": it is read again before the next
///   write, and moved aside if that fails too.
@MainActor
public final class TaskEditDraftStore {
    private struct WeakEditor {
        weak var editor: (any TaskEditor)?
    }

    private struct Stored: Codable {
        var version: Int
        var drafts: [TaskEditDraft]
    }

    private static let version = 1

    /// `nil` keeps the drafts in memory only (fixture and demo data).
    private let file: URL?
    /// Whether the store keeps an open account's drafts in memory only on purpose
    /// (``sessionOnly()``, issue #81), so they end with the session.
    public let isSessionOnly: Bool
    private let files: QuickAddDraftFiles
    private var drafts: [TaskEditDraft] = []
    private var editors: [UUID: WeakEditor] = [:]
    /// Tasks that were replaced by a copy (issue #334): drafts follow the copy.
    private var copies: [TaskID: TaskID] = [:]
    /// Editors whose text went to the copy of their task (``move(_:to:)``): they hold and
    /// write nothing any more.
    private var handedOver: Set<UUID> = []
    private var isFileUnreadable = false
    /// ``drafts`` is not what the file holds, because the last write failed.
    private var isWriteNeeded = false
    public private(set) var isClosed = false

    /// - Parameters:
    ///   - file: The account's file; `nil` for memory only.
    ///   - files: The file operations (tests make them fail).
    public convenience init(file: URL? = nil, files: QuickAddDraftFiles = QuickAddDraftFiles()) {
        self.init(file: file, files: files, isSessionOnly: false)
    }

    private init(file: URL?, files: QuickAddDraftFiles, isSessionOnly: Bool) {
        self.file = file
        self.files = files
        self.isSessionOnly = isSessionOnly
        guard let file else { return }
        do {
            drafts = try read(file)
        } catch {
            isFileUnreadable = true
        }
    }

    /// An open account's drafts that never touch the disk (issue #81): a restricted session
    /// (``AccountContentExposure/restricted``) keeps them for its own lifetime only, so text
    /// typed into an encrypted account is never written in the clear and no draft of an
    /// earlier launch is read. Unlike the fixtures' memory store, ``recordAll()`` answers
    /// `false` while it holds text, because that text is lost when the app ends: the Mac's
    /// Quit asks first, as for a file that could not be written.
    public static func sessionOnly() -> TaskEditDraftStore {
        TaskEditDraftStore(file: nil, files: QuickAddDraftFiles(), isSessionOnly: true)
    }

    /// Ends the store. The file is left to the account's owner (sign-out deletes the folder).
    public func close() {
        isClosed = true
        drafts = []
        editors = [:]
        copies = [:]
        handedOver = []
    }

    // MARK: - Leaving the app

    /// Whether an editor has unsaved text or a write in progress.
    public var needsSaving: Bool {
        activeEditors.contains { $0.isSavingEdits || $0.unfinishedEdit != nil }
    }

    /// How many edits are not saved: what the open editors hold and what the file keeps
    /// for later, as ``TaskEditDraft/editCount`` counts them. Sign-out deletes them with the
    /// account's data, so its question counts them with the unsent changes (audit B-6).
    /// `nil` when the file could not be read, so nobody knows (audit B-7).
    public var unsavedEditCount: Int? {
        guard !isClosed else { return 0 }
        var counted = drafts
        if isFileUnreadable, let file {
            guard let earlier = try? read(file) else { return nil }
            counted = earlier.filter { draft in !drafts.contains { $0.id == draft.id } } + drafts
        }
        for editor in activeEditors {
            Self.set(resolved(editor.unfinishedEdit), by: editor.editorID, in: &counted)
        }
        return counted.reduce(0) { $0 + $1.editCount }
    }

    /// Writes the unsaved text of every open editor to the file, now.
    /// - Returns: `false` when the file could not be written: the text is in memory only.
    ///   Also `false` for a ``sessionOnly()`` store while it holds any text.
    @discardableResult
    public func recordAll() -> Bool {
        guard !isClosed else { return true }
        var updated = drafts
        for editor in activeEditors {
            Self.set(resolved(editor.unfinishedEdit), by: editor.editorID, in: &updated)
        }
        let isStored = store(updated)
        return isSessionOnly ? drafts.isEmpty : isStored
    }

    /// Writes the unsaved text to the file, then saves every edit that needs no choice of
    /// the user and keeps the rest in the file.
    /// - Parameter addsSubtasks: Also add the subtask being typed, as leaving its field
    ///   does. On the way to the background it stays in the field, where the user goes on.
    /// - Returns: `true` when nothing is in memory only any more.
    @discardableResult
    public func saveAll(addsSubtasks: Bool) async -> Bool {
        recordAll()
        for editor in activeEditors {
            await editor.finishEdits(addsSubtask: addsSubtasks)
        }
        return recordAll()
    }

    // MARK: - Editors

    /// `editor` opened. It is not kept alive.
    func register(_ editor: any TaskEditor) {
        guard !isClosed else { return }
        editors = editors.filter { $0.value.editor != nil }
        editors[editor.editorID] = WeakEditor(editor: editor)
    }

    /// Writes the unsaved text of `editor`, or removes it once there is none.
    func record(_ editor: any TaskEditor) {
        guard !isClosed, !handedOver.contains(editor.editorID) else { return }
        var updated = drafts
        Self.set(resolved(editor.unfinishedEdit), by: editor.editorID, in: &updated)
        store(updated)
    }

    /// ``record(_:)`` for an editor that has a draft here, whose text may be saved by now.
    func refresh(_ editor: any TaskEditor) {
        if drafts.contains(where: { $0.id == editor.editorID }) { record(editor) }
    }

    /// The drafts of `taskID` that no open editor holds, for `editor` to take over.
    func drafts(of taskID: TaskID, for editor: any TaskEditor) -> [TaskEditDraft] {
        let held = Set(activeEditors.map(\.editorID))
        return drafts.filter { $0.taskID == taskID && $0.id != editor.editorID && !held.contains($0.id) }
    }

    /// `editor` took over `draft` except for `rest`, which stays for a later one.
    func adopted(_ draft: TaskEditDraft, leaving rest: TaskEditDraft, by editor: any TaskEditor) {
        guard !isClosed else { return }
        // One write for both, so the text is never out of the file.
        var updated = drafts
        Self.set(rest, by: draft.id, in: &updated)
        Self.set(resolved(editor.unfinishedEdit), by: editor.editorID, in: &updated)
        store(updated)
    }

    /// Drops the subtasks of the drafts of `taskID` free for `editor` whose write had started
    /// and that are stored by now (audit C-6): the app ended after the write and before the
    /// file said so. So `editor` does not add them a second time.
    func removeStoredSubtasks(of taskID: TaskID, for editor: any TaskEditor, in repository: any Repository) async {
        let started = drafts(of: taskID, for: editor).flatMap { $0.startedSubtasks ?? [] }
        var stored: Set<TaskID> = []
        for subtask in started where (try? await repository.currentTask(subtask.id)) != nil {
            stored.insert(subtask.id)
        }
        guard !stored.isEmpty, !isClosed else { return }
        var updated = drafts
        for draft in drafts(of: taskID, for: editor) {
            Self.set(draft.removing(storedSubtasks: stored), by: draft.id, in: &updated)
        }
        store(updated)
    }

    // MARK: - Tasks

    /// `copy` took the place of `taskID` (issue #334): its drafts are the copy's. The text
    /// of an open editor that does not follow the copy (``TaskEditor/followsCopy``) becomes
    /// a draft that no editor holds, so the copy's own editor takes it over (audit C-5).
    func move(_ taskID: TaskID, to copy: TaskID) {
        guard !isClosed, copy != taskID else { return }
        copies[taskID] = copy
        var updated = drafts.map { resolved($0) ?? $0 }
        for editor in activeEditors where !editor.followsCopy {
            guard let draft = editor.unfinishedEdit, draft.taskID == taskID else { continue }
            handedOver.insert(editor.editorID)
            Self.set(nil, by: editor.editorID, in: &updated)
            let free = TaskEditDraft(
                id: UUID(), taskID: copy, title: draft.title, notes: draft.notes, unsavedNotes: draft.unsavedNotes,
                subtasks: draft.subtasks, startedSubtasks: draft.startedSubtasks, comment: draft.comment)
            Self.set(free, by: free.id, in: &updated)
        }
        store(updated)
    }

    /// The task is gone or out of the user's reach, and its text with it.
    func forget(_ taskID: TaskID) {
        guard !isClosed else { return }
        store(drafts.filter { $0.taskID != taskID })
    }

    /// Drops the drafts of tasks that went while nobody looked, such as a shared project
    /// that left the account.
    func removeDrafts(ofTasksMissingIn repository: any Repository) async {
        for id in Set(drafts.map(\.taskID)) {
            for await task in repository.task(id) {
                guard task == nil else { break }
                if let copy = await repository.replacement(of: id) {
                    move(id, to: copy)
                } else {
                    forget(id)
                }
                break
            }
        }
    }

    // MARK: - Private

    private var activeEditors: [any TaskEditor] {
        editors.values.compactMap(\.editor).filter {
            ($0.isEditorOpen || $0.isSavingEdits) && !handedOver.contains($0.editorID)
        }
    }

    private func resolved(_ draft: TaskEditDraft?) -> TaskEditDraft? {
        guard var draft else { return nil }
        var seen: Set<TaskID> = []
        while let copy = copies[draft.taskID], seen.insert(draft.taskID).inserted { draft.taskID = copy }
        return draft
    }

    private static func set(_ draft: TaskEditDraft?, by id: UUID, in drafts: inout [TaskEditDraft]) {
        let index = drafts.firstIndex { $0.id == id }
        if let draft, !draft.isEmpty {
            if let index { drafts[index] = draft } else { drafts.append(draft) }
        } else if let index {
            drafts.remove(at: index)
        }
    }

    @discardableResult
    private func store(_ updated: [TaskEditDraft]) -> Bool {
        guard updated != drafts || isWriteNeeded else { return true }
        drafts = updated
        guard let file else { return true }
        isWriteNeeded = true
        do {
            if isFileUnreadable { try takeInUnreadable(file) }
            try write(JSONEncoder().encode(Stored(version: Self.version, drafts: drafts)), to: file)
            isWriteNeeded = false
        } catch {
            // Stays in memory; the next change or `recordAll()` writes it again.
        }
        // Without drafts nothing is lost, whatever the file still says: text that is stored
        // by now is recognised when it is restored.
        return !isWriteNeeded || drafts.isEmpty
    }

    /// The file could not be read when the store opened: its drafts join the new ones if it
    /// can be read by now, otherwise it moves aside instead of being replaced.
    private func takeInUnreadable(_ file: URL) throws {
        if let earlier = try? read(file) {
            drafts = earlier.filter { draft in !drafts.contains { $0.id == draft.id } } + drafts
        } else {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(UUID().uuidString).json")
            try files.move(file, aside)
        }
        isFileUnreadable = false
    }

    private struct UnknownVersion: Error {}

    private func read(_ file: URL) throws -> [TaskEditDraft] {
        let data: Data
        do {
            data = try files.read(file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        guard stored.version == Self.version else { throw UnknownVersion() }
        return stored.drafts
    }

    private func write(_ data: Data, to file: URL) throws {
        do {
            try files.write(data, file)
        } catch {
            // The folder may not exist yet.
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.write(data, file)
        }
    }
}
