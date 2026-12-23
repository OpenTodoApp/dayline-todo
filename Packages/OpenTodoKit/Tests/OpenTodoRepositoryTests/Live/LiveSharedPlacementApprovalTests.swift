#if canImport(CryptoKit)
import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: a new order and another section for a task of a shared project, from an encrypted
/// account. Every command asks for itself, with the exact values it replaces, the section the task
/// ends up in and the tasks above it before and after. A place that isn't wholly in the same live
/// project is refused before asking, and so is a parent the task didn't have: no action in the app
/// gives it one. Only an undo or redo puts a subtask back under its parent.
extension LiveSharedEditApprovalTests {
    // MARK: - Setup

    /// `session(_:role:kind:)` with the sections `kitchen` and `hall` in renovation, `beds` in
    /// garden and `attic` in loft. `theirs` is in `kitchen`.
    private func placed(
        _ confirmer: Confirmer, role: String = "editor", kind: StoreKind = .inMemory
    ) async throws -> (Harness, LiveRepository) {
        let (h, repository) = try await session(confirmer, role: role, kind: kind)
        try await h.store.write { tx in
            let sections: [(SectionID, String, ProjectID)] = [
                ("kitchen", "Kitchen", "renovation"), ("hall", "Hall", "renovation"), ("beds", "Beds", "garden"),
                ("attic", "Attic", "loft"),
            ]
            for (id, name, project) in sections {
                try tx.upsertSection(ProjectSection(id: id, name: name, projectID: project))
            }
            try Self.write(.sectionID, of: "theirs", in: tx) { $0.sectionID = "kitchen" }
        }
        return (h, repository)
    }

    private func task(_ h: Harness, _ id: TaskID) async throws -> TaskItem {
        var task = try #require(try await h.task(id))
        task.syncState = .synced
        return task
    }

    /// Writes one field of a task as another member's client does: its register and its row.
    private static func write(
        _ field: TaskField, of id: TaskID, in tx: any LocalStoreTransaction, _ change: (inout TaskItem) -> Void
    ) throws {
        var task = try #require(try tx.task(id))
        change(&task)
        let ts = try tx.fieldRegister(.task(id), field: field.rawValue)?.ts ?? 0
        try tx.recordFieldRegister(
            FieldRegister(
                entity: .task(id), field: field.rawValue, value: field.value(of: task), ts: ts + 1,
                device: "other-device"))
        try tx.upsertTask(task)
    }

    /// Changes sections of renovation as another member does.
    private static func editSections(
        _ ids: [SectionID] = ["kitchen", "hall"], in tx: any LocalStoreTransaction,
        _ change: (inout ProjectSection) -> Void
    ) throws {
        for id in ids {
            var section = try #require(try tx.section(id))
            change(&section)
            try tx.upsertSection(section)
        }
    }

    /// Confirms every request, and applies `change` to the store while the first one is shown.
    private func interrupted(
        _ box: StoreBox, by change: @escaping @Sendable (any LocalStoreTransaction) throws -> Void
    ) -> Confirmer {
        Confirmer { _ in
            guard let store = box.store else { return false }
            box.store = nil
            try? await store.write { tx in try change(tx) }
            return true
        }
    }

    /// A new place for a task of renovation.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case order, subtaskOrder, section, noSection, sectionWithOrder, outOfParent, series

        typealias Placement = SharedDisclosureRequest.Placement

        var testDescription: String { rawValue }

        var taskID: TaskID {
            switch self {
            case .order, .section, .noSection, .sectionWithOrder: "theirs"
            case .subtaskOrder, .outOfParent: "prime"
            case .series: "weekly"
            }
        }

        /// The fields the command writes.
        var fields: Set<String> {
            switch self {
            case .order, .subtaskOrder: ["position"]
            case .section, .noSection, .series: ["project_id", "section_id", "parent_id"]
            case .sectionWithOrder, .outOfParent: ["project_id", "section_id", "parent_id", "position"]
            }
        }

        /// Where the request says the task goes.
        var target: Placement {
            switch self {
            case .order: Placement(isReorder: true, sectionID: "kitchen", section: "Kitchen")
            case .subtaskOrder: Placement(isReorder: true, parents: ["theirs"], previousParents: ["theirs"])
            case .section, .sectionWithOrder, .series:
                Placement(isReorder: false, sectionID: "hall", section: "Hall")
            case .outOfParent:
                Placement(isReorder: false, sectionID: "hall", section: "Hall", previousParents: ["theirs"])
            case .noSection: Placement(isReorder: false)
            }
        }

