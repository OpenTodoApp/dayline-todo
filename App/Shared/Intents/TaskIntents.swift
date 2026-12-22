import AppIntents
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

// Siri, Shortcuts and the Action Button beyond capture (WP-50, issue #28; docs/design.md,
// "Capture" › Shortcuts and Siri): Complete Task, Open Today and Open Inbox. Like Add Task
// they use the account's repository (``QuickAddIntentBridge``), read only the local copy
// and write only through the repository's commands, never to the API. While signed out
// they fail with "You're not signed in" and nothing is kept for a later account.
// The logic that is not AppIntents API is in OpenTodoFeatures (Intents), tested on Linux.
//
// What a shortcut stores names its owner (issues #54 and #60): a task's entity ID is the
// task with the account it was picked in (`TaskRef.intentIdentifier`), and Reopen and Undo
// carry the owner of the repository the completion was written to. An intent only acts
// while that owner's repository is the one the intents use; a task of another account, and
// a bare ID stored by an earlier build, is never looked up (`IntentRouting`).
//
// Complete Task is an explicit action of the Shortcuts app only (owner decision 2026-12-12,
// issue #400): it is not an App Shortcut (`OpenTodoShortcuts`), so it has no Siri phrase,
// its tasks are never offered as Spotlight results or Siri suggestions, and nothing donates
// it. A task found in Spotlight only ever opens (`View.opensSpotlightResults()`).

/// A task to pick in Shortcuts and Siri: its title, and its project's name below it.
struct TaskEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Task", table: "Intents"))
    static let defaultQuery = TaskEntityQuery()

    /// The task with its owner (``TaskRef/intentIdentifier``), never the bare task ID.
    let id: String
    let title: String
    let projectName: String?

    let accountName: String?

    init(_ summary: TaskSummary, owner: RouteOwner, accountName: String? = nil) {
        self.accountName = accountName
        id = TaskRef(summary.id, owner: owner).intentIdentifier
        title = summary.title
        projectName = summary.projectName
    }

    var displayRepresentation: DisplayRepresentation {
        let subtitle = [accountName, projectName].compactMap { $0 }.joined(separator: " · ")
        if !subtitle.isEmpty {
            return DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
        }
        return DisplayRepresentation(title: "\(title)")
    }
}

/// Finds tasks in the local copy (``TaskShortcutQuery``): suggestions are Today and the
/// Inbox; typing searches like the app's Search.
struct TaskEntityQuery: EntityStringQuery {
    /// Only tasks picked in the account that is open now: a task of another account, or a
    /// bare ID stored by an earlier build, is not found (and never looked up).
    func entities(for identifiers: [TaskEntity.ID]) async throws -> [TaskEntity] {
        await Self.choices(from: .shared) { target in
            let ids = IntentRouting.tasks(identifiers, for: target.owner)
            return await TaskShortcutQuery.tasks(for: ids, in: target.repository)
        }
    }

    func entities(matching string: String) async throws -> [TaskEntity] {
        await Self.choices(from: .shared) { target in
            await TaskShortcutQuery.openTasks(matching: string, in: target.repository)
        }
    }

    func suggestedEntities() async throws -> [TaskEntity] {
        await Self.choices(from: .shared) { target in
            await TaskShortcutQuery.suggestedTasks(in: target.repository)
        }
    }

    /// Shortcuts can save or share a picker result. Use the same address-free name as
    /// Add Task, and recheck the account and lock state after every lookup.
    @MainActor
    static func choices(
        from bridge: QuickAddIntentBridge, load: @MainActor (IntentTarget) async -> [TaskSummary]
    ) async -> [TaskEntity] {
        await bridge.visibleEntities { target in
            let tasks = await load(target)
            let name = bridge.accountName(of: target)?.saved
            return tasks.map { TaskEntity($0, owner: target.owner, accountName: name) }
        }
    }
}

