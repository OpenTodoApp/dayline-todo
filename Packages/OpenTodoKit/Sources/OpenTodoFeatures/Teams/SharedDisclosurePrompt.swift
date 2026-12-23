import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// Asks the user, one change at a time, whether a task or section of their encrypted account, or a
/// change of the project itself, may go, unencrypted, to the members of a shared project (issue
/// #81). Only the opt-in encrypted
/// Debug session injects it into its repository
/// (``LiveRepository/openAccountBound(databaseAt:legacySHA256:loadKey:saveKey:accountID:client:userID:confirmDisclosure:transport:)``).
///
/// The screen shows ``pending`` and calls ``answer(_:)`` with the user's choice. Anything
/// but an explicit confirmation of the shown request is a refusal: a second request while
/// one is shown, a cancelled move, or ``cancel()`` when the window goes away.
@Observable
@MainActor
public final class SharedDisclosurePrompt: SharedDisclosureConfirming {
    /// The move the user is asked about; `nil` when nothing is asked.
    package private(set) var pending: SharedDisclosureRequest?
    @ObservationIgnored private var waiting: CheckedContinuation<Bool, Never>?

    /// Only the details needed on screen cross the package boundary. Each presentation
    /// gets a fresh ID, even if a cancelled command is retried unchanged.
    public struct Presentation: Identifiable, Equatable, Sendable {
        public let id = UUID()
        /// The task's title, the section's name for a ``section``, or the project's name after a
        /// ``projectChange``.
        public let title: String
        /// The project's name as it is now.
        public let project: String
        /// The shared project a task leaves for ``project``, where it is then deleted for all
        /// members; `nil` for every other change.
        public let leavesProject: String?
        public let count: Int
        public let isTextEdit: Bool
        public let isCreation: Bool
        public let isRestoration: Bool
        /// Whether the task goes to the Trash for every member of the project.
        public let isDeletion: Bool
        /// Whether a subtask leaves its parent: restored without it, or moved out of it.
        public let leavesParent: Bool
        public let trashesPrivateCopy: Bool
        public let editedNotes: String?
        public let clearsNotes: Bool
        public let completion: Bool?
        public let priority: Int?
        public let changesDate: Bool
        public let due: Due?
        /// How the task repeats after the change; `nil` when the change has no part in it.
        public let repetition: Repetition?
        /// Whether the change is of a task that already repeats, so of its whole series.
        public let changesSeries: Bool
        /// Whether how long the task takes is being sent.
        public let changesEstimate: Bool
        /// The minutes being sent; `nil` with ``changesEstimate`` when they are removed.
        public let estimate: Int?
        /// The parent of a subtask that is new, deleted, restored or placed.
        public let parent: String?
        /// The start, deadline, part of the day, time sector, labels and location being sent.
        public let details: [RefusedChangeItem]
        /// Who the task is assigned to after the change; `nil` when that doesn't change.
        public let assignee: Assignee?
        /// The comment being written, deleted or restored; `nil` for a change of a task.
        public let comment: Comment?
        /// What happens to the one date shown (``due``); `nil` for every other change.
        public let occurrence: Occurrence?
        /// Where the task goes within the project; `nil` for every other change.
        public let placement: Placement?
        /// What happens to the project's sections; `nil` for every other change.
        public let section: SectionChange?
        /// What happens to the project itself; `nil` for every other change.
        public let projectChange: ProjectChange?
    }

    /// Another place for a shared task within its project.
    public struct Placement: Equatable, Sendable {
        /// Whether only the order changes: the task stays in ``section``.
        public let isReorder: Bool
        /// The name of the section the task is in after the change; `nil` for no section.
        public let section: String?
        /// Whether the task leaves its parent or goes back under one. ``Presentation/parent`` is
        /// the parent it has after that.
        public let changesParent: Bool
        /// The parent before a change of it; `nil` for none.
        public let previousParent: String?
    }

