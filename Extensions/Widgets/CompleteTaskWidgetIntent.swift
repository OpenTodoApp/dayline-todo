import AppIntents
import Foundation
import OpenTodoExtensionBridge
import OpenTodoModel

/// The completion circle of a Today widget row (WP-51). Runs in the widget extension: it
/// only queues the completion in the App Group folder for the signed-in account and tells
/// a running app; the app performs it like a list's completion (with the task's open
/// subtasks unless the account keeps them) and sends it. WidgetKit reloads the widget after
/// `perform()`, which then shows the row checked until the app has taken the change in.
///
/// The button carries the account its row was drawn for (issue #60). `perform()` runs when
/// the user taps, which can be after the app opened another account while the old timeline
/// entry was still on screen; the task ID could then name another task. So the completion is
/// queued only while the app's state still names that account (``WidgetCompletion``);
/// otherwise nothing is queued and the reload shows the account that is open now.
///
/// Nothing is queued while no account is signed in, for a button without an account (an
/// entry drawn by an earlier build), or for a task the widget does not show as completable
/// (a repeating series; the widget offers no button for it).
struct CompleteTaskWidgetIntent: AppIntent {
    static let title = LocalizedStringResource("Complete Task", table: "Widgets")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var taskID: String

    /// The account the row was drawn for (``SharedAccount/id``).
    @Parameter(title: LocalizedStringResource("Account", table: "Widgets"))
    var accountID: String?

    /// Which task the row showed where two have the ID (``WidgetTodayContent/Row/namesake``, issue
    /// #81). Without one the app changes no such task.
    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var namesake: String?

    init() {}

    init(row: WidgetTodayContent.Row, account: SharedAccount?) {
        taskID = row.id.rawValue
        accountID = account?.id
        namesake = row.namesake
    }

    func perform() async throws -> some IntentResult {
        guard let container = AppGroup.container,
            case let .success(command) = WidgetCompletion.command(
                taskID: taskID, namesake: namesake, drawnFor: accountID, state: container.readState(),
                lists: container.shownWidgetLists(), at: Date())
        else { return .result() }
        // Another widget may show the task as well, and one of them be behind (issue #128).
        if try container.enqueueCompletion(command) { AppGroup.notifyApp() }
        await TodayWidgetConfiguration.reloadOthers()
        return .result()
    }
}

/// The checked circle of a Today widget row: takes back a completion made in the widget.
/// The completions the app has not taken in yet are removed from the queue, and a reopen is
/// queued for the one it may have taken in already (audit G-3): the row on screen can be
/// of an older timeline entry, and the app can be taking the completion in at this very
/// moment. The app reopens the task once, and only if it was completed no later than the
/// tap (`ExtensionCommandIntake`). Like the completion, only for the account the row was
/// drawn for (``WidgetCompletion/reopen(taskID:namesake:completion:drawnFor:state:queued:at:id:)``).
struct ReopenTaskWidgetIntent: AppIntent {
    static let title = LocalizedStringResource("Mark Task as Not Done", table: "Widgets")
    static let isDiscoverable = false

    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var taskID: String

    /// The account the row was drawn for (``SharedAccount/id``).
    @Parameter(title: LocalizedStringResource("Account", table: "Widgets"))
    var accountID: String?

    /// Which task the row showed where two have the ID (``WidgetTodayContent/Row/namesake``, issue
    /// #81). Without one the app changes no such task.
    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var namesake: String?

    /// The completion that checked the row (``WidgetTodayContent/Row/completion``), which the app may
    /// have taken in since. None in a row drawn by an earlier build: the reopen then goes by its time.
    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var completionID: String?

    /// When that completion was made (`timeIntervalSinceReferenceDate`, so no fraction is lost).
    @Parameter(title: LocalizedStringResource("Task", table: "Widgets"))
    var completedAt: Double?

    init() {}

    init(row: WidgetTodayContent.Row, account: SharedAccount?) {
        taskID = row.id.rawValue
        accountID = account?.id
        namesake = row.namesake
        completionID = row.completion?.id.rawValue
        completedAt = row.completion?.issuedAt.timeIntervalSinceReferenceDate
    }

    private var completion: ExtensionCommand.Reference? {
        guard let completionID, let completedAt else { return nil }
        return ExtensionCommand.Reference(
            id: CommandID(completionID), issuedAt: Date(timeIntervalSinceReferenceDate: completedAt))
    }

    func perform() async throws -> some IntentResult {
        // Only the widget's completions are read, never a share (audit R7). Should they not be
        // readable now, nothing is withdrawn: the reopen queued after them still undoes them.
        guard let container = AppGroup.container,
            case let .success(reopening) = WidgetCompletion.reopen(
                taskID: taskID, namesake: namesake, completion: completion, drawnFor: accountID,
                state: container.readState(), queued: container.queuedCompletions().commands ?? [], at: Date())
        else { return .result() }
        try container.enqueueReopening(reopening)
        AppGroup.notifyApp()
        await TodayWidgetConfiguration.reloadOthers()
        return .result()
    }
}
