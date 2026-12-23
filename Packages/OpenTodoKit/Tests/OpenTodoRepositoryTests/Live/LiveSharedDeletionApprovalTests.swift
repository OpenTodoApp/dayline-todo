#if canImport(CryptoKit)
import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing

@testable import OpenTodoRepository

/// Issue #81: deleting a task of a shared project from an encrypted account, taking that back,
/// and restoring one from the Trash. Every command asks for itself and writes only `deleted_at`,
/// for the task as the user was shown it.
extension LiveSharedEditApprovalTests {
    /// The value of `deleted_at` for a task that is not deleted.
    private static let null = FieldValue.json(Data("null".utf8))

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

    /// Puts tasks in the Trash as another member's client does.
    private func trash(_ h: Harness, _ ids: [TaskID], at date: Date = Fixtures.referenceDate) async throws {
        try await h.store.write { tx in
            for id in ids { try Self.write(.deletedAt, of: id, in: tx) { $0.deletedAt = date } }
        }
    }

    /// Gives `id` notes that every member can read.
    private func annotate(_ h: Harness, _ id: TaskID, _ notes: String) async throws {
        try await h.store.write { tx in try Self.write(.description, of: id, in: tx) { $0.notes = notes } }
    }

    /// What changes between the question and the write.
    enum Interference: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, notes, priority, moved, owner, unshared, account

        var testDescription: String { rawValue }