        /// Where the undo's request says it goes back to.
        var origin: Placement {
            switch self {
            case .order, .subtaskOrder: target
            case .section, .noSection, .sectionWithOrder:
                Placement(isReorder: false, sectionID: "kitchen", section: "Kitchen")
            case .outOfParent: Placement(isReorder: false, parents: ["theirs"])
            case .series: Placement(isReorder: false)
            }
        }

        /// `task` in its new place.
        func applied(to task: TaskItem) -> TaskItem {
            var task = task
            switch self {
            case .order, .subtaskOrder: task.position -= 500
            case .section, .series: task.sectionID = "hall"
            case .noSection: task.sectionID = nil
            case .sectionWithOrder, .outOfParent:
                task.sectionID = "hall"
                task.parentID = nil
                task.position += 500
            }
            return task
        }

        /// The command the lists and the task detail build for it.
        func command(_ task: TaskItem) throws -> Command {
            let edited = applied(to: task)
            let command: Command?
            switch self {
            case .order, .subtaskOrder: command = Command.update(task, to: edited)
            default:
                var placement = edited.placement
                if edited.position != task.position { placement.position = edited.position }
                command = Command.move(task, to: placement)
            }
            return try #require(command)
        }
    }

    // MARK: - Approved

    @Test(
        "A new place is asked about once, with exactly what is sent; undo and redo ask again",
        arguments: Place.allCases, StoreKind.allCases)
    func approvedPlace(_ place: Place, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer, kind: kind)
        let before = try await task(h, place.taskID)
        let after = place.applied(to: before)
        let command = try place.command(before)
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.operation == .placeTask(place.target))
        #expect(request.commandID == command.id && request.taskID == place.taskID && request.title == before.title)
        #expect(request.sourceProjectID == "renovation" && request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex" && request.destinationName == "Renovation" && request.taskCount == 1)
        #expect(
            request.names
                == .init(
                    parent: place == .subtaskOrder ? "Paint" : nil,
                    previousParent: place == .outOfParent ? "Paint" : nil))
        #expect(request.keptRule == nil && request.contents.isEmpty)
        #expect(request.contentRevision.count == place.fields.count)
        #expect(Set(request.contentRevision.map(\.field)) == place.fields)
        for write in request.contentRevision {
            let field = try #require(TaskField(rawValue: write.field))
            #expect(write.entity == .task && write.id == place.taskID.rawValue)
            #expect(write.value == .json(field.value(of: after)))
            #expect(write.previous == .json(field.value(of: before)))
        }

        let ops = try await h.outbox()
        #expect(ops.count == place.fields.count && Set(ops.map(\.field)) == place.fields)
        #expect(ops.allSatisfy { $0.entity == .task(place.taskID) })
        let recorded = try await intents(h)
        #expect(Set(recorded.map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(recorded.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" })
        #expect(try await task(h, place.taskID) == after)
        #expect(try await sent(h).count == ops.count)

        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        let back = try #require(await confirmer.requests.last)
        #expect(await confirmer.requests.count == 2)
        #expect(back.operation == .placeTask(place.origin) && back.commandID == undo)
        #expect(back.names == .init(parent: [Place.subtaskOrder, .outOfParent].contains(place) ? "Paint" : nil))
        #expect(Set(back.contentRevision.map(\.field)) == place.fields)
        #expect(try await task(h, place.taskID) == before)
        try await sent(h)

        try await attempt(h, undo)
        try await repository.undo(undo)
        #expect(await confirmer.requests.count == 3)
        #expect(await confirmer.requests.last?.operation == request.operation)
        #expect(try await task(h, place.taskID) == after)
        #expect(try await intents(h).count == 3 * place.fields.count)
        try await sent(h)
    }

    @Test("Undo of an unsent place drops it without asking, and its redo asks", arguments: Place.allCases)
    func unsentPlace(_ place: Place) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer)
        let before = try await task(h, place.taskID)
        let command = try place.command(before)
        try await repository.perform(command)
        let undo = try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await task(h, place.taskID) == before)

        try await repository.undo(undo)
        #expect(await confirmer.requests.map(\.operation) == [.placeTask(place.target), .placeTask(place.target)])
        #expect(try await task(h, place.taskID) == place.applied(to: before))
        #expect(try await sent(h).count == place.fields.count)
    }

    @Test("The answer about one place never covers the next command")
    func oneAnswerPerPlace() async throws {
        let confirmer = Confirmer { request in
            if case let .placeTask(place) = request.operation { !place.isReorder } else { false }
        }
        let (h, repository) = try await placed(confirmer)
        try await repository.perform(try Place.section.command(try await task(h, "theirs")))
        let moved = try await stored(h)
        try #require(moved.ops.count == 3 && moved.intents.count == 3)
        // The same task, and a neighbour that is renumbered with it.
        for place in [Place.order, .subtaskOrder] {
            let command = try place.command(try await task(h, place.taskID))
            await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        }
        #expect(await confirmer.requests.map(\.taskID) == ["theirs", "theirs", "prime"])
        #expect(try await stored(h) == moved)
        try await sent(h)
    }

    @Test("A series with an open occurrence takes a new order, but no other section")
    func seriesWithOccurrence() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer)
        _ = try await h.store.write { tx in try Undescribed.occurrence.prepare(in: tx) }
        let weekly = try await task(h, "weekly")
        let move = try Place.series.command(weekly)
        await #expect(throws: CommandError.unsupported("weekly", .recurringSeriesWithOpenOccurrences)) {
            try await repository.perform(move)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await h.outbox().isEmpty)

        try await repository.perform(
            .update(
                id: .generate(), taskID: "weekly",
                changes: TaskChanges(position: .init(old: weekly.position, new: weekly.position + 1))))
        #expect(await confirmer.requests.map(\.operation) == [.placeTask(.init(isReorder: true))])
        #expect(try await sent(h).map(\.entityId) == ["weekly"])
    }

    @Test("A place in a personal project is never asked about", arguments: StoreKind.allCases)
    func personalPlace(kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer, kind: kind)
        let own = try await task(h, "own")
        let move = Command.move(own, to: TaskPlacement(projectID: "garden", sectionID: "beds"))
        try await repository.perform(try #require(move))
        try await repository.perform(
            .update(
                id: .generate(), taskID: "own",
                changes: TaskChanges(position: .init(old: own.position, new: own.position + 1))))
        #expect(await confirmer.requests.isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await task(h, "own").sectionID == "beds")
        #expect(try await sent(h).count == 4)
    }

    // MARK: - Declined or changed

    @Test("Declining a new place writes nothing", arguments: Place.allCases)
    func declinedPlace(_ place: Place) async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await placed(confirmer)
        let before = try await stored(h)
        let command = try place.command(try await task(h, place.taskID))
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await repository.undo(command.id) }
    }

    @Test("Declining the undo of a sent move leaves the task there and the undo on offer")
    func declinedPlaceUndo() async throws {
        let confirmer = Confirmer { $0.operation == .placeTask(Place.section.target) }
        let (h, repository) = try await placed(confirmer)
        let command = try Place.section.command(try await task(h, "theirs"))
        try await repository.perform(command)
        try await attempt(h, command.id)
        let before = try await stored(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(command.id) }
            #expect(try await stored(h) == before)
        }
        #expect(await confirmer.requests.count == 3)
    }

    /// What somebody else changes between the question and the write.
    enum Shift: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case position, section, parent, sectionName, sectionDeleted, sectionElsewhere, archived, projectDeleted
        case title, moved, owner, unshared, account

        var testDescription: String { rawValue }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .position: try Tests.write(.position, of: "theirs", in: tx) { $0.position += 7 }
            case .section: try Tests.write(.sectionID, of: "theirs", in: tx) { $0.sectionID = nil }
            case .parent: try Tests.write(.parentID, of: "theirs", in: tx) { $0.parentID = "weekly" }
            case .sectionName: try Tests.editSections(in: tx) { $0.name += " 2" }
            case .sectionDeleted: try Tests.editSections(in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .sectionElsewhere: try Tests.editSections(in: tx) { $0.projectID = "loft" }
            case .archived:
                var project = try #require(try tx.project("renovation"))
                project.isArchived = true
                try tx.upsertProject(project)
            case .projectDeleted: try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate)
            case .title, .moved, .owner, .unshared, .account:
                try #require(Tests.Interference(rawValue: rawValue)).apply(to: "theirs", in: tx)
            }
        }
    }

    @Test(
        "What changes while the user is asked refuses the new place", arguments: Shift.allCases,
        [Place.order, .sectionWithOrder])
    func placeInterrupted(_ shift: Shift, _ place: Place) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try shift.apply(in: tx) }
        let (h, repository) = try await placed(confirmer)
        let command = try place.command(try await task(h, "theirs"))
        box.store = h.store
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        let section: SectionID? = shift == .section ? nil : "kitchen"
        #expect(try await task(h, "theirs").sectionID == section)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test(
        "A parent that is renamed or moved while the user is asked refuses its subtask's new place",
        arguments: [Shift.title, .parent], [Place.subtaskOrder, .outOfParent])
    func parentInterrupted(_ shift: Shift, _ place: Place) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try shift.apply(in: tx) }
        let (h, repository) = try await placed(confirmer)
        let before = try await task(h, "prime")
        let command = try place.command(before)
        box.store = h.store
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await task(h, "prime") == before)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A subtask goes back only under the parents the user was shown, and a new question shows the others")
    func parentMovedDuringUndo() async throws {
        let box = StoreBox()
        let confirmer = Confirmer { _ in
            // Set only for the first undo: the move before it is confirmed undisturbed.
            guard let store = box.store else { return true }
            box.store = nil
            try? await store.write { tx in try Shift.parent.apply(in: tx) }
            return true
        }
        let (h, repository) = try await placed(confirmer)
        let before = try await task(h, "prime")
        let command = try Place.outOfParent.command(before)
        try await repository.perform(command)
        try await attempt(h, command.id)
        let moved = try await task(h, "prime")
        let queued = try await h.outbox()

        box.store = h.store
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(command.id) }
        #expect(await confirmer.requests.last?.operation == .placeTask(Place.outOfParent.origin))
        #expect(try await task(h, "prime") == moved)
        #expect(try await h.outbox() == queued)

        try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 3)
        let asked = SharedDisclosureRequest.Placement(isReorder: false, parents: ["theirs", "weekly"])
        #expect(await confirmer.requests.last?.operation == .placeTask(asked))
        #expect(try await task(h, "prime") == before)
    }

    @Test(
        "A change that is not about the place stays, and doesn't refuse it",
        arguments: [Interference.notes, .priority], [Place.order, .section])
    func unrelatedWhileAsked(_ interference: Interference, _ place: Place) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try interference.apply(to: "theirs", in: tx) }
        let (h, repository) = try await placed(confirmer)
        let before = try await task(h, "theirs")
        let command = try place.command(before)
        box.store = h.store
        try await repository.perform(command)
        let after = try await task(h, "theirs")
        #expect(after.placement == place.applied(to: before).placement)
        #expect(after.position == place.applied(to: before).position)
        #expect(interference == .notes ? after.notes == "Changed elsewhere" : after.priority == 1)
        #expect(try await Set(h.outbox().map(\.field)) == place.fields)
    }

    @Test(
        "A task that no longer stands where the list showed it is not asked about",
        arguments: [
            (.position, .order), (.position, .sectionWithOrder), (.section, .section), (.parent, .section),
        ] as [(Shift, Place)])
    func stalePlace(_ shift: Shift, _ place: Place) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer)
        let command = try place.command(try await task(h, "theirs"))
        try await h.store.write { tx in try shift.apply(in: tx) }
        let before = try await stored(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    /// What keeps a task from going back to its old place.
    enum Obstacle: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case reordered, movedOn, sectionDeleted, parentDeleted, parentMoved, parentBelow, projectArchived

        var testDescription: String { rawValue }

        var place: Place {
            switch self {
            case .reordered: .order
            case .movedOn, .sectionDeleted, .projectArchived: .section
            case .parentDeleted, .parentMoved, .parentBelow: .outOfParent
            }
        }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .reordered: try Shift.position.apply(in: tx)
            case .movedOn: try Shift.section.apply(in: tx)
            case .sectionDeleted: try Shift.sectionDeleted.apply(in: tx)
            case .projectArchived: try Shift.archived.apply(in: tx)
            case .parentDeleted:
                try Tests.write(.deletedAt, of: "theirs", in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .parentMoved: try Tests.write(.projectID, of: "theirs", in: tx) { $0.projectID = "loft" }
            // Its old parent became its subtask: going back would put it under itself.
            case .parentBelow: try Tests.write(.parentID, of: "theirs", in: tx) { $0.parentID = "prime" }
            }
        }
    }

    @Test("Undo never overrides a later change or puts a task where it can't be", arguments: Obstacle.allCases)
    func obstructedUndo(_ obstacle: Obstacle) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer)
        let command = try obstacle.place.command(try await task(h, obstacle.place.taskID))
        try await repository.perform(command)
        try await attempt(h, command.id)
        try await h.store.write { tx in try obstacle.apply(in: tx) }
        let before = try await stored(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(command.id) }
        }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    // MARK: - Refused before asking

    @Test("A viewer is not asked about a place they may not change", arguments: Place.allCases)
    func viewerPlace(_ place: Place) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer, role: "viewer")
        let before = try await stored(h)
        let command = try place.command(try await task(h, place.taskID))
        await #expect(throws: CommandError.unsupported(place.taskID, .readOnlyProject)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    /// Places that aren't proven to be in the live shared project, or can't be shown.
    enum Unplaceable: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case personalSection, otherSharedSection, unknownSection, deletedSection, sealedSection, unnamedSection
        case newParent, ownSubtask, unknownParent, archived, projectDeleted, sealedTitle, withTitle

        var testDescription: String { rawValue }

        /// Changes the store and returns the command nobody may be asked about.
        func prepare(in tx: any LocalStoreTransaction) throws -> Command {
            typealias Tests = LiveSharedEditApprovalTests
            var place = TaskPlacement(projectID: "renovation", sectionID: "hall")
            switch self {
            case .personalSection: place.sectionID = "beds"
            case .otherSharedSection: place.sectionID = "attic"
            case .unknownSection: place.sectionID = "nowhere"
            case .deletedSection:
                try Tests.editSections(["hall"], in: tx) { $0.deletedAt = Fixtures.referenceDate }
            case .sealedSection: try Tests.editSections(["hall"], in: tx) { $0.name = "enc:v1:abc" }
            case .unnamedSection: try Tests.editSections(["hall"], in: tx) { $0.name = "" }
            case .newParent: place.parentID = "weekly"
            case .ownSubtask: place.parentID = "prime"
            case .unknownParent:
                let prime = try #require(try tx.task("prime"))
                try tx.removeTask("theirs")
                return try Place.subtaskOrder.command(prime)
            case .archived: try Shift.archived.apply(in: tx)
            case .projectDeleted: try Shift.projectDeleted.apply(in: tx)
            case .sealedTitle: try Tests.write(.title, of: "theirs", in: tx) { $0.title = "enc:v1:abc" }
            case .withTitle:
                let theirs = try #require(try tx.task("theirs"))
                return .update(
                    id: .generate(), taskID: "theirs",
                    changes: TaskChanges(
                        title: .init(old: theirs.title, new: "Paint door"),
                        position: .init(old: theirs.position, new: theirs.position + 1)))
            }
            let task = try #require(try tx.task("theirs"))
            return try #require(Command.move(task, to: place))
        }
    }

    @Test("A place that isn't proven is refused, and nobody is asked", arguments: Unplaceable.allCases)
    func unprovenPlace(_ unplaceable: Unplaceable) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await placed(confirmer)
        let command = try await h.store.write { tx in try unplaceable.prepare(in: tx) }
        let before = try await stored(h)
        await #expect(throws: CommandError.unsupported(command.taskID, .readOnlyProject)) {
            try await repository.perform(command)
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test("Only an order alone, or a move inside the task's own project, can be approved")
    func supportedPlaces() {
        let task = TaskItem(
            id: "theirs", title: "Paint", projectID: "renovation", sectionID: "kitchen",
            createdAt: Fixtures.referenceDate, position: 10)
        func isSupported(_ command: Command, of stored: TaskItem? = nil) -> Bool {
            SharedTextApproval.isSupported(command, previous: stored ?? task, user: "u-me")
        }
        func order(_ old: Double, _ new: Double, title: FieldChange<String>? = nil) -> Command {
            let changes = TaskChanges(title: title, position: .init(old: old, new: new))
            return .update(id: .generate(), taskID: task.id, changes: changes)
        }
        func move(_ to: TaskPlacement, from: TaskPlacement? = nil) -> Command {
            .move(id: .generate(), taskID: task.id, from: from ?? task.placement, to: to)
        }
        #expect(isSupported(order(10, 5)))
        #expect(!isSupported(order(10, 10)))
        #expect(!isSupported(order(10, .infinity)))
        #expect(!isSupported(order(.nan, 5)))
        #expect(!isSupported(order(10, 5, title: .init(old: "Paint", new: "Paint door"))))

        let hall = TaskPlacement(projectID: "renovation", sectionID: "hall")
        #expect(isSupported(move(hall)))
        #expect(!isSupported(move(task.placement)))
        #expect(!isSupported(move(TaskPlacement(projectID: "loft"))))
        #expect(!isSupported(move(.none)))
        var other = hall
        other.workspace = WorkspaceAssignment("work")
        #expect(!isSupported(move(other)))
        // A position without the one it replaces can't be undone.
        other = hall
        other.position = 5
        #expect(!isSupported(move(other)))
        var from = task.placement
        from.position = 10
        #expect(isSupported(move(other, from: from)))
        other.position = .infinity
        #expect(!isSupported(move(other, from: from)))

        var inbox = task
        inbox.projectID = nil
        #expect(!isSupported(.move(id: .generate(), taskID: task.id, from: inbox.placement, to: .none), of: inbox))
    }
}
#endif
