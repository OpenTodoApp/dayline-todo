import AppIntents
import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository

// Capture from Shortcuts, Siri and Spotlight (docs/design.md, "Capture", later
// surfaces). Both intents go through the Repository exactly like Quick Add. On the
// Mac, users can give any shortcut a global keyboard shortcut in the Shortcuts app.
// "Start Ramble" is not here: it belongs to Ramble (WP-52).

/// Adds a task without opening the app: a title, optionally a project and a due
/// date with or without a time (``ShortcutDue``). Answers "Added “Buy milk” to the Inbox.",
/// or with the project and the due it resolved: "Added “Buy milk” to Errands for Friday,
/// 18 December 2026 at 09:00." (``answer(title:destination:account:due:)``). While several
/// accounts are signed in it also says in which one: "… to Errands in the “Work” account."
/// (issue #60).
///
/// While the device is locked (audit R4) it still adds, but says nothing the person at the
/// device did not just say or the shortcut did not already show: no project's or account's name
/// ("Added “Buy milk” for Friday …", ``Destination/unnamedProject``), and the project picker
/// offers no projects (``ProjectEntityQuery/suggestions(from:)``).
///
/// Without a project the task goes to the Inbox chosen as Default for New Tasks, also to one of an
/// account that is not open, and also while no account is. Where nothing says which Inbox is meant
/// it asks, or says what to set, and never picks one (``destination(of:for:through:ask:)``). A task
/// that waits until that account's server can confirm the Inbox is not called added, and the
/// answer names nothing.
///
/// In an encrypted account (issue #81) it adds only while the session and the device are
/// unlocked, and says "Task added.": the answer can stay on screen, in Siri's history or in
/// the next action of the shortcut after the account is locked again.
struct AddTaskIntent: AppIntent {
    static let title = LocalizedStringResource("Add Task", table: "QuickAdd")
    static let description = IntentDescription(
        LocalizedStringResource("Adds a task to Dayline without opening the app.", table: "QuickAdd"))
    static let openAppWhenRun = false
    /// Also while the device is locked, like capture with Siri anywhere: it only adds, and
    /// its answer then repeats only what was said, never a project's name (audit R4).
    static let authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(
        title: LocalizedStringResource("Title", table: "QuickAdd"),
        requestValueDialog: IntentDialog(LocalizedStringResource("What's the task?", table: "QuickAdd")))
    var taskTitle: String

    @Parameter(title: LocalizedStringResource("Project", table: "QuickAdd"))
    var project: ProjectEntity?

    @Parameter(title: LocalizedStringResource("Due Date", table: "QuickAdd"))
    var dueDate: Date?