/// Completes a task without opening the app, with its open subtasks unless the account
/// keeps them (as in the lists). Its result says "Completed “Buy milk”." (without the title
/// when that is end-to-end encrypted) and offers **Reopen**, which takes back exactly what
/// this run completed (issue #420). The system's Undo, where it offers one, does the same.
///
/// Only an action in the Shortcuts app (issue #400): never an App Shortcut, never donated.
struct CompleteTaskIntent: UndoableIntent {
    static let title = LocalizedStringResource("Complete Task", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Marks a task in OpenTodo as done.", table: "Intents"))
    static let supportedModes: IntentModes = .background
    /// Only on an unlocked device: it names tasks of the account and changes them.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(
        title: LocalizedStringResource("Task", table: "Intents"),
        requestValueDialog: IntentDialog(LocalizedStringResource("Which task?", table: "Intents")))
    var task: TaskEntity

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let bridge = QuickAddIntentBridge.shared
        let (target, outcome) = try await Self.complete(task.id, through: bridge)
        // The reply names the task only where the policy shows the account's content.
        let namesTask = !bridge.isDeviceLocked() && bridge.showsContent(of: target)
        let accountName = bridge.accountName(of: target)?.saved
        switch outcome {
        case .completed, .partiallyCompleted:
            guard var receipt = CompletionReceipt(outcome, owner: target.owner) else {
                throw TaskIntentError.notStored
            }
            // Also keeps the title out of the Reopen button's stored parameter.
            if !namesTask { receipt.title = nil }
            AppIntentBridge.shared.syncAfterWrite(to: target)
            let undoTarget = CompletionUndoTarget(target: target, commands: receipt.commands)
            undoManager?.registerUndo(withTarget: undoTarget) { target in
                target.undo()
            }
            undoManager?.setActionName(String(localized: "Complete Task", table: "Intents"))
            // Subtasks that could not be stored stay open, and the result says so (issue #37).
            let text =
                if case .partiallyCompleted = outcome {
                    TaskIntentText.partiallyCompleted(receipt.title)
                } else {
                    TaskIntentText.completed(receipt.title)
                }
            return .result(
                dialog: IntentDialog(text),
                view: CompleteTaskSnippet(text: text, accountName: accountName, reopen: ReopenTaskIntent(receipt)))
        case let .alreadyCompleted(title):
            let text = TaskIntentText.alreadyCompleted(namesTask ? CompletionReceipt.visibleTitle(title) : nil)
            return .result(
                dialog: IntentDialog(text), view: CompleteTaskSnippet(text: text, accountName: accountName, reopen: nil)
            )
        case .repeats:
            throw TaskIntentError.repeats
        case .needsConnection:
            throw TaskIntentError.needsConnection
        case .notFound:
            throw TaskIntentError.notFound
        case .notStored:
            throw TaskIntentError.notStored
        case .refused:
            throw TaskIntentError.accountUnavailable
        }
    }

    /// Completes the task `identifier` names (``TaskEntity/id``) in the account it was picked
    /// in, or throws why nothing was looked up. The target is read once: everything uses its
    /// repository, and never the one of an account that opens meanwhile (issue #60).
    @MainActor
    static func complete(
        _ identifier: String, through bridge: QuickAddIntentBridge
    ) async throws -> (target: IntentTarget, outcome: CompleteTaskOutcome) {
        let target = try await bridge.requiredTarget()
        guard case let .success(taskID) = IntentRouting.task(identifier, for: target.owner) else {
            throw TaskIntentError.taskUnavailable
        }
        // Issue #81: nothing is written while the account is locked or its state unknown.
        // Asked again once the task was read: the account can change or lock meanwhile.
        try bridge.requireWrites(in: target)
        let outcome = await CompleteTaskAction.complete(
            taskID, in: target.repository, mayWrite: { bridge.allowsWrites(in: target) })
        return (target, outcome)
    }
}

/// What Complete Task and Reopen say. A title that must not be shown (end-to-end
/// encrypted, ``CompletionReceipt/visibleTitle(_:)``) gets the text without it.
enum TaskIntentText {
    static func completed(_ title: String?) -> LocalizedStringResource {
        if let title { return LocalizedStringResource("Completed “\(title)”.", table: "Intents") }
        return LocalizedStringResource("Task completed.", table: "Intents")
    }

