import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81: the undo history outlives a server restore. No step of it may send, show or delete
/// anything of a project that is kept aside without a confirmed owner, or that the account has no
/// access to any more, not even as one part of a larger step. Synthetic data only.
@Suite("LiveRepository: undo and redo after a server restore", .serialized)
struct LiveRestoreUndoTests {
    // MARK: - The account

    /// Items a step works on. ``shared`` is all in the shared project; its label is also on a
    /// personal task. ``own`` is all in a personal one.
    struct Place: Sendable {
        var project: ProjectID
        var section: SectionID
        var other: SectionID
        var task: TaskID
        var series: TaskID
        var label: LabelID

        static let shared = Place(
            project: "reno", section: "walls", other: "floor", task: "paint", series: "bins", label: "urgent")
        static let own = Place(
            project: "garden", section: "beds", other: "pond", task: "plant", series: "water", label: "errand")
    }

    private static let today = CalendarDay(year: 2026, month: 3, day: 11)

    /// The shared project `reno` of `owner`, the personal project `garden` and the Inbox task
    /// `milk`, all pulled from the server.
    func makeAccount(_ kind: StoreKind, owner: String = "u-me") async throws -> Harness {
        let h = try await Harness(kind, userID: "u-me")
        h.server.update {
            $0.memberships = [Self.membership(owner: owner)]
            $0.projectHistory["reno"] = Self.history(creation: "created-first")
        }
        for (position, place) in [Place.shared, .own].enumerated() {
            let project = place.project.rawValue
            h.server.write("project", project, "name", .string("Project \(project)"), ts: 2)
            h.server.write("project", project, "position", .number(Double(position + 1) * 1_000), ts: 2)
            for (index, section) in [place.section, place.other].enumerated() {
                h.server.write("section", section.rawValue, "name", .string("Section \(section)"), ts: 2)
                h.server.write("section", section.rawValue, "project_id", .string(project), ts: 2)
                h.server.write("section", section.rawValue, "position", .number(Double(index + 1) * 1_000), ts: 2)
            }
            h.server.write("label", place.label.rawValue, "name", .string("Label \(place.label)"), ts: 2)
            h.server.write("label", place.label.rawValue, "position", .number(Double(position + 1)), ts: 2)
            h.server.seed(
                TaskItem(
                    id: place.task, title: "Task \(place.task)", notes: "Notes \(place.task)", labelIDs: [place.label],
                    projectID: place.project, sectionID: place.section, createdAt: Fixtures.referenceDate),
                ts: 2)
            h.server.seedSeries(
                TaskItem(
                    id: place.series, title: "Series \(place.series)", due: .allDay(Self.today),
                    projectID: place.project, createdAt: Fixtures.referenceDate),
                next: [7, 14, 21].map { Self.today.adding(days: $0) }, ts: 2)
        }
        // Stays below both, so that either can move.
        h.server.write("project", "shed", "name", .string("Project shed"), ts: 2)
        h.server.write("project", "shed", "position", .number(3_000), ts: 2)
        h.server.seed(
            TaskItem(id: "milk", title: "Milk", labelIDs: ["urgent", "errand"], createdAt: Fixtures.referenceDate),
            ts: 2)
        await h.repository.refresh()
        #expect(try await h.task("paint")?.projectID == "reno")
        #expect(try await h.task("bins")?.isRecurring == true)
        return h
    }

    static func membership(owner: String) -> JSONValue {
        .object([
            "projectId": .string("reno"), "role": .string(owner == "u-me" ? "owner" : "admin"),
            "ownerId": .string(owner), "members": .array([]),
        ])
    }

    private static func history(creation: String) -> String {
        """
        {"entity":"project","id":"reno","more":false,
         "changeSets":[{"ts":2,"changes":[{"opId":"\(creation)","field":"created_at"}]}]}
        """
    }