    /// Whether the due date's time counts (issue #43). Unset, as in shortcuts made before
    /// it existed, a date at the start of its day is all-day and any other time is kept
    /// (``ShortcutDue``); set, it says so explicitly, also for a task at midnight.
    @Parameter(
        title: LocalizedStringResource("Include Time", table: "QuickAdd"),
        description: LocalizedStringResource(
            "Keep the due date's time, also midnight. Off adds the task for the whole day.", table: "QuickAdd"))
    var includesTime: Bool?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let bridge = QuickAddIntentBridge.shared
        let due = dueDate.map { ShortcutDue.due(for: $0, includesTime: includesTime) }
        let added = try await Self.add(taskTitle, to: project?.id, due: due, through: bridge) { page in
            try await askForInbox(page)
        }
        // Launched in the background for Siri or the Action Button: send it before the
        // system suspends the app (WP-50).
        AppIntentBridge.shared.syncAfterWrite(to: added.target)
        return .result(dialog: IntentDialog(Self.answer(for: added, through: bridge)))
    }

    /// What Add Task stored.
    struct Added {
        /// Where it was stored, or will be once it no longer waits (``isWaiting``).
        let target: IntentTarget
        let draft: TaskDraft
        /// The project's name as the account has it now; `nil` in the Inbox.
        let projectName: String?
        /// Whether the account withheld its content when the task was stored (issue #81): the
        /// answer then repeats nothing of it, whatever is open by the time it is given.
        var withholdsContent = false
        /// Whether the task went to an account that was not open.
        var isInClosedAccount = false
        /// Whether the task is in no list yet, but waits on this device until the account's server
        /// can confirm the Inbox (``IntentCaptureReceipt/isWaiting``).
        var isWaiting = false
    }

    /// Shows one page of Inboxes and returns the answer, `nil` for none.
    typealias InboxQuestion = @MainActor (InboxChoicePage) async throws -> InboxChoicePage.Answer?

    /// Stores the task, or throws why it did not. With a project it goes to that project in the
    /// account that is open when the intent starts. With one picked in another account nothing
    /// is stored: the task never goes to the open account's Inbox, or to its project with the
    /// same ID, instead (issue #60). Nor does it go to a project that another owner has under the
    /// same ID since a server restore (issue #81, ``IntentTarget/create(_:)``). Without a project see
    /// ``destination(of:for:through:ask:)``.
    ///
    /// - Parameter ask: Asks on screen which Inbox is meant. Without it that is refused.
    @MainActor
    static func add(
        _ title: String, to projectIdentifier: String?, due: Due?, through bridge: QuickAddIntentBridge,
        ask: InboxQuestion? = nil
    ) async throws -> Added {
        // Signed out: no account to keep the task in. Signed in, but its data can't be
        // opened right now: Siri says that instead (December 2026 audit, D-3).
        let target: IntentTarget
        let start = bridge.moment
        do {
            target = try await bridge.requiredTarget()
        } catch {
            let draft = TaskDraft(title: title, due: due)
            guard draft.canSave else { throw AddTaskIntentError.emptyTitle }
            // Another account may still be signed in (issue #60).
            guard projectIdentifier == nil, let capture = bridge.capture, bridge.hasNoOpenAccount(since: start),
                let added = try await store(
                    draft, of: capture, for: nil, through: bridge, while: { bridge.hasNoOpenAccount(since: start) },
                    in: { try await destinationWithoutOpenAccount(of: capture, through: bridge, ask: ask) })
            else { throw error }
            return added
        }
        // A project picked in another account (or stored without one by an earlier build)
        // is never looked up here, where another project can have its ID (issue #60).
        var projectID: ProjectID?
        if let projectIdentifier {
            guard case let .success(id) = IntentRouting.project(projectIdentifier, for: target.owner) else {
                throw AddTaskIntentError.projectUnavailable
            }
            projectID = id
        } else if let capture = bridge.capture {
            let draft = TaskDraft(title: title, due: due)
            guard draft.canSave else { throw AddTaskIntentError.emptyTitle }
            // `nil`: the open account as with a single one, which the rest of this does.
            let added = try await store(
                draft, of: capture, for: target, through: bridge, while: { target.isSame(as: bridge.intentTarget) },
                in: { try await destination(of: capture, for: target, through: bridge, ask: ask) })
            if let added { return added }
        }
        // Issue #81: nothing is stored while the account is locked or its state unknown.
        try await bridge.requireVerifiedWrites(in: target)
        var projectName: String?
        if let projectID {
            // A saved shortcut can outlive its project: it is archived or gone by now.
            let projects = try? await target.repository.unscoped.currentProjects()
            // The account can change or lock while the local copy is read.
            try bridge.requireWrites(in: target)
            guard let projects else { throw AddTaskIntentError.notSaved }
            guard let project = ProjectDestinations.projects(in: projects).first(where: { $0.id == projectID }) else {
                throw AddTaskIntentError.projectUnavailable
            }
            if bridge.isEncrypted(target) {
                // Dayline asks in a window before the members of a shared project get
                // unencrypted text. Without one the task stays unsaved, and nothing waits.
                let team = await target.repository.currentTeam()
                try bridge.requireWrites(in: target)
                guard !team.sharesTasks(of: projectID, in: projects) else { throw AddTaskIntentError.notSaved }
            }
            projectName = project.name
        }
        let draft = TaskDraft(title: title, due: due, projectID: projectID)
        guard draft.canSave else { throw AddTaskIntentError.emptyTitle }
        let withholdsContent = bridge.withholdsContent(of: target)
        do {
            // Refuses a project that another owner has since a server restore (issue #81).
            try await target.create(draft)
        } catch {
            throw AddTaskIntentError.notSaved
        }
        return Added(target: target, draft: draft, projectName: projectName, withholdsContent: withholdsContent)
    }

    /// The Inboxes there are, with the default they were read for. Neither is there where there is
    /// nothing to choose.
    @MainActor
    private static func options(
        of capture: IntentCapture, for target: IntentTarget?
    ) async throws -> (IntentCaptureOptions, IntentCaptureDefault)? {
        while true {
            let preference = capture.preference()
            let options: IntentCaptureOptions?
            do {
                options = try await capture.options(target, preference)
            } catch {
                throw AddTaskIntentError.notSaved
            }
            // The user may have changed it meanwhile.
            guard capture.preference() == preference else { continue }
            return options.map { ($0, preference) }
        }
    }

    /// The Inbox a task without a project goes to while several accounts are signed in, or a
    /// default was set (issue #60): the default, exactly, whichever account is open; else the only
    /// one there is, if it is the open account's (``IntentCaptureOptions/route(for:)``); else the
    /// one the user picks now. A default whose account or workspace can't be used is never
    /// replaced silently.
    ///
    /// - Returns: `nil` for the open account's own Inbox as Add Task always used it: with a
    ///   single account and no default, and in a protected one (issue #81), whose session decides
    ///   afterwards.
    /// - Throws: ``AddTaskIntentError/destinationRequired`` where nobody can be asked, and
    ///   ``AddTaskIntentError/noDestinationChosen`` without an answer.
    @MainActor
    private static func destination(
        of capture: IntentCapture, for target: IntentTarget, through bridge: QuickAddIntentBridge, ask: InboxQuestion?
    ) async throws -> IntentInbox? {
        guard let (options, preference) = try await options(of: capture, for: target) else { return nil }
        switch options.route(for: preference) {
        case let .store(.inbox(inbox)):
            return inbox
        case .store(.openProtectedAccount):
            return nil
        case let .ask(destinations):
            // While the open account can't be used, no other one is offered in its place.
            try await bridge.requireVerifiedWrites(in: target)
            guard !destinations.isEmpty else { throw AddTaskIntentError.notSaved }
            let nobodyToAsk: AddTaskIntentError =
                options.isSingleAccount ? .defaultRequired : .destinationRequired
            switch try await pick(from: destinations, through: bridge, ask: ask, orThrow: nobodyToAsk) {
            case let .inbox(inbox): return inbox
            case .openProtectedAccount: return nil
            }
        }
    }

    /// ``destination(of:for:through:ask:)`` while no account is open but others are signed in: the
    /// default, exactly, or the one the user picks now. A single Inbox is not the obvious one
    /// then. While an account is chosen whose data can't be opened, only the default counts: no
    /// other account is offered in its place.
    ///
    /// - Returns: `nil` when there is none; the intent then says why no account is open.
    @MainActor
    private static func destinationWithoutOpenAccount(
        of capture: IntentCapture, through bridge: QuickAddIntentBridge, ask: InboxQuestion?
    ) async throws -> IntentInbox? {
        guard let (options, preference) = try? await options(of: capture, for: nil) else { return nil }
        switch options.route(for: preference) {
        case let .store(.inbox(inbox)):
            return inbox
        case .store(.openProtectedAccount):
            return nil
        case let .ask(destinations):
            guard bridge.isAccountDataPending?() != true, !destinations.isEmpty, ask != nil, bridge.mayAskForInbox
            else { return nil }
            let picked = try await pick(
                from: destinations, through: bridge, ask: ask, orThrow: AddTaskIntentError.noDestinationChosen)
            guard case let .inbox(inbox) = picked else { return nil }
            return inbox
        }
    }

    /// Asks on screen which of `destinations` is meant.
    /// - Throws: `nobodyToAsk` where nobody can be asked, and
    ///   ``AddTaskIntentError/noDestinationChosen`` without an answer.
    @MainActor
    private static func pick(
        from destinations: [IntentDestination], through bridge: QuickAddIntentBridge, ask: InboxQuestion?,
        orThrow nobodyToAsk: AddTaskIntentError
    ) async throws -> IntentDestination {
        guard let ask, bridge.mayAskForInbox else { throw nobodyToAsk }
        for page in InboxChoicePage.pages(
            of: destinations, avoiding: otherChoices, label: { Self.label(of: $0, through: bridge) })
        {
            guard bridge.mayAskForInbox else { throw nobodyToAsk }
            // Reported as encrypted while the page before was on screen: no other page names it.
            let namesReported = page.rows.contains { row in
                if case let .inbox(inbox) = row.destination { bridge.isReported(inbox.id.owner) } else { false }
            }
            guard !namesReported else { throw AddTaskIntentError.notSaved }
            switch try await ask(page) {
            case let .destination(destination)?: return destination
            case .more?: continue
            case nil: throw AddTaskIntentError.noDestinationChosen
            }
        }
        throw AddTaskIntentError.noDestinationChosen
    }

    /// Stores `draft` in the Inbox that `destination` gives and nowhere else. The account session
    /// checks the account, its access and the workspace again, the latter with the account's
    /// server. When that says the workspace is gone, `destination` is asked once more: by then the
    /// Inbox is no longer among those there are, so the user picks another one.
    /// - Parameters:
    ///   - target: The open account; `nil` while none is.
    ///   - isUnchanged: Whether the account the intent started with is still open, or still none.
    /// - Returns: `nil` when `destination` gives none.
    @MainActor
    private static func store(
        _ draft: TaskDraft, of capture: IntentCapture, for target: IntentTarget?,
        through bridge: QuickAddIntentBridge, while isUnchanged: @escaping @MainActor () -> Bool,
        in destination: @MainActor () async throws -> IntentInbox?
    ) async throws -> Added? {
        for _ in 1...2 {
            guard let inbox = try await destination() else { return nil }
            let open = target.flatMap { $0.owner == inbox.id.owner ? $0 : nil }
            do {
                let receipt = try await capture.store(draft, inbox, target) {
                    open.map { bridge.allowsWrites(in: $0) } ?? isUnchanged()
                }
                return Added(
                    target: receipt.target, draft: draft, projectName: nil,
                    withholdsContent: open.map { bridge.withholdsContent(of: $0) } ?? false,
                    isInClosedAccount: open == nil, isWaiting: receipt.isWaiting)
            } catch let error as IntentCaptureUnavailable where error.isInboxGone {
                continue
            } catch {
                throw AddTaskIntentError.notSaved
            }
        }
        throw AddTaskIntentError.notSaved
    }

    /// "Work · Personal", or the account alone where its server has no workspaces. A protected
    /// account is not named.
    @MainActor
    private static func label(of destination: IntentDestination, through bridge: QuickAddIntentBridge) -> String {
        switch destination {
        case let .inbox(inbox):
            let account = bridge.accountNames?(inbox.id.owner)?.spoken ?? String(localized: "Inbox", table: "Intents")
            return inbox.workspace.map { WorkspaceText.title(of: $0, on: account) } ?? account
        case .openProtectedAccount:
            return String(localized: "The account open in Dayline", table: "QuickAdd")
        }
    }

    /// The question for one page: its Inboxes, More while others follow, and Cancel. The system
    /// answers with an option's text (``InboxChoicePage/answer(_:among:)``).
    private func askForInbox(_ page: InboxChoicePage) async throws -> InboxChoicePage.Answer? {
        var options: [IntentChoiceOption] = []
        for row in page.rows {
            options.append(IntentChoiceOption(title: LocalizedStringResource("\(row.label)")))
        }
        if page.hasMore { options.append(IntentChoiceOption(title: Self.more)) }
        options.append(.cancel)
        var shown: [String] = []
        for option in options { shown.append(String(localized: option.title)) }
        let chosen = try await requestChoice(
            between: options,
            dialog: IntentDialog(LocalizedStringResource("Which Inbox should the task go to?", table: "QuickAdd")))
        return page.answer(String(localized: chosen.title), among: shown)
    }

    private static var more: LocalizedStringResource { LocalizedStringResource("More", table: "Intents") }

    /// The texts of the question's own options, which no Inbox may have.
    private static var otherChoices: Set<String> {
        [String(localized: more), String(localized: IntentChoiceOption.cancel.title)]
    }

    /// What Add Task says about `added`. Once another account is open, neither a project nor
    /// "the Inbox" is named: it would be taken for that account's. While several accounts are
    /// signed in, the one it went to is named wherever its project may be (issue #60). An
    /// encrypted account's answer names nothing, not even the title (issue #81), nor does the one of an
    /// account that was reported as encrypted by the time it is given. An account that
    /// was not open is named with its Inbox, or the answer leaves out where the task is. A task that
    /// waits (``Added/isWaiting``) is never called added, and its answer names nothing.
    @MainActor
    static func answer(for added: Added, through bridge: QuickAddIntentBridge) -> LocalizedStringResource {
        if added.isWaiting {
            return LocalizedStringResource(
                "The task is waiting on this device until Dayline can check the Inbox.", table: "QuickAdd")
        }
        if added.withholdsContent || bridge.isReported(added.target.owner) {
            return LocalizedStringResource("Task added.", table: "QuickAdd")
        }
        let (title, due) = (added.draft.trimmedTitle, added.draft.due)
        if added.isInClosedAccount {
            let account = bridge.closedAccountName(of: added.target.owner)
            return answer(
                title: title, destination: account == nil ? .unnamedProject : .inbox, account: account, due: due)
        }
        guard added.target.isSame(as: bridge.intentTarget) else {
            return answer(title: title, destination: .unnamedProject, due: due)
        }
        let mayName = bridge.mayNameProject(in: added.target)
        return answer(
            title: title, destination: destination(projectName: added.projectName, mayNameProject: mayName),
            account: mayName ? bridge.accountName(of: added.target)?.spoken : nil, due: due)
    }

    /// Where Add Task says the task went.
    enum Destination: Hashable {
        case inbox
        case project(String)
        /// A project that is not named: the device is locked (audit R4). Also any place in an
        /// account that is not open any more.
        case unnamedProject
    }

    /// The project's name only while the device is unlocked (audit R4): on a locked device
    /// Siri would read the account's project name to whoever holds it. An encrypted name is
    /// said as its placeholder, never as the stored value (issue #32).
    static func destination(projectName: String?, mayNameProject: Bool) -> Destination {
        guard let projectName else { return .inbox }
        return mayNameProject ? .project(StructureNamePresentation.text(.project, projectName)) : .unnamedProject
    }

    /// ``answer(title:destination:account:due:)`` with the project's name, if any.
    static func answer(title: String, projectName: String?, due: Due?) -> LocalizedStringResource {
        answer(
            title: title,
            destination: projectName.map { .project(StructureNamePresentation.text(.project, $0)) } ?? .inbox, due: due)
    }

    /// What Add Task says once the task is stored: the project the shortcut names and the
    /// day and time it resolved, so a time that was not meant is heard at once. The due is
    /// said with a project too (December 2026 audit, D-4: it was left out). A project that is
    /// not named is not called the Inbox either, and its account is not named.
    ///
    /// - Parameter account: The account's name while several are signed in, else `nil`.
    static func answer(
        title: String, destination: Destination, account: String? = nil, due: Due?
    ) -> LocalizedStringResource {
        switch (destination, account, due.flatMap { ShortcutDue.text(for: $0) }) {
        case let (.project(project), account?, when?):
            LocalizedStringResource(
                "Added “\(title)” to \(project) in the “\(account)” account for \(when).", table: "QuickAdd")
        case let (.project(project), account?, nil):
            LocalizedStringResource(
                "Added “\(title)” to \(project) in the “\(account)” account.", table: "QuickAdd")
        case let (.inbox, account?, when?):
            LocalizedStringResource(
                "Added “\(title)” to the Inbox in the “\(account)” account for \(when).", table: "QuickAdd")
        case let (.inbox, account?, nil) where due == nil:
            LocalizedStringResource("Added “\(title)” to the Inbox in the “\(account)” account.", table: "QuickAdd")
        case let (.project(project), nil, when?):
            LocalizedStringResource("Added “\(title)” to \(project) for \(when).", table: "QuickAdd")
        case let (.project(project), nil, nil):
            LocalizedStringResource("Added “\(title)” to \(project).", table: "QuickAdd")
        case let (.inbox, nil, when?), let (.unnamedProject, _, when?):
            LocalizedStringResource("Added “\(title)” for \(when).", table: "QuickAdd")
        case (.inbox, nil, nil) where due == nil:
            LocalizedStringResource("Added “\(title)” to the Inbox.", table: "QuickAdd")
        case (.inbox, _, nil), (.unnamedProject, _, nil):
            // A due that can't be said, or a project that is not named.
            LocalizedStringResource("Added “\(title)”.", table: "QuickAdd")
        }
    }
}