    static func partiallyCompleted(_ title: String?) -> LocalizedStringResource {
        if let title {
            return LocalizedStringResource(
                "Completed “\(title)”, but not every subtask could be saved. Those stay open.", table: "Intents")
        }
        return LocalizedStringResource(
            "Task completed, but not every subtask could be saved. Those stay open.", table: "Intents")
    }

    static func alreadyCompleted(_ title: String?) -> LocalizedStringResource {
        if let title { return LocalizedStringResource("“\(title)” is already completed.", table: "Intents") }
        return LocalizedStringResource("That task is already completed.", table: "Intents")
    }

    static func reopened(_ title: String?) -> LocalizedStringResource {
        if let title { return LocalizedStringResource("Reopened “\(title)”.", table: "Intents") }
        return LocalizedStringResource("Task reopened.", table: "Intents")
    }

    static func alreadyReopened(_ title: String?) -> LocalizedStringResource {
        if let title { return LocalizedStringResource("“\(title)” is already open again.", table: "Intents") }
        return LocalizedStringResource("That task is already open again.", table: "Intents")
    }
}

/// Complete Task's result: what happened, and Reopen under it after a completion.
struct CompleteTaskSnippet: View {
    let text: LocalizedStringResource
    let accountName: String?
    /// `nil` when nothing was completed (the task was done already).
    let reopen: ReopenTaskIntent?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(text)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .accessibilityHidden(true)
            }
            if let accountName {
                Text(verbatim: accountName)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let reopen {
                Button(intent: reopen) {
                    Label {
                        Text("Reopen", tableName: "Intents")
                    } icon: {
                        Image(systemName: "arrow.uturn.backward.circle")
                    }
                }
                .accessibilityIdentifier("complete-task-reopen")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// The Reopen button of Complete Task's result (issue #420): takes back exactly what that
/// run completed, as the app's Undo would. A repeating task goes back to the occurrence
/// that was completed. Not an action of its own in the Shortcuts app.
struct ReopenTaskIntent: AppIntent {
    static let title = LocalizedStringResource("Reopen Task", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Reopens the task that Complete Task just completed.", table: "Intents"))
    static let isDiscoverable = false
    static let supportedModes: IntentModes = .background
    /// As ``CompleteTaskIntent``: its button can still be on screen when the device locks.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The IDs of what the completion wrote (``CompletionReceipt/commandValues``).
    @Parameter(title: LocalizedStringResource("Completion", table: "Intents"))
    var commands: [String]

    /// The title the result may name; `nil` for the text without it.
    @Parameter(title: LocalizedStringResource("Task", table: "Intents"))
    var taskTitle: String?

    /// Whose repository the completion was written to (``CompletionReceipt/ownerValue``).
    /// The button reopens only there; without it (a result an earlier build showed) it
    /// reopens nothing.
    @Parameter(title: LocalizedStringResource("Account", table: "Intents"))
    var owner: String?

    init() {}

    init(_ receipt: CompletionReceipt) {
        commands = receipt.commandValues
        taskTitle = receipt.title
        owner = receipt.ownerValue
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bridge = QuickAddIntentBridge.shared
        let target = try await bridge.requiredTarget()
        // The result can still be on screen after the account changed: its commands are
        // then another account's, and are never looked up here.
        guard case let .success(ids) = IntentRouting.reopening(commands, storedOwner: owner, for: target.owner)
        else { throw TaskIntentError.notReopened }
        // Issue #81: nothing is written while the account is locked or its state unknown.
        try bridge.requireWrites(in: target)
        let outcome = await CompleteTaskAction.reopen(ids, in: target.repository)
        // A title stored by an earlier result is named only where the policy allows it.
        let title = bridge.showsContent(of: target) ? taskTitle : nil
        switch outcome {
        case .reopened:
            AppIntentBridge.shared.syncAfterWrite(to: target)
            return .result(dialog: IntentDialog(TaskIntentText.reopened(title)))
        case .alreadyReopened:
            return .result(dialog: IntentDialog(TaskIntentText.alreadyReopened(title)))
        case .failed:
            throw TaskIntentError.notReopened
        }
    }
}

/// What the system's Undo after Complete Task reverts: the completion in the repository it
/// was written to, and only while that is still the one the intents use (issue #60). After
/// a sign-out or an account switch the Undo does nothing: the account's repository is
/// closed, and the commands are never looked up in another's.
@MainActor
private final class CompletionUndoTarget {
    let target: IntentTarget
    let commands: [CommandID]

    init(target: IntentTarget, commands: [CommandID]) {
        self.target = target
        self.commands = commands
    }

    func undo() {
        let (target, commands) = (target, commands)
        Task {
            // Asked when it runs: the account can change before. Issue #81: not while the
            // account is locked or its state unknown.
            guard QuickAddIntentBridge.shared.allowsWrites(in: target) else { return }
            await CompleteTaskAction.undo(commands, in: target.repository)
            AppIntentBridge.shared.syncAfterWrite(to: target)
        }
    }
}

/// Opens the app on Today.
struct OpenTodayIntent: AppIntent {
    static let title = LocalizedStringResource("Open Today", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Opens OpenTodo on Today.", table: "Intents"))
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try await QuickAddIntentBridge.shared.requiredTarget()
        AppIntentBridge.shared.request(.today)
        return .result()
    }
}

/// Opens the app on the Inbox.
struct OpenInboxIntent: AppIntent {
    static let title = LocalizedStringResource("Open Inbox", table: "Intents")
    static let description = IntentDescription(
        LocalizedStringResource("Opens OpenTodo on the Inbox.", table: "Intents"))
    static let supportedModes: IntentModes = .foreground

    @MainActor
    func perform() async throws -> some IntentResult {
        _ = try await QuickAddIntentBridge.shared.requiredTarget()
        AppIntentBridge.shared.request(.inbox)
        return .result()
    }
}

extension QuickAddIntentBridge {
    /// ``readyTarget()``, or the reason there is none: no account is signed in
    /// (``TaskIntentError/signedOut``), or the signed-in account's data can't be opened right
    /// now (``TaskIntentError/accountUnavailable``, December 2026 audit, D-3), also when
    /// another account opened while the intent waited (issue #60).
    func requiredTarget() async throws -> IntentTarget {
        if let target = await readyTarget() { return target }
        let isSignedIn = isAccountDataPending?() == true || intentTarget != nil
        throw isSignedIn ? TaskIntentError.accountUnavailable : TaskIntentError.signedOut
    }
}

/// Why a task intent did nothing.
enum TaskIntentError: Error, CustomLocalizedStringResourceConvertible {
    /// No account is signed in: nothing is stored or kept for later.
    case signedOut
    /// An account is signed in, but its data can't be opened right now: its database
    /// failed to open, or the device has not been unlocked since it restarted. Not "signed
    /// out" (D-3).
    case accountUnavailable
    case notFound
    /// A repeating task without a date: it has no occurrence to complete (issue #221).
    case repeats
    /// A repeating task while the server can't be reached: its occurrence is completed
    /// there (issue #221).
    case needsConnection
    case notStored
    /// Reopen could not take the completion back (it is unknown to this account, or the
    /// change could not be stored).
    case notReopened
    /// The shortcut's task was picked in another account, or by a build that did not store
    /// whose task it is (issue #60): it is never looked up in the open account.
    case taskUnavailable

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .signedOut:
            LocalizedStringResource("You're not signed in. Open OpenTodo and sign in first.", table: "Intents")
        case .accountUnavailable:
            LocalizedStringResource(
                "Dayline can't open your tasks right now. Open Dayline and try again.", table: "Intents")
        case .notFound:
            LocalizedStringResource("That task isn't in OpenTodo anymore.", table: "Intents")
        case .repeats:
            LocalizedStringResource(
                "This repeating task has no date. Complete it in the OpenTodo web app.", table: "Intents")
        case .needsConnection:
            LocalizedStringResource(
                "Completing a repeating task needs a connection to your server. Try again when you're online.",
                table: "Intents")
        case .notStored:
            LocalizedStringResource("Couldn't complete the task. Open OpenTodo and try again.", table: "Intents")
        case .taskUnavailable:
            LocalizedStringResource(
                "That task is in another account or was picked in an older version. Pick the task again.",
                table: "Intents")
        case .notReopened:
            LocalizedStringResource("Couldn't reopen the task. Open OpenTodo and try again.", table: "Intents")
        }
    }
}
