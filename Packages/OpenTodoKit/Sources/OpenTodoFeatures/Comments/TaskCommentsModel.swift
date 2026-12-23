import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// How far a comment written in this session got (issue #159), shown under it until the
/// server has it.
public enum CommentSendState: Hashable, Sendable {
    /// Stored on this device and on its way: "Sending…".
    case sending
    /// Sending failed; it goes out again with the next sync or Retry: "Not sent yet".
    case notSent
}

/// A task's comments in its detail (issue #159, part T7): the threads, the field for a new
/// comment, and deleting one's own.
///
/// Owner decision 2026-12-10: comments are read and written in the task detail, by every
/// member of the task's project, viewers included (upstream OpenTodo v1.15.0 docs/sync.md,
/// "Comments": "Viewers may comment."). Mentions come later; replies, editing and
/// reactions are not written here, but a reply that arrives is shown in its thread.
///
/// - **Threads** come from ``Repository/comments(of:)`` in upstream's thread order
///   (``CommentThreads/order(_:)``); a deleted comment stays as a placeholder.
/// - **Writing** needs the signed-in account's server ID (``accountID``): upstream refuses
///   a comment whose `author_id` is not the submitting account. ``send()`` writes a
///   top-level comment through the outbox, like every other change, and offers Undo
///   ("Comment added"); undoing it before it was sent drops it.
/// - **Deleting** is offered for one's own comments only (``canDelete(_:)``): upstream also
///   lets project admins and the owner delete any comment, but the role is not known here.
/// - **Send states:** a comment written in this session shows ``CommentSendState`` until
///   the server confirms it. If the server refuses it for good, the comment disappears
///   (the server never had it), its text goes back into an empty field, and
///   ``wasRefused`` is set until the next send.
@Observable
@MainActor
public final class TaskCommentsModel {
    public let taskID: TaskID
    /// The signed-in account's server ID; `nil` while unknown (nothing can be written).
    public let accountID: String?
    /// The task, `nil` until found or when it is gone.
    public private(set) var task: TaskItem?
    /// Every comment of the task, deleted ones included.
    public private(set) var comments: [TaskComment] = []
    /// The threads to show, oldest first.
    public private(set) var threads: [CommentThread] = []
    /// The text of the new comment.
    public var draft = ""
    /// `true` while ``send()`` stores a comment.
    public private(set) var isSending = false
    /// Comments written in this session that the server has not confirmed yet.
    public private(set) var sendStates: [CommentID: CommentSendState] = [:]
    /// The server refused the last comment written here; cleared by the next ``send()``.
    public private(set) var wasRefused = false

    public let undo: UndoCoordinator
    /// The account's team, for the authors' names (issue #334); `nil`: "Team member".
    public let team: TeamModel?
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The command that wrote each comment of ``sendStates``.
    @ObservationIgnored private var sentCommands: [CommentID: (command: CommandID, body: String)] = [:]
    @ObservationIgnored private var followers: [CommentID: Task<Void, Never>] = [:]
    @ObservationIgnored private var isRunning = false
    /// Where an unsent comment survives leaving the task and the app ending.
    @ObservationIgnored private let editDrafts: TaskEditDraftStore?
    let editorID = UUID()
    @ObservationIgnored private var hasAdoptedDrafts = false
    @ObservationIgnored private var sending: Task<Bool, Never>?

    /// - Parameters:
    ///   - taskID: The task whose comments to show.
    ///   - accountID: The signed-in account's server ID, the author of new comments.
    ///   - now: The clock for the creation time of a new comment.
    ///   - team: The account's team, which names the authors.
    ///   - editDrafts: Where an unsent comment outlives this model.
    public init(
        taskID: TaskID, accountID: String?, repository: any Repository, undo: UndoCoordinator,
        team: TeamModel? = nil, editDrafts: TaskEditDraftStore? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.taskID = taskID
        self.editDrafts = editDrafts
        self.team = team
        self.accountID = accountID.flatMap { $0.isEmpty ? nil : $0 }
        self.repository = repository
        self.undo = undo
        self.now = now
    }