enum AddTaskIntentError: Error, CustomLocalizedStringResourceConvertible {
    case emptyTitle
    case notSaved
    /// The shortcut's project was picked in another account, or by a build that did not
    /// store whose project it is (issue #60), or it is archived or gone by now.
    case projectUnavailable
    /// Several Inboxes, or a default that can't be used, and nobody to ask: the device is locked
    /// (issue #60). It says what to set and names no account.
    case destinationRequired
    /// ``destinationRequired`` with a single account left, where Combined Lists is not there: its
    /// Default for New Tasks was lost, or is another workspace that can't be used.
    case defaultRequired
    /// The question which Inbox is meant ended without an answer.
    case noDestinationChosen

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyTitle:
            LocalizedStringResource("The task needs a title.", table: "QuickAdd")
        case .projectUnavailable:
            LocalizedStringResource(
                "That project is in another account or was picked in an older version. Pick the project again.",
                table: "QuickAdd")
        case .destinationRequired:
            LocalizedStringResource(
                "The task needs a destination. Set Default for New Tasks in Combined Lists, or pick a project.",
                table: "QuickAdd")
        case .defaultRequired:
            LocalizedStringResource(
                "The task needs a destination. Set Default for New Tasks in Dayline’s settings, or pick a project.",
                table: "QuickAdd")
        case .noDestinationChosen:
            LocalizedStringResource("No task was added.", table: "QuickAdd")
        case .notSaved:
            LocalizedStringResource("Couldn't add the task. Open Dayline and try again.", table: "QuickAdd")
        }
    }
}

