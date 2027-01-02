import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    /// The signed-in account's server ID (`user.id` of `GET /api/v1/me`), the author of new
    /// comments (issue #159): upstream refuses a comment whose `author_id` is not the
    /// submitting account. On fixture and demo data, the sample account's invented ID;
    /// `nil` when the server did not report it (then comments can be read, not written).
    @Entry var commentAccountID: String? = nil
}

#if DEBUG && os(iOS)
/// Lets a screen snapshot follow the section's own asynchronous task lookup.
@MainActor
final class SnapshotComments {
    weak var model: TaskCommentsModel?
}

extension EnvironmentValues {
    @Entry var snapshotComments: SnapshotComments? = nil
}
#endif

/// The comments of a task in its detail (issue #159, T7), on iPhone in the detail's form
/// and on the Mac in the inspector's: a section "Comments" with the count, the threads in
/// order (a reply indented under its thread, a deleted comment as "Comment deleted"), and
/// the field for a new comment last. The user's own comments can be deleted (swipe on
/// iPhone, context menu on both); Undo brings one back, as it takes back a new comment.
///
/// Every member of the task's project may comment, viewers included (upstream OpenTodo
/// v1.15.0, docs/sync.md "Comments"). Other members show the name their project's
/// membership list gives (issue #334), "Team member" where it gives none.
struct TaskCommentsSection: View {
    @State private var model: TaskCommentsModel
    #if DEBUG && os(iOS)
    @Environment(\.snapshotComments) private var snapshotComments
    #endif

    @Environment(\.locale) private var locale
    @Environment(\.fixedNow) private var fixedNow
    @Environment(\.scenePhase) private var scenePhase

    /// - Parameter accountID: The author of new comments, the screen's
    ///   `EnvironmentValues.commentAccountID`. It stays for the screen's lifetime: another
    ///   account rebuilds the content.
    init(lists: TaskLists, taskID: TaskID, accountID: String?) {
        _model = State(initialValue: lists.commentsModel(taskID, accountID: accountID))
    }

    var body: some View {
        let strings = CommentThreadText(locale: locale)
        Section {
            if model.threads.isEmpty {
                Text(verbatim: strings.empty)
                    .foregroundStyle(.secondaryTextOnFill)
            }
            // Each comment is a row of the form. "Today" and "Yesterday" are read when the
            // section is drawn: the detail is redrawn with every change of the comments.
            let now = fixedNow ?? Date()
            ForEach(model.threads) { thread in
                ForEach(Array(thread.comments.enumerated()), id: \.element.id) { index, comment in
                    row(comment, isReply: index > 0, now: now, strings: strings)
                }
            }
            CommentComposer(
                text: Binding { model.draft } set: { model.draft = $0 },
                canSend: model.canSend,
                unavailable: CommentThreadText.unavailableReason(
                    task: model.task, accountID: model.accountID, locale: locale),
                notice: model.wasRefused ? strings.refused : nil
            ) {
                Task { await model.send() }
            }
        } header: {
            if model.count > 0 {
                Text(verbatim: "\(strings.heading) (\(model.count))")
            } else {
                Text(verbatim: strings.heading)
            }
        }
        .accessibilityIdentifier("task-comments")
        .task {
            #if DEBUG && os(iOS)
            snapshotComments?.model = model
            #endif
            await model.run()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.keepDraft() }
        }
    }

    @ViewBuilder
    private func row(
        _ comment: TaskComment, isReply: Bool, now: Date, strings: CommentThreadText
    ) -> some View {
        let status: String? =
            switch model.sendStates[comment.id] {
            case .sending: strings.sending
            case .notSent: strings.notSent
            case nil: nil
            }
        // The author's picture or initial before the name, and their role in the task's
        // project after it (issue #397).
        let authorName = model.authorName(of: comment)
        let row = CommentRow(
            comment, isReply: isReply, accountID: model.accountID, memberName: authorName,
            memberRole: TeamText.roleName(model.authorRole(of: comment)), now: now, status: status
        ) {
            if let author = model.authorID(of: comment) {
                PersonAvatar(userID: author, name: authorName, diameter: 20, maximumDiameter: 30)
            }
        }
        if model.canDelete(comment) {
            row
                .contextMenu {
                    Button(role: .destructive) {
                        Task { await model.delete(comment) }
                    } label: {
                        Label(strings.delete, systemImage: "trash")
                    }
                }
                #if os(iOS)
                .swipeActions {
                    Button(role: .destructive) {
                        Task { await model.delete(comment) }
                    } label: {
                        Label(strings.delete, systemImage: "trash")
                    }
                }
                #endif
        } else {
            row
        }
    }
}