    /// The name of `comment`'s author from the membership lists of the last exchange (issue
    /// #334): a member of the task's project, else of another shared project; `nil` when no
    /// list names the account with a name (the row then says "Team member"). A guest's
    /// reply and the user's own comments are named by the row itself.
    public func authorName(of comment: TaskComment) -> String? {
        guard let team = team?.team, !comment.authorID.isEmpty else { return nil }
        return team.memberName(of: UserID(comment.authorID), in: task?.projectID)
    }

    /// The role of a comment's author in the task's project (issue #397), `nil` when the
    /// project is not shared, no longer lists the author or names no role, and for a
    /// guest's reply. A role from another project is never shown here.
    public func authorRole(of comment: TaskComment) -> ProjectRole? {
        guard let team = team?.team, !comment.authorID.isEmpty, comment.guestName == nil else { return nil }
        return team.role(of: UserID(comment.authorID), in: task?.projectID)
    }

    /// The account whose picture stands beside a comment (issue #397): its author; `nil`
    /// for a guest's reply, which the page's publisher only relays.
    public func authorID(of comment: TaskComment) -> UserID? {
        guard !comment.authorID.isEmpty, comment.guestName == nil else { return nil }
        return UserID(comment.authorID)
    }

    /// The number of comments that are not deleted.
    public var count: Int { CommentThreads.liveCount(comments) }

    /// A comment can be written: the account is known and the task can be commented
    /// (``TaskItem/canBeCommented``).
    public var canCompose: Bool { accountID != nil && task?.canBeCommented == true }

    /// The task is in a shared project, where an encrypted session writes the user's comments
    /// after they confirmed each one (issue #81).
    public var isInSharedProject: Bool { task.map { team?.isShared($0.projectID) == true } ?? false }

    /// The draft is over the server's limit for one value.
    public var isDraftTooLong: Bool { CommentText.isTooLong(draft) }

    /// ``send()`` would write a comment.
    public var canSend: Bool { canCompose && !isSending && CommentText.body(from: draft) != nil }

    /// Whether the user may delete `comment` here: their own, not deleted.
    public func canDelete(_ comment: TaskComment) -> Bool { comment.canBeDeleted(by: accountID) }