/// Opens Quick Add, ready to type: on iPhone the app with the Quick Add sheet in
/// front; on the Mac the Quick Entry panel over the app the user is in (WP-43).
struct OpenQuickAddIntent: AppIntent {
    static let title = LocalizedStringResource("New Task", table: "QuickAdd")
    static let description = IntentDescription(
        LocalizedStringResource("Opens Dayline with a new task ready to type.", table: "QuickAdd"))
    #if os(macOS)
    // The Mac shows the non-activating Quick Entry panel and must not bring OpenTodo
    // or its main window forward. `AppIntent.supportedModes` (macOS 26): "Specify
    // background to run the action entirely in the background." It replaces
    // `openAppWhenRun`, which is deprecated ("Use supportedModes instead").
    static let supportedModes: IntentModes = .background
    #else
    static let openAppWhenRun = true
    #endif

    @MainActor
    func perform() async throws -> some IntentResult {
        QuickAddIntentBridge.shared.requestQuickAdd()
        return .result()
    }
}

/// A project to add a task to, from the app's repository. While several accounts are signed in,
/// its account's name is below it (issue #60).
struct ProjectEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(
        name: LocalizedStringResource("Project", table: "QuickAdd"))
    static let defaultQuery = ProjectEntityQuery()

    /// The project with its owner (``ProjectRef/intentIdentifier``), never the bare ID.
    let id: String
    let name: String
    /// ``IntentAccountName/saved``: Shortcuts keeps it with the project. `nil` with a single
    /// account and wherever ``name`` is withheld.
    let accountName: String?

    /// An encrypted name is its placeholder, never the stored value (issue #32).
    init(_ project: Project, owner: RouteOwner, accountName: String? = nil, hideName: Bool = false) {
        id = ProjectRef(project.id, owner: owner).intentIdentifier
        self.accountName = hideName ? nil : accountName
        name =
            hideName
            ? String(localized: "Project", table: "QuickAdd") : StructureNamePresentation.text(.project, project.name)
    }

    /// A saved project that is not in the open account's data (``ProjectEntityQuery/saved(_:from:)``):
    /// its identifier as stored, and no name.
    init(unresolved identifier: String) {
        id = identifier
        name = String(localized: "Project", table: "QuickAdd")
        accountName = nil
    }

    var displayRepresentation: DisplayRepresentation {
        if let accountName {
            return DisplayRepresentation(title: "\(name)", subtitle: "\(accountName)")
        }
        return DisplayRepresentation(title: "\(name)")
    }
}

