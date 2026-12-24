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
    public fileprivate(set) var id: UUID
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
    /// What was kept aside under the task's ID when this was typed (``Repository/withheldKeys(of:)``,
    /// issue #81), which tells the task it is about from another one with the same ID. `nil` for
    /// nothing, and in drafts of earlier versions.
    public fileprivate(set) var withheldKeys: Set<String>?

    public init(
        id: UUID, taskID: TaskID, title: Edit? = nil, notes: Edit? = nil, unsavedNotes: String? = nil,
        subtasks: [String] = [], startedSubtasks: [StartedSubtask]? = nil, comment: String? = nil,
        withheldKeys: Set<String>? = nil
    ) {
        self.id = id
        self.taskID = taskID
        self.title = title
        self.notes = notes
        self.unsavedNotes = unsavedNotes
        self.subtasks = subtasks
        self.startedSubtasks = startedSubtasks
        self.comment = comment
        self.withheldKeys = withheldKeys?.isEmpty == true ? nil : withheldKeys
    }

    public var isEmpty: Bool {
        title == nil && notes == nil && unsavedNotes == nil && subtasks.isEmpty && comment == nil
    }

    /// It is about the task that is shown while `keys` are kept aside under its ID, not about
    /// another one that has or had the ID.
    func isAbout(taskBeside keys: Set<String>?) -> Bool { (withheldKeys ?? []) == (keys ?? []) }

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
    /// What was kept aside under the task's ID when the editor found its task
    /// (``Repository/withheldKeys(of:)``, issue #81); `nil` until that is known.
    var withheldKeys: Set<String>? { get }
}

extension TaskEditor {
    var followsCopy: Bool { true }
    var withheldKeys: Set<String>? { nil }
}

/// What is known about a task's ID once a snapshot of the task arrived (issue #81).
enum WithheldKeysReading: Hashable, Sendable {
    /// The task that has the ID now, with what is kept aside under it.
    case known(OpenedTask)
    /// The snapshot had no task, and there is one again: a newer snapshot follows.
    case outdated
    /// The store could not be read.
    case unknown

    var opened: OpenedTask? {
        guard case .known(let opened) = self else { return nil }
        return opened
    }

    /// The keys (``Repository/withheldKeys(of:)``), `nil` when they are not known.
    var keys: Set<String>? { opened?.withheldKeys }
}