    /// The server comes back from a backup without the shared project, and nothing proves whose
    /// it was.
    private func restoreServer(_ h: Harness) async throws {
        h.server.restoreEmptyBackup(generation: "generation-2")
        h.server.update {
            $0.memberships = []
            $0.projectMembers["reno"] = """
                {"projectId":"reno","role":"owner","ownerId":"u-me","members":[{"userId":"u-me","role":"owner"}]}
                """
            $0.projectHistory["reno"] = Self.history(creation: "created-again")
        }
        try await settle(h)
        #expect(try await h.store.read { try $0.project("reno") } == nil)
        #expect(try await h.task("paint") == nil)
        #expect(try await h.task("milk") != nil)
    }

    /// Pulls and sends until nothing waits, a moment later than the last change.
    func settle(_ h: Harness) async throws {
        await h.repository.refresh()
        await h.repository.flush()
        await h.repository.refresh()
        #expect(try await h.outbox().isEmpty)
        h.clock.advance(by: 5)
    }

    // MARK: - Steps

    enum Step: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case renameProject, moveProject, archiveProject, deleteProject
        case renameSection, moveSection, deleteSection
        /// Also takes the label off a personal task.
        case deleteLabel
        /// Moves a personal task into the project. For the shared one that is a copy.
        case moveIn
        case moveOut, moveWithin
        case editTask, completeTask, deleteTask
        case completeOccurrence, skipOccurrence
        case dayOrder

        var testDescription: String { rawValue }

        /// Makes the change in `place`, sends it and pulls what came of it.
        func perform(in place: Place, on h: Harness) async throws -> CommandID {
            let id = try await change(in: place, on: h)
            await h.repository.flush()
            await h.repository.refresh()
            #expect(try await h.outbox().isEmpty, "The server confirmed the change")
            h.clock.advance(by: 5)
            return id
        }