struct ProjectEntityQuery: EntityQuery {
    /// The saved projects: those of the account that is open now, in any of its workspaces
    /// (``ProjectShortcutQuery``), by name, all others without one.
    func entities(for identifiers: [ProjectEntity.ID]) async throws -> [ProjectEntity] {
        await Self.saved(identifiers, from: .shared)
    }

    func suggestedEntities() async throws -> [ProjectEntity] {
        await Self.suggestions(from: .shared)
    }

    /// A saved shortcut can still add to the selected project while protected data is
    /// unavailable. Carry the account-qualified identifier without giving Siri its name.
    ///
    /// Every identifier comes back, also one of another account, of an earlier build, or asked
    /// for before the account's data is open (issue #60). Add Task's project is optional: left
    /// out here, the shortcut could run as if it had none and add the task to the open
    /// account's Inbox. With it, ``AddTaskIntent/add(_:to:due:through:)`` says that the project
    /// has to be picked again. Nothing is looked up for them.
    @MainActor
    static func saved(_ identifiers: [String], from bridge: QuickAddIntentBridge) async -> [ProjectEntity] {
        let found = await known(identifiers, from: bridge)
        return identifiers.map { id in found.first { $0.id == id } ?? ProjectEntity(unresolved: id) }
    }

    /// The projects of `identifiers` in the open account's data.
    @MainActor
    private static func known(_ identifiers: [String], from bridge: QuickAddIntentBridge) async -> [ProjectEntity] {
        guard let target = await bridge.readyTarget() else { return [] }
        let ids = IntentRouting.projects(identifiers, for: target.owner)
        let projects = await ProjectShortcutQuery.projects(for: ids, in: target.repository)
        guard target.isSame(as: bridge.intentTarget) else { return [] }
        // Issue #81: the name stays in the app while the policy withholds the account's content.
        let hideName = bridge.isDeviceLocked() || !bridge.showsContent(of: target)
        let accountName = bridge.accountName(of: target)?.saved
        return projects.map {
            ProjectEntity($0, owner: target.owner, accountName: accountName, hideName: hideName)
        }
    }