    /// A section of the shared project is new, renamed, reordered, deleted or brought back.
    public struct SectionChange: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case create, rename, reorder, delete, restore
        }

        public let action: Action
        /// The name before a rename, empty for a section that had none; else `nil`.
        public let previousName: String?
        /// The names of all sections of the project in their new order; else empty.
        public let order: [String]
        /// The titles of the tasks that leave the section or go back into it.
        public let tasks: [String]
    }

    /// One date of a repeating shared task is completed or skipped, or that is taken back.
    public struct Occurrence: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case complete, skip, undo
        }

        public let action: Action
        /// Members take turns with the task, so the server can assign it to the next one.
        public let passesOn: Bool
    }

    /// How a shared task repeats after the change.
    public enum Repetition: Equatable, Sendable {
        /// The rule exactly as it is sent, or as a series keeps it while its dates move.
        case rule(String)
        /// The rule is removed.
        case never
    }

    /// The user's own comment on a shared task.
    public struct Comment: Equatable, Sendable {
        public enum Action: Equatable, Sendable {
            case add, delete, restore
        }

        public let action: Action
        public let body: String
        /// The names of the members it mentions.
        public let mentions: [String]
    }

    private var presentation: Presentation?
    private struct Host {
        let id: UUID
        let covering: UUID?
    }

    private var windows: [Host] = []
    private var presentingWindow: UUID?
    private var closed = false

    package init() {}

    /// A sheet may become active before its presenting window on return from the background.
    /// That window cannot present another sheet until the first is dismissed.
    public func attach(_ window: UUID, covering parent: UUID? = nil) {
        guard !closed, !windows.contains(where: { $0.id == window }) else { return }
        windows.append(Host(id: window, covering: parent))
    }

    public func detach(_ window: UUID) {
        windows.removeAll { $0.id == window }
        if presentingWindow == window { cancel() }
    }

    public func presentation(in window: UUID) -> Presentation? {
        presentingWindow == window ? presentation : nil
    }

    public func answer(_ shown: Presentation, confirmed: Bool) {
        guard presentation?.id == shown.id, let pending else { return }
        answer(pending, confirmed: confirmed)
    }

    package func close() {
        closed = true
        windows.removeAll()
        cancel()
    }

    package func confirm(_ request: SharedDisclosureRequest) async -> Bool {
        let covered = Set(windows.compactMap(\.covering))
        guard !closed, let window = windows.last(where: { !covered.contains($0.id) })?.id,
            pending == nil, waiting == nil, !Task.isCancelled
        else { return false }
        let editedNotes: String?
        let isTextEdit: Bool
        let isCreation: Bool
        var isDeletion = false
        var comment: Comment?
        var occurrence: SharedDisclosureRequest.Occurrence?
        var placement: Placement?
        var section: SectionChange?
        var projectChange: ProjectChange?
        var leavesProject: String?
        switch request.operation {
        case .editTaskText(let notes):
            (editedNotes, isTextEdit, isCreation) = (notes, true, false)
        case .createSharedTask(let notes):
            (editedNotes, isTextEdit, isCreation) = (notes, false, true)
        case .deleteTask(let notes):
            (editedNotes, isTextEdit, isCreation) = (notes, true, false)
            isDeletion = true
        case .moveTaskAcrossScopes, .redoMoveTaskAcrossScopes:
            (editedNotes, isTextEdit, isCreation) = (nil, false, false)
        case .moveTaskBetweenSharedProjects(let source):
            (editedNotes, isTextEdit, isCreation) = (nil, false, false)
            leavesProject = source.name
        case .addComment(let body):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            comment = Comment(action: .add, body: body, mentions: request.names.mentions)
        case .deleteComment(let body):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            comment = Comment(action: .delete, body: body, mentions: [])
        case .restoreComment(let body):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            comment = Comment(action: .restore, body: body, mentions: [])
        case .occurrence(let shared):
            (editedNotes, isTextEdit, isCreation) = (shared.notes, true, false)
            occurrence = shared
        case .placeTask(let place):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            placement = Placement(
                isReorder: place.isReorder, section: place.section, changesParent: place.changesParent,
                previousParent: request.names.previousParent)
        case .changeSection(let change):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            section = Self.section(change)
        case .changeProject(let change):
            (editedNotes, isTextEdit, isCreation) = (nil, true, false)
            projectChange = ProjectChange(change)
        }
        // Preview only fields bound to this approval. A move can contain many
        // different tasks and has a separate summary.
        func value(_ field: String) -> Data? {
            guard isTextEdit || isCreation,
                let write = request.contentRevision.first(where: { $0.field == field }),
                case .json(let data) = write.value
            else { return nil }
            return data
        }
        let date = value("due")
        // The date an action is about. The server works out the next one, so none is shown.
        let due = occurrence?.due ?? date.flatMap { try? JSONDecoder().decode(Due.self, from: $0) }
        let estimate = value("estimate_minutes")
        let restores =
            isCreation
            && request.contentRevision.contains { $0.field == "deleted_at" && $0.previous != nil }
        let leavesParent = request.contentRevision.contains { write in
            write.field == "parent_id" && write.value == .json(Data("null".utf8))
                && write.previous.map { $0 != write.value } ?? false
        }
        let shown = Presentation(
            title: request.title, project: request.destinationName, leavesProject: leavesProject,
            count: request.taskCount,
            isTextEdit: isTextEdit, isCreation: isCreation,
            isRestoration: restores, isDeletion: isDeletion,
            leavesParent: (restores || placement != nil) && leavesParent,
            trashesPrivateCopy: restores && request.sourceProjectID != request.destinationProjectID,
            editedNotes: editedNotes,
            clearsNotes: isTextEdit && value("description") != nil && (editedNotes ?? "").isEmpty,
            completion: isTextEdit && occurrence == nil
                ? value("completed_at").map { $0 != Data("null".utf8) } : nil,
            priority: value("priority").flatMap { try? JSONDecoder().decode(Int.self, from: $0) },
            changesDate: occurrence != nil || date != nil && (isTextEdit || due != nil), due: due,
            repetition: Self.repetition(of: request, sent: value("recurrence")),
            changesSeries: isTextEdit && occurrence == nil && Self.changesSeries(request),
            changesEstimate: estimate != nil,
            estimate: estimate.flatMap { try? JSONDecoder().decode(Int.self, from: $0) },
            parent: request.names.parent,
            details: comment == nil ? Self.details(of: request, isCreation: isCreation, value: value) : [],
            assignee: value("assignee_id").map { Self.assignee($0, of: request) }, comment: comment,
            occurrence: occurrence.map { Self.occurrence($0) }, placement: placement, section: section,
            projectChange: projectChange)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                presentingWindow = window
                presentation = shown
                pending = request
                waiting = continuation
            }
        } onCancel: {
            Task { @MainActor in self.answer(shown, confirmed: false) }
        }
    }

    private static func section(_ change: SharedDisclosureRequest.SectionChange) -> SectionChange {
        var previousName: String?
        let action: SectionChange.Action
        switch change.kind {
        case .create: action = .create
        case .rename(let name): (action, previousName) = (.rename, name)
        case .reorder: action = .reorder
        case .delete: action = .delete
        case .restore: action = .restore
        }
        return SectionChange(
            action: action, previousName: previousName, order: change.order.map(\.name),
            tasks: change.tasks.map(\.name))
    }

    private static func occurrence(_ shared: SharedDisclosureRequest.Occurrence) -> Occurrence {
        let action: Occurrence.Action =
            switch shared.kind {
            case .complete: .complete
            case .skip: .skip
            case .undo: .undo
            }
        return Occurrence(action: action, passesOn: shared.passesOn)
    }

    /// The rule being sent, else the one the request says stays.
    private static func repetition(of request: SharedDisclosureRequest, sent: Data?) -> Repetition? {
        guard let sent else { return request.keptRule.map(Repetition.rule) }
        return (try? JSONDecoder().decode(String.self, from: sent)).map(Repetition.rule) ?? .never
    }

    /// Whether the task already has a rule, which the change keeps or replaces.
    private static func changesSeries(_ request: SharedDisclosureRequest) -> Bool {
        if request.keptRule != nil { return true }
        guard case .json(let rule)? = request.contentRevision.first(where: { $0.field == "recurrence" })?.previous
        else { return false }
        return rule != Data("null".utf8)
    }

    /// The approved planning fields, labels and location, in the order of the task detail.
    ///
    /// Choosing one plan clears the others in the same change (a date ends Someday, a time
    /// sector clears the date). Only the new plan gets a row then; a field that is cleared by
    /// itself says so.
    private static func details(
        of request: SharedDisclosureRequest, isCreation: Bool, value: (String) -> Data?
    ) -> [RefusedChangeItem] {
        func decoded<Value: Decodable>(_ type: Value.Type, _ field: String) -> Value? {
            value(field).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        var items: [RefusedChangeItem] = []
        func add(_ field: RefusedChangeItem.Field, _ value: RefusedChangeItem.Value) {
            items.append(RefusedChangeItem(field: field, value: value))
        }
        let start = decoded(StartValue.self, "start")
        let sector = decoded(String.self, "sector").flatMap { TimeSector(wireValue: $0) }
        let plansAnew = decoded(Due.self, "due") != nil || start != nil || sector != nil

        switch start {
        case .someday?: add(.when, .someday)
        case .date(let day)?: add(.when, .starts(day))
        case nil: if value("start") != nil, !plansAnew { add(.when, .none) }
        }
        if value("deadline") != nil {
            add(.deadline, decoded(CalendarDay.self, "deadline").map { .day($0) } ?? .none)
        }
        if let data = value("labels") {
            if !request.names.labels.isEmpty {
                add(.labels, .text(request.names.labels.joined(separator: ", ")))
            } else if data != Data("[]".utf8) {
                add(.labels, .changed)
            } else if !isCreation {
                add(.labels, .none)
            }
        }
        if let data = value("location") {
            // TaskLocation alone preserves JSON null as an unreadable value.
            // Decode the optional so removing a location has an explicit label.
            if let location = try? JSONDecoder().decode(TaskLocation?.self, from: data) {
                add(.location, location.isReadable && location.hasContent ? .text(text(of: location)) : .changed)
            } else {
                add(.location, .none)
            }
        }
        if value("evening") != nil || value("day_part") != nil {
            switch (decoded(Bool.self, "evening"), decoded(DayPart.self, "day_part")) {
            case (true?, _): add(.partOfDay, .thisEvening)
            case (_, .morning?): add(.partOfDay, .morning)
            case (_, .afternoon?): add(.partOfDay, .afternoon)
            default: if !plansAnew { add(.partOfDay, .none) }
            }
        }
        if let sector {
            add(.sector, .text(sector.wireValue))
        } else if value("sector") != nil, !plansAnew {
            add(.sector, .none)
        }
        return items
    }

    /// Everything a location discloses: its name, its address and its point.
    private static func text(of location: TaskLocation) -> String {
        let point = location.coordinate.map { "\($0.latitude), \($0.longitude)" }
        return [location.name, location.address, point].compactMap { $0 }.joined(separator: "\n")
    }

    private static func assignee(_ data: Data, of request: SharedDisclosureRequest) -> Assignee {
        guard let id = try? JSONDecoder().decode(String.self, from: data) else { return .nobody }
        if id == request.user { return .you }
        return .member(ProjectMember(id: UserID(id), name: request.names.assignee ?? ""))
    }

    /// The user's answer to ``pending``. `confirmed` is `true` only for the confirm button.
    package func answer(_ request: SharedDisclosureRequest, confirmed: Bool) {
        finish(request, with: confirmed)
    }

    /// Refuses whatever is asked.
    package func cancel() {
        if let pending { finish(pending, with: false) }
    }

    /// Answers `request` only while it is the one shown: an answer for another request
    /// never confirms this one.
    private func finish(_ request: SharedDisclosureRequest, with confirmed: Bool) {
        guard pending == request, let waiting else { return }
        presentingWindow = nil
        presentation = nil
        pending = nil
        self.waiting = nil
        waiting.resume(returning: confirmed)
    }
}