extension Repository {
    /// ``openedTask(_:)`` for a snapshot of the task that just arrived.
    /// - Parameter isGone: the snapshot had no task. A project can come back at any moment, so
    ///   the task is then looked up again after the keys: only together they say that it is gone.
    func readWithheldKeys(of id: TaskID, isGone: Bool) async -> WithheldKeysReading {
        // A task of its own: the screen that asks can close meanwhile, and its drafts still
        // have to go where they belong.
        await Task { () async -> WithheldKeysReading in
            do {
                let opened = try await openedTask(id)
                if isGone, try await currentTask(id) != nil { return .outdated }
                return .known(opened)
            } catch {
                return .unknown
            }
        }.value
    }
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
/// - **A project that is kept aside** (issue #81): after a server restore a project of the
///   account's own can be out of sight without being deleted. The drafts of its tasks then stay
///   in the file, apart from the others (``settle(_:withheldKeys:isGone:)``): no editor gets
///   them, also not one of another project's task with the same ID. They are back once the
///   project is.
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
        /// ``TaskEditDraftStore/withheld``, `nil` for none and in files of earlier versions.
        var withheld: [TaskEditDraft]?
    }

    private struct Copy {
        var id: TaskID
        var withheldKeys: Set<String>?
    }

    /// Where a draft belongs (``settle(_:withheldKeys:isGone:)``).
    private enum Place {
        case drafts
        case withheld
        case nowhere
    }

    private static let version = 1

    /// `nil` keeps the drafts in memory only (fixture and demo data).
    private let file: URL?
    /// Whether the store keeps an open account's drafts in memory only on purpose
    /// (``sessionOnly()``, issue #81), so they end with the session.
    public let isSessionOnly: Bool
    private let files: QuickAddDraftFiles
    private var drafts: [TaskEditDraft] = []
    /// Drafts about a task that is not the one shown under its ID now, because its project is kept
    /// aside (issue #81). Counted and kept in the file, and otherwise left alone.
    private var withheld: [TaskEditDraft] = []
    /// Which draft of ``withheld`` an editor had, by the editor's ID.
    private var putAside: [UUID: UUID] = [:]
    private var editors: [UUID: WeakEditor] = [:]
    /// Tasks that were replaced by a copy (issue #334): drafts follow the copy.
    private var copies: [TaskID: Copy] = [:]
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
            let stored = try read(file)
            drafts = stored.drafts
            withheld = stored.withheld ?? []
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
        withheld = []
        putAside = [:]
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
    /// for later, also for a project that is kept aside, as ``TaskEditDraft/editCount``
    /// counts them. Sign-out deletes them with the account's data, so its question counts
    /// them with the unsent changes (audit B-6). `nil` when the file could not be read, so
    /// nobody knows (audit B-7).
    public var unsavedEditCount: Int? {
        guard !isClosed else { return 0 }
        var counted = drafts
        var aside = withheld
        if isFileUnreadable, let file {
            guard let earlier = try? read(file) else { return nil }
            counted = Self.joining(earlier.drafts, drafts)
            aside = Self.joining(earlier.withheld ?? [], withheld)
        }
        for editor in activeEditors {
            Self.set(resolved(editor.unfinishedEdit), by: editor.editorID, in: &counted)
        }
        return (counted + aside).reduce(0) { $0 + $1.editCount }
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
        return isSessionOnly ? drafts.isEmpty && withheld.isEmpty : isStored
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

    /// The ID of the task that `editor` shows stands for another one by now: `edit` is all that the
    /// file keeps of `editor` for the first one. Call it before `editor` starts over, and
    /// ``settle(_:withheldKeys:isGone:)`` after it. Another editor of the task can have settled already.
    func keep(_ edit: TaskEditDraft?, of editor: any TaskEditor) {
        guard !isClosed, !handedOver.contains(editor.editorID) else { return }
        let aside = draftPutAside(by: editor.editorID, beside: editor.withheldKeys)
        var edit = resolved(edit)
        edit?.id = aside?.id ?? editor.editorID
        var (updated, updatedWithheld) = (drafts, withheld)
        Self.set(aside == nil ? edit : nil, by: editor.editorID, in: &updated)
        if let aside { Self.set(edit, by: aside.id, in: &updatedWithheld) }
        store(updated, withheld: updatedWithheld)
    }

    /// The draft of `editor` for the task it shows, as recorded last, also when it is put aside already.
    func recorded(of editor: any TaskEditor) -> TaskEditDraft? {
        drafts.first { $0.id == editor.editorID }
            ?? draftPutAside(by: editor.editorID, beside: editor.withheldKeys)
    }

    private func draftPutAside(by editorID: UUID, beside keys: Set<String>?) -> TaskEditDraft? {
        guard let id = putAside[editorID] else { return nil }
        return withheld.first { $0.id == id && $0.isAbout(taskBeside: keys) }
    }

    /// ``record(_:)`` for an editor that has a draft here, whose text may be saved by now.
    func refresh(_ editor: any TaskEditor) {
        if drafts.contains(where: { $0.id == editor.editorID }) { record(editor) }
    }

    /// The drafts of `taskID` that no open editor holds, for `editor` to take over: only those
    /// about the task that `editor` shows.
    func drafts(of taskID: TaskID, for editor: any TaskEditor) -> [TaskEditDraft] {
        let held = Set(activeEditors.map(\.editorID))
        return drafts.filter {
            $0.taskID == taskID && $0.id != editor.editorID && !held.contains($0.id)
                && $0.isAbout(taskBeside: editor.withheldKeys)
        }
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
    /// - Parameter withheldKeys: what is kept aside under the copy's ID.
    func move(_ taskID: TaskID, to copy: TaskID, withheldKeys: Set<String>? = nil) {
        guard !isClosed, copy != taskID else { return }
        copies[taskID] = Copy(id: copy, withheldKeys: withheldKeys?.isEmpty == true ? nil : withheldKeys)
        var updated = drafts.map { resolved($0) ?? $0 }
        for editor in activeEditors where !editor.followsCopy {
            guard let draft = editor.unfinishedEdit, draft.taskID == taskID else { continue }
            handedOver.insert(editor.editorID)
            Self.set(nil, by: editor.editorID, in: &updated)
            var free = draft
            free.id = UUID()
            free.taskID = copy
            free.withheldKeys = copies[taskID]?.withheldKeys
            Self.set(free, by: free.id, in: &updated)
        }
        store(updated)
    }

    /// Sorts the drafts of `taskID` by what is under that ID now. Call it before an editor of the
    /// task shows or drops anything, whenever a snapshot of the task arrived.
    ///
    /// - A task that is gone or out of the user's reach takes its text with it.
    /// - If its project is kept aside instead (issue #81), the text typed until then stays in the
    ///   file for it (``withheld``). A draft that was only in an editor's field is not added.
    /// - It is back as soon as the same is kept aside under the ID as when it was typed. Nothing
    ///   else tells its task from another project's with the same ID, so anything else leaves it
    ///   where it is.
    ///
    /// - Parameters:
    ///   - keys: What is kept aside under the ID (``Repository/withheldKeys(of:)``). `nil` when it
    ///     could not be read: then nothing is deleted, and nothing of a task that is gone is given out.
    ///   - isGone: There is no task to show under the ID.
    func settle(_ taskID: TaskID, withheldKeys keys: Set<String>?, isGone: Bool) {
        guard !isClosed else { return }
        func place(_ draft: TaskEditDraft, now place: Place) -> Place {
            guard draft.taskID == taskID else { return place }
            guard let keys else { return isGone ? .withheld : place }
            let isAbout = draft.isAbout(taskBeside: keys)
            if isGone, isAbout || keys.isEmpty { return .nowhere }
            return isAbout ? .drafts : .withheld
        }
        var replaced: Set<UUID> = []
        let aside = drafts.filter { place($0, now: .drafts) == .withheld }.map { draft in
            // Its editor can go on with another task and must not write over it.
            var draft = draft
            let editorID = draft.id
            // Recorded once more by an editor that hasn't heard yet.
            if let earlier = draftPutAside(by: editorID, beside: draft.withheldKeys) { replaced.insert(earlier.id) }
            draft.id = UUID()
            putAside[editorID] = draft.id
            return draft
        }
        store(
            drafts.filter { place($0, now: .drafts) == .drafts }
                + withheld.filter { place($0, now: .withheld) == .drafts },
            withheld: withheld.filter { place($0, now: .withheld) == .withheld && !replaced.contains($0.id) } + aside)
    }

    /// Settles the drafts of tasks that went while nobody looked, such as a shared project
    /// that left the account or one of its own that is kept aside or back.
    func removeDrafts(ofTasksMissingIn repository: any Repository) async {
        for id in Set((drafts + withheld).map(\.taskID)) {
            for await task in repository.task(id) {
                let copy = task == nil ? await repository.replacement(of: id) : nil
                let reading = await repository.readWithheldKeys(of: id, isGone: task == nil)
                if reading == .outdated { continue }
                settle(id, withheldKeys: reading.keys, isGone: task == nil && copy == nil)
                if let copy {
                    move(id, to: copy, withheldKeys: await repository.readWithheldKeys(of: copy, isGone: false).keys)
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
        while let copy = copies[draft.taskID], seen.insert(draft.taskID).inserted {
            draft.taskID = copy.id
            draft.withheldKeys = copy.withheldKeys
        }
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

    /// - Parameter updatedWithheld: `nil` leaves ``withheld`` as it is.
    @discardableResult
    private func store(_ updated: [TaskEditDraft], withheld updatedWithheld: [TaskEditDraft]? = nil) -> Bool {
        let aside = updatedWithheld ?? withheld
        guard updated != drafts || aside != withheld || isWriteNeeded else { return true }
        drafts = updated
        withheld = aside
        guard let file else { return true }
        isWriteNeeded = true
        do {
            if isFileUnreadable { try takeInUnreadable(file) }
            let stored = Stored(version: Self.version, drafts: drafts, withheld: withheld.isEmpty ? nil : withheld)
            try write(JSONEncoder().encode(stored), to: file)
            isWriteNeeded = false
        } catch {
            // Stays in memory; the next change or `recordAll()` writes it again.
        }
        // Without drafts nothing is lost, whatever the file still says: text that is stored
        // by now is recognised when it is restored.
        return !isWriteNeeded || (drafts.isEmpty && withheld.isEmpty)
    }

    /// The file could not be read when the store opened: its drafts join the new ones if it
    /// can be read by now, otherwise it moves aside instead of being replaced.
    private func takeInUnreadable(_ file: URL) throws {
        if let earlier = try? read(file) {
            drafts = Self.joining(earlier.drafts, drafts)
            withheld = Self.joining(earlier.withheld ?? [], withheld)
        } else {
            let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(UUID().uuidString).json")
            try files.move(file, aside)
        }
        isFileUnreadable = false
    }

    /// `earlier`, without what `current` replaces, and `current`.
    private static func joining(_ earlier: [TaskEditDraft], _ current: [TaskEditDraft]) -> [TaskEditDraft] {
        earlier.filter { draft in !current.contains { $0.id == draft.id } } + current
    }

    private struct UnknownVersion: Error {}

    private func read(_ file: URL) throws -> Stored {
        let data: Data
        do {
            data = try files.read(file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Stored(version: Self.version, drafts: [])
        }
        let stored = try JSONDecoder().decode(Stored.self, from: data)
        guard stored.version == Self.version else { throw UnknownVersion() }
        return stored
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