    @MainActor
    static func suggestions(from bridge: QuickAddIntentBridge) async -> [ProjectEntity] {
        await bridge.visibleEntities { target in
            let projects = await ProjectShortcutQuery.suggestedProjects(in: target.repository)
            let accountName = bridge.accountName(of: target)?.saved
            return projects.map { ProjectEntity($0, owner: target.owner, accountName: accountName) }
        }
    }
}

/// The app's App Shortcuts: Siri phrases, Spotlight and the Shortcuts app, and the
/// Action Button (English and German phrases in AppShortcuts.xcstrings). An app has one
/// provider: capture (WP-12) and Open Today and Open Inbox of WP-50 (App/Shared/Intents).
/// Siri phrases can't carry free text, so "Add a task to OpenTodo" asks for the title.
///
/// **Complete Task is not here, on purpose** (owner decision 2026-12-12, issue #400). An
/// App Shortcut is offered by the system in Spotlight and as a Siri suggestion, and one
/// with a task in its phrase put every task title there as a Top Hit that completed the
/// task when tapped. Complete Task stays an action of the Shortcuts app, which the user
/// runs on purpose; no phrase takes a task, and no intent is donated.
struct OpenTodoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: [
                "Add a task in \(.applicationName)",
                "Add a task to \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Add Task", table: "QuickAdd"),
            systemImageName: "plus.circle"
        )
        AppShortcut(
            intent: OpenQuickAddIntent(),
            phrases: [
                "New task in \(.applicationName)",
                "Capture a task in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("New Task", table: "QuickAdd"),
            systemImageName: "square.and.pencil"
        )
        AppShortcut(
            intent: OpenTodayIntent(),
            phrases: [
                "Open Today in \(.applicationName)",
                "Show today's tasks in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Today", table: "Intents"),
            systemImageName: "sun.max"
        )
        AppShortcut(
            intent: OpenInboxIntent(),
            phrases: [
                "Open the Inbox in \(.applicationName)",
                "Show my Inbox in \(.applicationName)",
            ],
            shortTitle: LocalizedStringResource("Inbox", table: "Intents"),
            systemImageName: "tray"
        )
    }
}