        func apply(to id: TaskID, in tx: any LocalStoreTransaction) throws {
            var memberships = try TeamDirectory.read(tx)
            let index = try #require(memberships.firstIndex { $0.projectID == "renovation" })
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .title: try Tests.write(.title, of: id, in: tx) { $0.title = "Changed elsewhere" }
            case .notes: try Tests.write(.description, of: id, in: tx) { $0.notes = "Changed elsewhere" }
            case .priority: try Tests.write(.priority, of: id, in: tx) { $0.priority = 1 }
            case .moved: try Tests.write(.projectID, of: id, in: tx) { $0.projectID = "loft" }
            case .owner: memberships[index].ownerID = "u-sam"
            case .unshared: memberships.remove(at: index)
            case .account: try tx.setSyncMetadata(Data("u-other".utf8), for: AccountIdentity.key)
            }
            try tx.setSyncMetadata(JSONCoding.encode(memberships), for: "memberships")
        }
    }

    /// Confirms every request, and applies `change` to the store while the request `at` is shown.
    private func interrupted(
        _ box: StoreBox, at number: Int = 1,
        by change: @escaping @Sendable (any LocalStoreTransaction) throws -> Void
    ) -> Confirmer {
        let shown = Counter()
        return Confirmer { _ in
            guard let store = box.store else { return false }
            if shown.next() == number { try? await store.write { tx in try change(tx) } }
            return true
        }
    }

    // MARK: - Deletion

    @Test(
        "Deleting a shared task is asked about once, recorded alone and sent; undo and redo ask again",
        arguments: ["theirs", "prime", "weekly"] as [TaskID], StoreKind.allCases)
    func approvedDeletion(id: TaskID, kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, kind: kind)
        try await annotate(h, id, "Two coats")
        let before = try await task(h, id)
        // As a list offers it: without the notes.
        var listed = before
        listed.notes = nil
        let command = Command.delete(listed)
        try await repository.perform(command)

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.operation == .deleteTask(notes: "Two coats"))
        #expect(request.commandID == command.id && request.taskID == id && request.title == before.title)
        #expect(request.sourceProjectID == "renovation" && request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex" && request.destinationName == "Renovation" && request.taskCount == 1)
        #expect(request.contentRevision.map(\.field) == ["deleted_at"])
        #expect(request.contentRevision.first?.previous == Self.null)
        #expect(request.names == .init(parent: id == "prime" ? "Paint" : nil))
        #expect(request.keptRule == (id == "weekly" ? "every week" : nil))
        let ops = try await h.outbox()
        #expect(ops.map(\.entity) == [.task(id)] && ops.map(\.field) == ["deleted_at"])
        let recorded = try await intents(h)
        #expect(recorded.map(\.opID) == ops.map(\.id.rawValue))
        #expect(recorded.allSatisfy { $0.origin == .shared && $0.projectID == "renovation" })
        #expect(try await task(h, id).isDeleted)
        #expect(try await sent(h).count == 1)

        // Bringing it back publishes nothing but the cleared deletion, and asks.
        try await attempt(h, command.id)
        let undo = try await repository.undo(command.id)
        let restore = try #require(await confirmer.requests.last)
        #expect(await confirmer.requests.count == 2)
        #expect(restore.operation == .createSharedTask(notes: "Two coats") && restore.commandID == undo)
        #expect(restore.contentRevision.map(\.field) == ["deleted_at"])
        #expect(restore.contentRevision.first?.value == Self.null)
        #expect(restore.names == request.names && restore.keptRule == request.keptRule)
        #expect(try await task(h, id) == before)
        #expect(try await sent(h).last?.value == .null)

        // Deleting it again is never taken for the unasked removal of the user's own new task.
        try await attempt(h, undo)
        let redo = try await repository.undo(undo)
        #expect(await confirmer.requests.count == 3)
        #expect(await confirmer.requests.last?.operation == request.operation)
        #expect(try await task(h, id).isDeleted)
        try await sent(h)

        try await attempt(h, redo)
        try await repository.undo(redo)
        #expect(await confirmer.requests.count == 4)
        #expect(try await task(h, id) == before)
        #expect(try await intents(h).count == 4)
        try await sent(h)
    }

    @Test("Undo of an unsent deletion drops it without asking, and its redo asks")
    func unsentDeletion() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let before = try await task(h, "theirs")
        let command = Command.delete(before)
        try await repository.perform(command)
        let undo = try await repository.undo(command.id)
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
        #expect(try await task(h, "theirs") == before)

        try await repository.undo(undo)
        let deletion = SharedDisclosureRequest.Operation.deleteTask(notes: before.notes)
        #expect(await confirmer.requests.map(\.operation) == [deletion, deletion])
        #expect(try await task(h, "theirs").isDeleted)
        #expect(try await sent(h).map(\.field) == ["deleted_at"])
    }

    @Test("A task and its subtask are asked about one by one, and come back from the subtask up")
    func deletedSubtree() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let (parent, child) = (try await task(h, "theirs"), try await task(h, "prime"))
        let date = h.clock.now
        let first = try await repository.perform(.delete(parent, at: date))
        let second = try await repository.perform(.delete(child, at: date))
        #expect(await confirmer.requests.map(\.taskID) == ["theirs", "prime"])
        #expect(await confirmer.requests.map(\.taskCount) == [1, 1])
        #expect(await confirmer.requests.last?.names.parent == "Paint")
        #expect(try await task(h, "prime").deletedAt == task(h, "theirs").deletedAt)
        try await sent(h)

        try await attempt(h, first)
        try await attempt(h, second)
        try await repository.undo(second)
        #expect(try await task(h, "theirs").isDeleted)
        try await repository.undo(first)
        #expect(await confirmer.requests.map(\.taskID) == ["theirs", "prime", "prime", "theirs"])
        #expect(try await task(h, "theirs") == parent)
        #expect(try await task(h, "prime") == child)
        try await sent(h)
    }

    @Test("Declining a deletion writes nothing")
    func declinedDeletion() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        let command = Command.delete(try await task(h, "theirs"))
        await #expect(throws: SharedDisclosureError.declined) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
        await #expect(throws: CommandError.unknownCommand(command.id)) { try await repository.undo(command.id) }
    }

    @Test("Declining the undo of a deletion leaves the task in the Trash and the undo on offer")
    func declinedUndo() async throws {
        let confirmer = Confirmer { request in
            if case .deleteTask = request.operation { true } else { false }
        }
        let (h, repository) = try await session(confirmer)
        let id = try await repository.perform(.delete(try await task(h, "theirs")))
        try await attempt(h, id)
        let before = try await stored(h)
        for _ in 0..<2 {
            await #expect(throws: SharedDisclosureError.declined) { try await repository.undo(id) }
            #expect(try await stored(h) == before)
        }
        #expect(await confirmer.requests.count == 3)
    }

    @Test("What changes while the user is asked refuses the deletion", arguments: Interference.allCases)
    func deletionInterrupted(_ interference: Interference) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try interference.apply(to: "theirs", in: tx) }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let command = Command.delete(try await task(h, "theirs"))
        await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await !task(h, "theirs").isDeleted)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A task that somebody else deletes while the user is asked is not deleted again")
    func deletedWhileAsked() async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in
            try Self.write(.deletedAt, of: "theirs", in: tx) { $0.deletedAt = Fixtures.referenceDate }
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let command = Command.delete(try await task(h, "theirs"))
        await #expect(throws: CommandError.taskNotFound("theirs")) { try await repository.perform(command) }
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test("A viewer is not asked about a deletion or a restore they may not make")
    func viewerDeletion() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, role: "viewer")
        let before = try await stored(h)
        let command = Command.delete(try await task(h, "theirs"))
        await #expect(throws: CommandError.unsupported("theirs", .readOnlyProject)) {
            try await repository.perform(command)
        }
        await #expect(throws: TrashRestoreError.forbidden) { try await repository.restore(.task("gone")) }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    /// Tasks nobody can be told enough about.
    enum Undescribed: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case title, notes, rule, occurrence, parentTitle, unknownParent

        var testDescription: String { rawValue }

        /// Changes the store and returns the task to delete.
        func prepare(in tx: any LocalStoreTransaction) throws -> TaskID {
            typealias Tests = LiveSharedEditApprovalTests
            switch self {
            case .title:
                try Tests.write(.title, of: "theirs", in: tx) { $0.title = "enc:v1:abc" }
                return "theirs"
            case .notes:
                try Tests.write(.description, of: "theirs", in: tx) { $0.notes = "enc:v1:abc" }
                return "theirs"
            case .rule:
                let rule = Data("true".utf8)
                let ts = try tx.fieldRegister(.task("weekly"), field: "recurrence")?.ts ?? 0
                try tx.recordFieldRegister(
                    FieldRegister(
                        entity: .task("weekly"), field: "recurrence", value: rule, ts: ts + 1, device: "other-device"))
                var weekly = try #require(try tx.task("weekly"))
                weekly.serverFacts = TaskServerFacts(values: [.recurrence: rule])
                try tx.upsertTask(weekly)
                return "weekly"
            case .occurrence:
                let date = CalendarDay(year: 2026, month: 3, day: 19)
                let id = TaskID.occurrenceRecord(of: "weekly", on: date)
                try tx.upsertTask(
                    TaskItem(
                        id: id, title: "Air", due: .floating(date, hour: 9, minute: 30), projectID: "renovation",
                        createdAt: Fixtures.referenceDate,
                        serverFacts: TaskServerFacts(seriesID: "weekly", occurrenceDate: date)))
                for (field, value) in [("series_id", "weekly"), ("occurrence_date", date.description)] {
                    try tx.recordFieldRegister(
                        FieldRegister(
                            entity: .task(id), field: field, value: JSONCoding.encode(value), ts: 2,
                            device: "other-device"))
                }
                return id
            case .parentTitle:
                try Tests.write(.title, of: "theirs", in: tx) { $0.title = "enc:v1:abc" }
                return "prime"
            case .unknownParent:
                try tx.removeTask("theirs")
                return "prime"
            }
        }
    }

    @Test(
        "A task that can't be shown, or whose project isn't proven, is not deleted and nobody is asked",
        arguments: Undescribed.allCases)
    func undescribedDeletion(_ undescribed: Undescribed) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await h.store.write { tx in try undescribed.prepare(in: tx) }
        let before = try await stored(h)
        let command = Command.delete(try await task(h, id))
        switch undescribed {
        case .title, .notes, .rule:
            await #expect(throws: CommandError.unsupported(id, .readOnlyProject)) {
                try await repository.perform(command)
            }
        case .occurrence:
            await #expect(throws: CommandError.unsupported(id, .occurrenceDelete)) {
                try await repository.perform(command)
            }
        case .parentTitle, .unknownParent:
            await #expect(throws: SharedDisclosureError.changed) { try await repository.perform(command) }
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
        #expect(try await !task(h, id).isDeleted)
    }

    // MARK: - Undo after the task went on

    /// What happened to a task after its deletion was sent.
    enum Aftermath: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case edited, restored, deletedAgain, purged, archived, projectDeleted

        var testDescription: String { rawValue }

        func apply(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            let later = Fixtures.referenceDate.addingTimeInterval(60)
            switch self {
            case .edited: try Tests.write(.description, of: "theirs", in: tx) { $0.notes = "Changed elsewhere" }
            case .restored: try Tests.write(.deletedAt, of: "theirs", in: tx) { $0.deletedAt = nil }
            case .deletedAgain: try Tests.write(.deletedAt, of: "theirs", in: tx) { $0.deletedAt = later }
            case .purged: try tx.removeTask("theirs")
            case .archived:
                var project = try #require(try tx.project("renovation"))
                project.isArchived = true
                try tx.upsertProject(project)
            case .projectDeleted: try tx.setProjectDeletedAt("renovation", later)
            }
        }
    }

    @Test(
        "The undo of a deletion brings back only the task it deleted, where it can still go",
        arguments: Aftermath.allCases)
    func undoAfterwards(_ aftermath: Aftermath) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await repository.perform(.delete(try await task(h, "theirs")))
        try await attempt(h, id)
        try await h.store.write { tx in try aftermath.apply(in: tx) }
        let before = try await stored(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    @Test("What changes while the user is asked refuses the undo of a deletion", arguments: Interference.allCases)
    func undoInterrupted(_ interference: Interference) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box, at: 2) { tx in try interference.apply(to: "theirs", in: tx) }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        let id = try await repository.perform(.delete(try await task(h, "theirs")))
        try await attempt(h, id)
        let ops = try await h.outbox()
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(id) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await task(h, "theirs").isDeleted)
        #expect(try await h.outbox() == ops)
    }

    @Test("The redo of a deletion never takes a task that somebody changed since")
    func redoAfterEdit() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        let id = try await repository.perform(.delete(try await task(h, "theirs")))
        try await attempt(h, id)
        let undo = try await repository.undo(id)
        try await attempt(h, undo)
        try await annotate(h, "theirs", "Changed elsewhere")
        let before = try await stored(h)
        await #expect(throws: SharedDisclosureError.changed) { try await repository.undo(undo) }
        #expect(await confirmer.requests.count == 2)
        #expect(try await stored(h) == before)
    }

    // MARK: - Trash

    @Test("Restoring a shared task from the Trash asks with its contents and is sent", arguments: StoreKind.allCases)
    func approvedRestore(kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, kind: kind)
        try await annotate(h, "gone", "Grit 120")
        let deletedAt = try await task(h, "gone").deletedAt.map(JSONCoding.milliseconds)
        try await repository.restore(.task("gone"))

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.operation == .createSharedTask(notes: "Grit 120"))
        #expect(request.taskID == "gone" && request.title == "Sand" && request.taskCount == 1)
        #expect(request.sourceProjectID == "renovation" && request.destinationProjectID == "renovation")
        #expect(request.ownerID == "u-alex" && request.destinationName == "Renovation" && request.names == .init())
        #expect(
            request.contentRevision == [
                FieldWrite(
                    .task, "gone", "deleted_at", Self.null, previous: .json(JSONCoding.encode(deletedAt)))
            ])
        let ops = try await h.outbox()
        #expect(ops.map(\.entity) == [.task("gone")] && ops.map(\.commandID) == [request.commandID])
        #expect(try await intents(h).map(\.opID) == ops.map(\.id.rawValue))
        #expect(try await !task(h, "gone").isDeleted)
        #expect(try await task(h, "gone").notes == "Grit 120")
        #expect(try await sent(h).map(\.value) == [.null])

        // Already back: nothing to ask or write.
        try await repository.restore(.task("gone"))
        #expect(await confirmer.requests.count == 1)
        #expect(try await h.outbox() == ops)
    }

    @Test("A task comes back with the subtasks deleted with it, in one question", arguments: StoreKind.allCases)
    func restoredTree(kind: StoreKind) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer, kind: kind)
        let (parent, child) = (try await task(h, "theirs"), try await task(h, "prime"))
        try await trash(h, ["theirs", "prime"])
        try await repository.restore(.task("theirs"))

        let request = try #require(await confirmer.requests.first)
        #expect(await confirmer.requests.count == 1)
        #expect(request.taskID == "theirs" && request.taskCount == 2)
        #expect(request.contentRevision.map(\.id) == ["theirs", "prime"])
        #expect(request.contentRevision.allSatisfy { $0.field == "deleted_at" && $0.value == Self.null })
        let ops = try await h.outbox()
        #expect(ops.map(\.entity) == [.task("theirs"), .task("prime")])
        #expect(Set(ops.map(\.commandID)) == [request.commandID])
        #expect(Set(try await intents(h).map(\.opID)) == Set(ops.map(\.id.rawValue)))
        #expect(try await task(h, "theirs") == parent)
        #expect(try await task(h, "prime") == child)
        #expect(try await sent(h).count == 2)
    }

    @Test("A subtask comes back under its live parent, or without the one that stays in the Trash")
    func restoredSubtask() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await trash(h, ["prime"])
        try await repository.restore(.task("prime"))
        #expect(await confirmer.requests.last?.names.parent == "Paint")
        #expect(await confirmer.requests.last?.contentRevision.map(\.field) == ["deleted_at"])
        #expect(try await task(h, "prime").parentID == "theirs")

        let (other, second) = try await session(confirmer)
        try await trash(other, ["prime"])
        try await trash(other, ["theirs"], at: Fixtures.referenceDate.addingTimeInterval(60))
        try await second.restore(.task("prime"))
        let request = try #require(await confirmer.requests.last)
        #expect(await confirmer.requests.count == 2)
        #expect(request.names.parent == nil && request.taskCount == 1)
        #expect(request.contentRevision.map(\.field) == ["deleted_at", "parent_id"])
        #expect(
            request.contentRevision.last
                == FieldWrite(
                    .task, "prime", "parent_id", Self.null, previous: .json(JSONCoding.encode("theirs"))))
        #expect(try await task(other, "prime").parentID == nil)
        #expect(try await task(other, "theirs").isDeleted)
        #expect(try await sent(other).count == 2)
    }

    @Test("Declining a restore writes nothing and reports no failure")
    func declinedRestore() async throws {
        let confirmer = Confirmer { _ in false }
        let (h, repository) = try await session(confirmer)
        let before = try await stored(h)
        await #expect(throws: CancellationError.self) { try await repository.restore(.task("gone")) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await stored(h) == before)
    }

    @Test("What changes while the user is asked refuses the restore", arguments: Interference.allCases)
    func restoreInterrupted(_ interference: Interference) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in try interference.apply(to: "gone", in: tx) }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        await #expect(throws: TrashRestoreError.unavailable) { try await repository.restore(.task("gone")) }
        #expect(await confirmer.requests.count == 1)
        #expect(try await task(h, "gone").isDeleted)
        #expect(try await h.outbox().isEmpty)
        #expect(try await intents(h).isEmpty)
    }

    @Test(
        "A subtask that changes or joins while the user is asked refuses the whole restore",
        arguments: [true, false])
    func treeInterrupted(joins: Bool) async throws {
        let box = StoreBox()
        let confirmer = interrupted(box) { tx in
            if joins {
                try Self.write(.parentID, of: "gone", in: tx) { $0.parentID = "theirs" }
            } else {
                try Self.write(.title, of: "prime", in: tx) { $0.title = "Changed elsewhere" }
            }
        }
        let (h, repository) = try await session(confirmer)
        box.store = h.store
        try await trash(h, ["theirs", "prime"])
        await #expect(throws: TrashRestoreError.unavailable) { try await repository.restore(.task("theirs")) }
        #expect(await confirmer.requests.map(\.taskCount) == [2])
        #expect(try await task(h, "theirs").isDeleted)
        #expect(try await task(h, "prime").isDeleted)
        #expect(try await h.outbox().isEmpty)
    }

    /// Restores that stay refused in a shared project.
    enum Unrestorable: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case encrypted, encryptedSubtask, archived, unknownParent

        var testDescription: String { rawValue }

        var taskID: TaskID {
            switch self {
            case .encrypted, .archived: "gone"
            case .encryptedSubtask: "theirs"
            case .unknownParent: "prime"
            }
        }

        func prepare(in tx: any LocalStoreTransaction) throws {
            typealias Tests = LiveSharedEditApprovalTests
            func trash(_ id: TaskID) throws {
                try Tests.write(.deletedAt, of: id, in: tx) { $0.deletedAt = Fixtures.referenceDate }
            }
            switch self {
            case .encrypted: try Tests.write(.title, of: "gone", in: tx) { $0.title = "enc:v1:abc" }
            case .encryptedSubtask:
                try trash("theirs")
                try trash("prime")
                try Tests.write(.description, of: "prime", in: tx) { $0.notes = "enc:v1:abc" }
            case .archived:
                var project = try #require(try tx.project("renovation"))
                project.isArchived = true
                try tx.upsertProject(project)
            case .unknownParent:
                try trash("prime")
                try tx.removeTask("theirs")
            }
        }
    }

    @Test("A restore this approval doesn't cover is refused as before", arguments: Unrestorable.allCases)
    func refusedRestore(_ unrestorable: Unrestorable) async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await h.store.write { tx in try unrestorable.prepare(in: tx) }
        let before = try await stored(h)
        await #expect(throws: TrashRestoreError.forbidden) {
            try await repository.restore(.task(unrestorable.taskID))
        }
        #expect(await confirmer.requests.isEmpty)
        #expect(try await stored(h) == before)
    }

    @Test("A personal task and a personal copy from the Trash come back without asking")
    func personalRestores() async throws {
        let confirmer = Confirmer()
        let (h, repository) = try await session(confirmer)
        try await trash(h, ["own"])
        try await repository.restore(.task("own"))
        #expect(try await !task(h, "own").isDeleted)
        #expect(try await h.outbox().map(\.entity) == [.task("own")])

        // The shared project is gone, so the Inbox gets a copy and the original stays deleted.
        let (other, second) = try await session(confirmer)
        try await other.store.write { tx in try tx.setProjectDeletedAt("renovation", Fixtures.referenceDate) }
        try await second.restore(.task("gone"))
        #expect(try await task(other, "gone").isDeleted)
        let ops = try await other.outbox()
        #expect(!ops.isEmpty && ops.allSatisfy { $0.entity != .task("gone") })
        #expect(try await intents(other).isEmpty)
        #expect(await confirmer.requests.isEmpty)
    }
}

/// Counts the questions of a confirmer.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }
}
#endif