        private func change(in place: Place, on h: Harness) async throws -> CommandID {
            let repository = h.repository
            func structure(_ intent: StructureIntent) async throws -> CommandID {
                try await repository.perform(StructureCommand(intent))
            }
            let task = try #require(try await h.task(place.task))
            let series = try #require(try await h.task(place.series))
            let inside = TaskPlacement(projectID: place.project, sectionID: place.section)
            switch self {
            case .renameProject: return try await structure(.editProject(place.project, name: "New name", color: nil))
            case .moveProject: return try await structure(.moveProject(place.project, .down))
            case .archiveProject: return try await structure(.archiveProject(place.project))
            case .deleteProject: return try await structure(.deleteProject(place.project))
            case .renameSection: return try await structure(.renameSection(place.section, name: "New name"))
            case .moveSection: return try await structure(.moveSection(place.section, .down))
            case .deleteSection: return try await structure(.deleteSection(place.section))
            case .deleteLabel: return try await structure(.deleteLabel(place.label))
            case .moveIn:
                return try await repository.perform(
                    .move(id: .generate(), taskID: "milk", from: TaskPlacement(), to: inside))
            case .moveOut:
                return try await repository.perform(
                    .move(id: .generate(), taskID: task.id, from: inside, to: TaskPlacement()))
            case .moveWithin:
                return try await repository.perform(
                    .move(
                        id: .generate(), taskID: task.id, from: inside,
                        to: TaskPlacement(projectID: place.project, sectionID: place.other)))
            case .editTask:
                let changes = TaskChanges(title: .init(old: task.title, new: "New title"))
                return try await repository.perform(.update(id: .generate(), taskID: task.id, changes: changes))
            case .completeTask: return try await repository.perform(.complete(task, at: h.clock.now))
            case .deleteTask: return try await repository.perform(.delete(id: .generate(), task: task))
            case .completeOccurrence: return try await repository.perform(.complete(series, at: h.clock.now))
            case .skipOccurrence:
                let action = try #require(OccurrenceAction.skip(series, at: h.clock.now))
                return try await repository.actOnOccurrence(action)
            case .dayOrder:
                _ = try await structure(
                    .placeInDayOrder("milk", .before(place.task.rawValue), shown: [task.id, "milk"]))
                h.clock.advance(by: 5)
                return try await structure(.placeInDayOrder(task.id, .before("milk"), shown: ["milk", task.id]))
            }
        }
    }

    /// Whether the last thing before the restore was the change or its undo.
    enum Direction: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case undo, redo
        var testDescription: String { rawValue }
    }

    func perform(
        _ step: Step, _ direction: Direction, in place: Place, on h: Harness
    ) async throws -> CommandID {
        let id = try await step.perform(in: place, on: h)
        guard direction == .redo else { return id }
        let undone = try await h.repository.undo(id)
        try await settle(h)
        return undone
    }

    // MARK: - What a refusal leaves alone

    /// Everything an undo could write to, and what the server got.
    struct Everything: Equatable {
        var registers: Set<FieldRegister>
        var tasks: [TaskItem]
        var projects: [Project]
        var sections: [ProjectSection]
        var labels: [TaskLabel]
        var outbox: [PendingOp]
        var sent: Int
        var requests: [String]

        init(_ h: Harness) async throws {
            (registers, tasks, projects, sections, labels, outbox) = try await h.store.read { tx in
                (
                    Set(try tx.fieldRegisters()),
                    try tx.trashTasks(includingLiveChildren: true).sorted { $0.id.rawValue < $1.id.rawValue },
                    try tx.projectsWithDeletionDates().map(\.project).sorted { $0.id.rawValue < $1.id.rawValue },
                    try tx.allSections().sorted { $0.id.rawValue < $1.id.rawValue },
                    try tx.allLabels().sorted { $0.id.rawValue < $1.id.rawValue },
                    try tx.pendingOps(.all, limit: nil)
                )
            }
            sent = h.server.sentOps.count
            // A refused undo has nothing to ask the server either.
            requests = h.server.requests
        }
    }

    /// Asks twice: the refusal is no undo, so the second one finds the same.
    func expectRefused(_ id: CommandID, on h: Harness, sourceLocation: SourceLocation = #_sourceLocation)
        async throws
    {
        let before = try await Everything(h)
        for _ in 1...2 {
            await #expect(throws: CommandError.alreadyUndone(id), sourceLocation: sourceLocation) {
                try await h.repository.undo(id)
            }
        }
        #expect(try await Everything(h) == before, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, sourceLocation: sourceLocation)
    }

    // MARK: - The account's own project, kept aside

    @Test(
        "Nothing of a project kept aside is written, sent or shown by an older undo or redo",
        arguments: Step.allCases, Direction.allCases)
    func keptAside(_ step: Step, _ direction: Direction) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let id = try await perform(step, direction, in: .shared, on: h)
            try await restoreServer(h)

            try await expectRefused(id, on: h)

            #expect(h.server.entity("project", "reno") == nil)
            #expect(h.server.entity("task", "paint") == nil)
            #expect(h.server.entity("task", "bins") == nil)
            #expect(h.server.entity("section", "walls") == nil)
            #expect(try await h.task("paint") == nil)
        }
    }

    @Test("A refused label undo leaves the personal task without its label", arguments: StoreKind.allCases)
    func mixedStepStaysWhole(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let id = try await Step.deleteLabel.perform(in: .shared, on: h)
        #expect(try await h.task("milk")?.labelIDs == ["errand"])
        try await restoreServer(h)

        try await expectRefused(id, on: h)

        #expect(try await h.task("milk")?.labelIDs == ["errand"])
        #expect(try await h.store.read { try $0.label("urgent") }?.deletedAt != nil)
    }

    @Test(
        "Once the project is confirmed again, the refused step can be undone",
        arguments: [Step.renameProject, .renameSection, .deleteLabel, .moveWithin, .editTask, .deleteTask],
        StoreKind.allCases)
    func confirmedAgain(_ step: Step, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let before = try await rows(of: .shared, on: h)
        let id = try await step.perform(in: .shared, on: h)
        try await restoreServer(h)
        try await expectRefused(id, on: h)

        h.server.update { $0.memberships = [Self.membership(owner: "u-me")] }
        try await settle(h)
        #expect(try await rows(of: .shared, on: h) != before, "It is back as the step left it")
        _ = try await h.repository.undo(id)
        try await settle(h)

        #expect(try await rows(of: .shared, on: h) == before)
        #expect(h.server.entity("task", "paint")?["title"] == .string("Task paint"))
        #expect(h.server.entity("section", "walls")?["name"] == .string("Section walls"))
    }

    // MARK: - Another project with the same ID

    /// Where the other project has an item with the ID of the account's own.
    enum Copy: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case same, elsewhere, missing
        var testDescription: String { rawValue }
    }

    /// The server lists `reno` as `owner`'s now, also while the account's own is kept aside.
    /// - Parameter isAnother: `false` when `owner` had it before: what the device has stays then.
    func listAsForeign(
        _ copy: Copy, on h: Harness, owner: String = "u-other", isAnother: Bool = true
    ) async throws {
        h.server.update {
            $0.memberships = ["reno", "den"].map { id in
                .object([
                    "projectId": .string(id), "role": .string("admin"), "ownerId": .string(owner),
                    "members": .array([]),
                ])
            }
        }
        for (position, project) in ["reno", "den"].enumerated() {
            h.server.write("project", project, "name", .string("Their \(project)"), ts: 2)
            h.server.write("project", project, "position", .number(Double(position) + 10), ts: 2)
        }
        if copy != .missing {
            let project: ProjectID = copy == .same ? "reno" : "den"
            for section in ["walls", "floor"] {
                h.server.write("section", section, "name", .string("Their \(section)"), ts: 2)
                h.server.write("section", section, "project_id", .string(project.rawValue), ts: 2)
                h.server.write("section", section, "position", .number(section == "walls" ? 1 : 2), ts: 2)
            }
            h.server.seed(
                TaskItem(
                    id: "paint", title: "Their paint", projectID: project, sectionID: "walls",
                    createdAt: Fixtures.referenceDate),
                ts: 2)
            h.server.seedSeries(
                TaskItem(
                    id: "bins", title: "Their bins", due: .allDay(Self.today), projectID: project,
                    createdAt: Fixtures.referenceDate),
                next: [7, 14, 21].map { Self.today.adding(days: $0) }, ts: 2)
        }
        try await settle(h)
        guard isAnother else { return }
        #expect(try await h.store.read { try $0.project("reno") }?.name == "Their reno")
        #expect(try await h.task("paint")?.title == (copy == .missing ? nil : "Their paint"))
    }

    @Test(
        "An older step does not reach another project that has the same ID now",
        arguments: Step.allCases, Copy.allCases)
    func foreignProject(_ step: Step, _ copy: Copy) async throws {
        for direction in Direction.allCases {
            let h = try await makeAccount(.inMemory)
            let id = try await perform(step, direction, in: .shared, on: h)
            try await restoreServer(h)
            try await listAsForeign(copy, on: h)

            try await expectRefused(id, on: h)
        }
    }

    @Test(
        "A step made in that other project is undone and repeated as ever",
        arguments: [
            Step.renameProject, .renameSection, .moveSection, .deleteSection, .deleteLabel, .moveWithin, .editTask,
            .completeTask, .deleteTask, .completeOccurrence, .skipOccurrence, .dayOrder,
        ], StoreKind.allCases)
    func newStepInForeignProject(_ step: Step, _ kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let old = try await Step.editTask.perform(in: .shared, on: h)
        try await restoreServer(h)
        try await listAsForeign(.same, on: h)
        let before = try await rows(of: .shared, on: h)
        let id = try await step.perform(in: .shared, on: h)
        let after = try await rows(of: .shared, on: h)

        let undone = try await h.repository.undo(id)
        try await settle(h)
        #expect(try await rows(of: .shared, on: h) == before)
        _ = try await h.repository.undo(undone)
        try await settle(h)
        if step != .deleteTask, step != .deleteSection, step != .deleteLabel {
            #expect(try await rows(of: .shared, on: h) == after)
        }
        try await expectRefused(old, on: h)
    }

    // MARK: - Without access

    enum Loss: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case restored, revoked
        var testDescription: String { rawValue }
    }

    @Test(
        "A member whose access ended brings nothing back by undo or redo",
        // Only an owner deletes the project. The day order is the account's own: after a mere
        // revocation it may still name the task.
        arguments: Step.allCases.filter { $0 != .deleteProject && $0 != .dayOrder }, Loss.allCases)
    func lostAccess(_ step: Step, _ loss: Loss) async throws {
        for direction in Direction.allCases {
            let h = try await makeAccount(.inMemory, owner: "u-other")
            let id = try await perform(step, direction, in: .shared, on: h)
            if loss == .restored { h.server.restoreEmptyBackup(generation: "generation-2") }
            h.server.update { $0.memberships = [] }
            try await settle(h)
            #expect(try await h.store.read { try $0.project("reno") } == nil)
            #expect(try await h.task("paint") == nil)

            try await expectRefused(id, on: h)
        }
    }

    // MARK: - Everything else

    /// The rows a step in `place` changes. The Inbox task and the label count with both.
    struct Rows: Equatable {
        var project: Project?
        var isProjectDeleted: Bool
        var sections: [ProjectSection?]
        var tasks: [TaskItem?]
        var label: TaskLabel?
    }

    func rows(of place: Place, on h: Harness) async throws -> Rows {
        try await h.store.read { tx in
            Rows(
                project: try tx.project(place.project),
                isProjectDeleted: try tx.projectDeletedAt(place.project) != nil,
                sections: try [place.section, place.other].map { try tx.section($0) },
                tasks: try [place.task, place.series, "milk"].map { try tx.task($0) },
                label: try tx.label(place.label))
        }
    }

    enum Moment: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case before, after
        var testDescription: String { rawValue }
    }

    @Test(
        "Steps about other items are undone as ever, also next to a refused one",
        arguments: Step.allCases, Moment.allCases)
    func independentSteps(_ step: Step, _ moment: Moment) async throws {
        for kind in StoreKind.allCases {
            let h = try await makeAccount(kind)
            let refused = try await Step.editTask.perform(in: .shared, on: h)
            if moment == .after { try await restoreServer(h) }
            let before = try await rows(of: .own, on: h)
            let id = try await step.perform(in: .own, on: h)
            if moment == .before { try await restoreServer(h) }
            if step != .dayOrder { #expect(try await rows(of: .own, on: h) != before) }
            try await expectRefused(refused, on: h)

            let sent = h.server.sentOps.count
            _ = try await h.repository.undo(id)
            try await settle(h)

            #expect(try await rows(of: .own, on: h) == before)
            #expect(h.server.sentOps.count > sent)
            #expect(h.server.entity("project", "reno") == nil)
        }
    }

    @Test("A task purged from the Inbox is still brought back whole", arguments: StoreKind.allCases)
    func purgedPersonalTask(kind: StoreKind) async throws {
        let h = try await makeAccount(kind)
        let milk = try #require(try await h.task("milk"))
        let id = try await h.repository.perform(.delete(id: .generate(), task: milk))
        try await settle(h)
        try await restoreServer(h)
        h.server.purge("task", "milk")
        await h.repository.refresh()
        #expect(try await h.task("milk") == nil)

        _ = try await h.repository.undo(id)

        #expect(try await h.task("milk")?.title == "Milk")
        #expect(try await h.task("milk")?.isDeleted == false)
    }
}