    /// Follows the task and its comments until the calling task is cancelled.
    public func run() async {
        isRunning = true
        editDrafts?.register(self)
        for (commentID, sent) in sentCommands where followers[commentID] == nil {
            follow(commentID, command: sent.command)
        }
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeTask() }
            group.addTask { await self.observeComments() }
        }
        isRunning = false
        for follower in followers.values { follower.cancel() }
        followers = [:]
        editDrafts?.record(self)
    }

    /// Keeps the comment being written on the device. It is never sent on its own: other
    /// people read it.
    public func keepDraft() {
        editDrafts?.record(self)
    }

    /// Writes the draft as a new top-level comment. Returns whether it was stored; the
    /// draft is kept when not.
    @discardableResult
    public func send() async -> Bool {
        guard canSend, let task, let accountID,
            let command = Command.addComment(to: task, text: draft, authorID: accountID, at: now()),
            let commentID = command.commentID
        else { return false }
        isSending = true
        wasRefused = false
        // A task of its own, so leaving the app can wait for it (``finishEdits(addsSubtask:)``).
        let sending = Task { await store(command, commentID: commentID) }
        self.sending = sending
        return await sending.value
    }

    private func store(_ command: Command, commentID: CommentID) async -> Bool {
        let text = draft
        defer {
            isSending = false
            sending = nil
            editDrafts?.refresh(self)
        }
        guard await undo.perform(command, action: .commentAdded) else { return false }
        if draft == text { draft = "" }
        if case let .addComment(_, comment) = command {
            sentCommands[commentID] = (command.id, comment.body)
            if !comments.contains(where: { $0.id == commentID }) { show(comments + [comment]) }
        }
        sendStates[commentID] = .sending
        if isRunning { follow(commentID, command: command.id) }
        return true
    }

    /// Deletes one of the user's own comments; Undo restores it.
    public func delete(_ comment: TaskComment) async {
        guard canDelete(comment) else { return }
        _ = await undo.perform(.deleteComment(comment), action: .commentDeleted)
    }

    // MARK: - Private

    private func show(_ comments: [TaskComment]) {
        let sorted = comments.sorted(by: TaskComment.byCreation)
        guard sorted != self.comments else { return }
        self.comments = sorted
        threads = CommentThreads.order(sorted)
    }

    private func observeTask() async {
        for await task in repository.task(taskID) where task != self.task {
            if task == nil, let copy = await liveReplacement() {
                // A copy took the task's place (issue #334): to the user it is the same task,
                // and the comment being written waits for the copy's comments (audit C-5).
                editDrafts?.move(taskID, to: copy)
            }
            self.task = task
            if task == nil { editDrafts?.record(self) } else { adoptRecordedDraft() }
        }
    }

    /// The task that took ``taskID``'s place, while it is live.
    private func liveReplacement() async -> TaskID? {
        guard let copy = await repository.replacement(of: taskID) else { return nil }
        return try? await repository.currentTask(copy)?.id
    }

    /// Puts a comment that was typed earlier and not sent back into the empty field.
    private func adoptRecordedDraft() {
        guard !hasAdoptedDrafts, canCompose, let editDrafts else { return }
        hasAdoptedDrafts = true
        for recorded in editDrafts.drafts(of: taskID, for: self) {
            guard let comment = recorded.comment, draft.isEmpty || draft == comment else { continue }
            draft = comment
            var rest = recorded
            rest.comment = nil
            editDrafts.adopted(recorded, leaving: rest, by: self)
        }
    }

    private func observeComments() async {
        for await comments in repository.comments(of: taskID) {
            show(comments)
        }
    }

    private func follow(_ commentID: CommentID, command: CommandID) {
        followers[commentID]?.cancel()
        let states = repository.commandSyncState(command)
        followers[commentID] = Task { [weak self] in
            for await state in states {
                guard let self, !Task.isCancelled else { return }
                if self.update(commentID, with: state) { return }
            }
        }
    }

    /// Records `state` of the command that wrote `commentID`; returns `true` once final.
    private func update(_ commentID: CommentID, with state: CommandSyncState) -> Bool {
        switch state {
        case .pending, .sent:
            sendStates[commentID] = .sending
            return false
        case .failed:
            sendStates[commentID] = .notSent
            return false
        case .rejected:
            if let body = sentCommands[commentID]?.body, draft.isEmpty { draft = body }
            wasRefused = true
            show(comments.filter { $0.id != commentID })
            finish(commentID)
            return true
        case .confirmed, .cancelled, .unknown:
            finish(commentID)
            return true
        }
    }

    private func finish(_ commentID: CommentID) {
        sendStates[commentID] = nil
        sentCommands[commentID] = nil
        followers[commentID] = nil
    }
}

extension TaskCommentsModel: TaskEditor {
    var isEditorOpen: Bool { isRunning }
    var isSavingEdits: Bool { isSending }
    /// The screen builds a copy's own comments (`.id(task.id)`), which take the text over.
    var followsCopy: Bool { false }

    /// The comment being written; nothing of a task that is gone.
    var unfinishedEdit: TaskEditDraft? {
        guard task != nil, !draft.allSatisfy(\.isWhitespace) else { return nil }
        return TaskEditDraft(id: editorID, taskID: taskID, comment: draft)
    }

    /// Waits for a comment that is being stored; the one being written is not sent.
    func finishEdits(addsSubtask: Bool) async {
        _ = await sending?.value
    }
}

extension TaskLists {
    /// A model for one task's comments (issue #159), written as `accountID`.
    public func commentsModel(_ id: TaskID, accountID: String?) -> TaskCommentsModel {
        TaskCommentsModel(
            taskID: id, accountID: accountID, repository: repository, undo: undo, team: team, editDrafts: editDrafts,
            now: now)
    }
}
