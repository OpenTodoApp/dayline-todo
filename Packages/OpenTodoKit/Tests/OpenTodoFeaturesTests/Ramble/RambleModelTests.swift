import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Proposing and saving Ramble's tasks (issue #11): what is read, what is written, and what is
/// checked before a write. Invented texts only.
@Suite("Ramble", .timeLimit(.minutes(1)))
@MainActor
struct RambleModelTests {
    private let repository = RambleTest.repository()

    private nonisolated static let english = "Buy milk tomorrow\nCall Anna\nOrder new glasses"
    private nonisolated static let german = "Morgen Milch kaufen\nAnna anrufen\nBrille bestellen"
    private static let tomorrow = Due.allDay(year: 2026, month: 3, day: 12)

    /// A model that answers `tasks` to every note.
    private static func answering(_ tasks: [RambleProposedTask]) -> RambleProposer {
        RambleProposer(unavailable: { _ in nil }, propose: { _ in tasks })
    }

    private func ramble(
        _ note: String, proposer: RambleProposer = .linesOnly, in other: (any Repository)? = nil,
        accountIsCurrent: @escaping @MainActor () -> Bool = { true },
        sleep: @escaping @Sendable (Duration) async throws -> Void = RambleTest.never
    ) -> (RambleModel, UndoCoordinator) {
        let repository = other ?? repository
        let undo = UndoCoordinator(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate })
        let model = RambleModel(
            speech: .unavailable, proposer: proposer, repository: repository, undo: undo,
            accountIsCurrent: accountIsCurrent, now: { Fixtures.referenceDate },
            calendars: .fixed(Fixtures.referenceCalendar), sleep: sleep)
        model.typeInstead()
        model.transcript = note
        return (model, undo)
    }

    // MARK: Proposing

    @Test("Proposing writes nothing and reads the days on the device", arguments: [english, german])
    func readOnly(note: String) async throws {
        let lines = note.split(separator: "\n").map(String.init)
        let (model, undo) = ramble(
            note, proposer: Self.answering(lines.map { RambleProposedTask(title: $0 + "!", source: $0) }))
        await model.propose()?.value
        #expect(model.stage == .review)
        #expect(model.notice == nil)
        #expect(model.proposals.map(\.source?.text) == lines)
        #expect(model.proposals.map(\.due) == [Self.tomorrow, nil, nil])
        #expect(model.proposals.map(\.title).suffix(2) == lines.suffix(2).map { $0 + "!" })
        #expect(model.canSave)
        #expect(await repository.allTasks().isEmpty)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(undo.latestUndo == nil)
    }

    @Test(
        "Without the model the lines are the tasks, and the notice says why",
        arguments: [RambleProposer.Unavailable.notEnabled, .notReady, .notSupported])
    func unavailable(reason: RambleProposer.Unavailable) async throws {
        let (model, _) = ramble(
            Self.german, proposer: RambleProposer(unavailable: { _ in reason }, propose: { _ in [] }))
        await model.propose()?.value
        #expect(model.proposals.map(\.title) == ["Milch kaufen", "Anna anrufen", "Brille bestellen"])
        #expect(model.proposals.first?.due == Self.tomorrow)
        #expect(model.notice == .unavailable(reason))
        #expect(model.notice?.canRetry == false)
        #expect(model.reviewStart == .task(model.proposals[0].id))
    }

    @Test(
        "An answer that is empty or not from the note falls back to the lines",
        arguments: [
            [], [RambleProposedTask(title: "Book a flight", source: "to Rome")],
            [RambleProposedTask(title: " ", source: "Call Anna")],
        ])
    func badAnswer(tasks: [RambleProposedTask]) async throws {
        let (model, _) = ramble(Self.english, proposer: Self.answering(tasks))
        await model.propose()?.value
        #expect(model.notice == .failed)
        #expect(model.reviewStart == .failure, "Try Again comes before the tasks it would replace")
        #expect(model.proposals.map(\.title) == ["Buy milk", "Call Anna", "Order new glasses"])
        #expect(model.leftOutCount == 0, "The lines leave nothing out")
    }

    @Test("What the note doesn't say is left out of a good answer, with a notice")
    func partlyUngrounded() async throws {
        let (model, _) = ramble(
            Self.english,
            proposer: Self.answering([
                RambleProposedTask(title: "Call Anna", source: "Call Anna"),
                RambleProposedTask(title: "Book a flight", source: "to Rome"),
            ]))
        await model.propose()?.value
        #expect(model.notice == nil)
        #expect(model.proposals.map(\.title) == ["Call Anna"])
        #expect(model.leftOutCount == 1)
    }

    @Test("A model that takes too long gives way to the lines; trying again can use it")
    func timeout() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        defer { open.finish() }
        let calls = Mutex(0)
        let isLate = Mutex(true)
        let modelTime = RambleModel.modelTime
        let (model, _) = ramble(
            Self.english,
            proposer: RambleProposer(unavailable: { _ in nil }) { _ in
                let call = calls.withLock { calls in
                    calls += 1
                    return calls
                }
                // Ignores the cancellation, as a model may.
                if call == 1 { await Task.detached { for await _ in gate { break } }.value }
                return [RambleProposedTask(title: "Call Anna", source: "Call Anna")]
            },
            sleep: { duration in
                guard duration == modelTime, isLate.withLock({ $0 }) else {
                    return try await RambleTest.never(duration)
                }
            })
        await model.propose()?.value
        #expect(model.notice == .timedOut)
        #expect(model.notice?.canRetry == true)
        #expect(model.proposals.count == 3)

        isLate.withLock { $0 = false }
        await model.propose()?.value
        #expect(model.notice == nil)
        #expect(model.proposals.map(\.title) == ["Call Anna"])
    }

    @Test("Stop keeps the note and drops an answer that arrives later")
    func cancelProposing() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (model, _) = ramble(
            Self.english,
            proposer: RambleProposer(unavailable: { _ in nil }) { _ in
                start.yield()
                await Task.detached { for await _ in gate { break } }.value
                return [RambleProposedTask(title: "Call Anna", source: "Call Anna")]
            })
        let run = try #require(model.propose())
        #expect(model.stage == .proposing)
        #expect(!model.canSave)
        for await _ in started { break }
        model.cancelProposing()
        #expect(model.stage == .transcript)
        open.yield()
        await run.value
        #expect(model.stage == .transcript)
        #expect(model.proposals.isEmpty)
        #expect(model.transcript == Self.english)
        await model.propose(usingModel: false)?.value
        #expect(model.proposals.count == 3)
        #expect(model.notice == nil, "Lines were asked for")
    }

    @Test("Stopped or closed while the projects are read, the note never reaches the model", arguments: [false, true])
    func stopBeforeTheModel(closes: Bool) async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (reading, started) = AsyncStream.makeStream(of: Void.self)
        let calls = Mutex(0)
        let slow = FailingWritesRepository(
            base: repository,
            afterProjects: {
                started.yield()
                // Answers although the reader was cancelled, like a read that had already finished.
                await Task.detached { for await _ in gate { break } }.value
            }, fails: { _ in false })
        let (model, _) = ramble(
            Self.english,
            proposer: RambleProposer(unavailable: { _ in nil }) { _ in
                calls.withLock { $0 += 1 }
                return []
            }, in: slow)
        let run = try #require(model.propose())
        for await _ in reading { break }
        if closes { model.end() } else { model.cancelProposing() }
        open.finish()
        await run.value
        // The model is asked in a task of its own, which the run doesn't wait for.
        #expect(await staysTrue { calls.withLock { $0 } == 0 })
        #expect(model.stage == .transcript)
        #expect(model.proposals.isEmpty)
        #expect(model.transcript == Self.english)
    }

    @Test("Projects that can't be read leave the note or the tasks as they are, with the reason")
    func projectsNotRead() async throws {
        let isUnreadable = Mutex(true)
        let failing = FailingWritesRepository(
            base: repository, afterProjects: { if isUnreadable.withLock({ $0 }) { throw AppError.offline } },
            fails: { _ in false })
        let (model, _) = ramble(Self.english, in: failing)
        await model.propose()?.value
        #expect(model.stage == .transcript)
        #expect(model.problem == .notChecked)
        #expect(model.transcript == Self.english)
        #expect(model.canPropose)

        isUnreadable.withLock { $0 = false }
        await model.propose()?.value
        #expect(model.stage == .review)
        #expect(model.problem == nil)
        let reviewed = model.proposals
        #expect(reviewed.count == 3)

        isUnreadable.withLock { $0 = true }
        #expect(await model.save() == false)
        #expect(model.problem == .notChecked)
        #expect(model.proposals == reviewed)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("When Try Again fails too, the edited tasks stay with their IDs")
    func tryAgainFails() async throws {
        let (model, _) = ramble(
            Self.german, proposer: RambleProposer(unavailable: { _ in nil }) { _ in throw AppError.timeout() })
        await model.propose()?.value
        #expect(model.notice == .failed)
        model.setTitle("Hafermilch kaufen", of: model.proposals[0].id)
        model.setSelected(false, of: model.proposals[1].id)
        let reviewed = model.proposals
        await model.propose()?.value
        #expect(model.stage == .review)
        #expect(model.notice == .failed)
        #expect(model.proposals == reviewed)
    }

    @Test("A note too long for the model isn't sent to it, and one far too long isn't read")
    func tooLong() async throws {
        let calls = Mutex(0)
        let note = (1...600).map { "Pack box \($0)" }.joined(separator: "\n")
        try #require(note.count > RambleProposals.modelTextLimit)
        let (model, _) = ramble(
            note,
            proposer: RambleProposer(unavailable: { _ in nil }) { _ in
                calls.withLock { $0 += 1 }
                return []
            })
        await model.propose()?.value
        #expect(calls.withLock { $0 } == 0)
        #expect(model.notice == .tooLong)
        #expect(model.isShortened)
        #expect(model.proposals.count == RambleProposals.limit)
        #expect(!model.canAddTask)
        #expect(model.addTask() == nil)

        model.changeTranscript()
        model.transcript = String(repeating: "a", count: RambleProposals.textLimit + 1)
        #expect(model.isTranscriptTooLong)
        #expect(model.propose() == nil)
    }

    @Test("Only what the note may mean reaches the model: its text and matching project names")
    func whatTheModelReads() async throws {
        let notes = Mutex<[RambleProposer.Note]>([])
        let note = "Water the garden"
        let (model, _) = ramble(
            note,
            proposer: RambleProposer(unavailable: { _ in nil }) { note in
                notes.withLock { $0.append(note) }
                return []
            })
        await model.propose()?.value
        #expect(notes.withLock { $0 } == [RambleProposer.Note(text: note, projectNames: ["Garden"])])
    }

    @Test("Changing the note gives the tasks up; the note keeps the sheet from being swiped away")
    func changeNote() async throws {
        let (model, _) = ramble(Self.english)
        #expect(model.hasWork)
        await model.propose()?.value
        model.changeTranscript()
        #expect(model.stage == .transcript)
        #expect(model.proposals.isEmpty)
        #expect(model.transcript == Self.english)
        model.transcript = " "
        #expect(!model.hasWork)
        #expect(!model.canPropose)
    }

    // MARK: Saving

    @Test("Only the chosen tasks are created, as edited, in one undo step")
    func saveSelected() async throws {
        let (model, undo) = ramble(Self.english)
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        let zoned = Due(
            date: CalendarDay(year: 2026, month: 3, day: 20), time: WallTime(hour: 15),
            timeZoneIdentifier: "America/New_York")
        model.setTitle("Buy oat\nmilk", of: ids[0])
        model.setProject("garden", of: ids[0])
        model.setDue(zoned, of: ids[0])
        model.setSelected(false, of: ids[1])
        #expect(model.proposals.map(\.id) == ids, "Editing keeps the IDs")
        #expect(model.selectedCount == 2)
        #expect(await repository.pendingCommands().isEmpty, "Nothing before Add")

        #expect(await model.save())
        #expect(model.savedCount == 2)
        let milk = try #require(await repository.task(ids[0]))
        #expect(milk.title == "Buy oat milk")
        #expect(milk.projectID == "garden")
        #expect(milk.due == zoned)
        let glasses = try #require(await repository.task(ids[2]))
        #expect(glasses.title == "Order new glasses")
        #expect(glasses.projectID == nil)
        #expect(glasses.due == nil)
        #expect(milk.position < glasses.position, "In the order of the list")
        #expect(await repository.task(ids[1]) == nil)
        #expect(undo.latestUndo?.action == .tasksAdded(title: "Buy oat milk (+1)"))

        await undo.undo()
        #expect(await repository.allTasks().isEmpty)
    }

    @Test("An own task can be added; an empty or repeated one blocks Add")
    func ownTask() async throws {
        let (model, _) = ramble("Call Anna")
        await model.propose()?.value
        let own = try #require(model.addTask())
        #expect(model.issues == [own: .empty])
        #expect(!model.canSave)
        #expect(await model.save() == false)
        model.setTitle("call anna", of: own)
        #expect(model.issues == [own: .duplicate])
        model.setDue(.allDay(model.today), of: own)
        #expect(model.issues.isEmpty)
        #expect(await model.save())
        #expect(await repository.allTasks().count == 2)
    }

    @Test("What failed stays with its ID and is created by the next try, nothing twice")
    func partialFailure() async throws {
        let (model, undo) = ramble(Self.german)
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await model.save() == false)
        #expect(model.stage == .review)
        #expect(model.problem == .notStored(saved: 2, failed: 1))
        #expect(model.proposals.map(\.id) == [ids[0]])
        #expect(model.savedCount == 2)
        #expect(!model.canChangeTranscript, "The note would propose the stored ones again")
        #expect(model.propose() == nil)
        #expect(undo.failure == nil, "Retried here, with the checks")
        #expect(undo.latestUndo?.action == .tasksAdded(title: "Anna anrufen (+1)"))

        #expect(await model.save())
        #expect(model.savedCount == 3)
        let stored = await repository.allTasks()
        #expect(stored.count == 3)
        #expect(Set(stored.map(\.id)) == Set(ids))
    }

    @Test("Declining to share one task keeps it and the ones after it, with their IDs, for the next Add")
    func declinedSharing() async throws {
        let declined = Mutex<TaskID?>(nil)
        let writes = Mutex<[TaskID]>([])
        let asking = FailingWritesRepository(
            base: repository, error: SharedDisclosureError.declined,
            beforeWrite: { command in writes.withLock { $0.append(command.taskID) } },
            fails: { command in declined.withLock { $0 == command.taskID } })
        let (model, undo) = ramble(Self.english, in: asking)
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        declined.withLock { $0 = ids[1] }
        #expect(await model.save() == false)
        #expect(writes.withLock { $0 } == [ids[0], ids[1]], "The third isn't tried")
        #expect(model.problem == .notStored(saved: 1, failed: 2))
        #expect(model.proposals.map(\.id) == [ids[1], ids[2]])
        #expect(undo.failure == nil)

        declined.withLock { $0 = nil }
        #expect(await model.save())
        #expect(model.savedCount == 3)
        let stored = await repository.allTasks()
        #expect(stored.count == 3)
        #expect(Set(stored.map(\.id)) == Set(ids))
    }

    @Test("A task stored although its write reported an error isn't created again")
    func storedWithoutHearing() async throws {
        let base = repository
        let failing = FailingWritesRepository(
            base: base, beforeWrite: { _ = try? await base.perform($0) }, fails: { _ in true })
        let (model, undo) = ramble("Call Anna", in: failing)
        await model.propose()?.value
        let id = model.proposals[0].id
        #expect(await model.save())
        #expect(model.savedCount == 1)
        #expect(undo.failure == nil)
        #expect(await base.allTasks().map(\.id) == [id])
    }

    @Test("While it is unknown whether a task is stored it can't be edited; the next Add finds out")
    func unconfirmed() async throws {
        let base = repository
        let isUnreadable = Mutex(true)
        let writes = Mutex(0)
        let failing = FailingWritesRepository(
            base: base,
            beforeWrite: {
                writes.withLock { $0 += 1 }
                _ = try? await base.perform($0)
            }, failsRead: { _ in isUnreadable.withLock { $0 } }, fails: { _ in true })
        let (model, _) = ramble("Call Anna", in: failing)
        await model.propose()?.value
        let id = model.proposals[0].id
        #expect(await model.save() == false)
        #expect(model.problem == .unconfirmed)
        #expect(!model.canEdit(id))
        #expect(!model.canChangeTranscript)
        model.setTitle("Call Bea", of: id)
        #expect(model.proposals.map(\.title) == ["Call Anna"])
        #expect(await model.save() == false, "Still not readable: nothing is written")
        #expect(model.problem == .unconfirmed)

        isUnreadable.withLock { $0 = false }
        #expect(await model.save())
        #expect(model.savedCount == 1)
        #expect(writes.withLock { $0 } == 1)
        #expect(await base.allTasks().map(\.id) == [id])
    }

    @Test("A failed Add leaves no Try Again that could replace the tasks that are left")
    func failedSaveKeepsTasks() async throws {
        let (model, _) = ramble(
            Self.english, proposer: RambleProposer(unavailable: { _ in nil }) { _ in throw AppError.timeout() })
        await model.propose()?.value
        #expect(model.notice == .failed)
        await repository.setFailure(.throwing(.timeout()))
        #expect(await model.save() == false)
        #expect(model.problem == .notStored(saved: 0, failed: 3))
        #expect(model.notice == nil)
        await repository.setFailure(nil)
        #expect(await model.save())
    }

    // MARK: Checks before a write

    @Test("Nothing is written once another account is open")
    func accountChanged() async throws {
        let isOpen = Mutex(true)
        let (model, _) = ramble(Self.english, accountIsCurrent: { isOpen.withLock { $0 } })
        await model.propose()?.value
        isOpen.withLock { $0 = false }
        #expect(await model.save() == false)
        #expect(model.problem == .accountChanged)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(model.proposals.count == 3)

        isOpen.withLock { $0 = true }
        model.end()
        #expect(await model.save() == false, "The sheet is gone")
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("An account that changes between two tasks gets only the first")
    func accountChangesMeanwhile() async throws {
        let isOpen = Mutex(true)
        let failing = FailingWritesRepository(
            base: repository, beforeWrite: { _ in isOpen.withLock { $0 = false } }, fails: { _ in false })
        let (model, _) = ramble(Self.english, in: failing, accountIsCurrent: { isOpen.withLock { $0 } })
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        #expect(await model.save() == false)
        #expect(model.problem == .accountChanged)
        #expect(await repository.allTasks().map(\.id) == [ids[0]])
        #expect(model.proposals.map(\.id) == [ids[1], ids[2]])
    }

    @Test("Closed while a task is being written, only that one is stored")
    func closedWhileSaving() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (writing, started) = AsyncStream.makeStream(of: Void.self)
        let slow = FailingWritesRepository(
            base: repository,
            beforeWrite: { _ in
                started.yield()
                for await _ in gate { break }
            }, fails: { _ in false })
        let (model, undo) = ramble(Self.english, in: slow)
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        let saving = Task { await model.save() }
        for await _ in writing { break }
        #expect(model.stage == .saving)
        model.end()
        open.finish()
        #expect(await saving.value == false)
        #expect(await repository.allTasks().map(\.id) == [ids[0]])
        #expect(model.savedCount == 1)
        #expect(undo.failure == nil, "Its Retry would write without the checks")
        #expect(undo.latestUndo?.action == .tasksAdded(title: "Buy milk"))
    }

    @Test("A project that was archived or turned view-only stops the save until another is chosen")
    func projectUnavailable() async throws {
        let (model, _) = ramble("Buy seeds for the Garden project\nCall Anna")
        await model.propose()?.value
        let id = model.proposals[0].id
        #expect(model.proposals[0].projectID == "garden")

        await repository.setArchived(true, of: "garden")
        #expect(await model.save() == false)
        #expect(model.problem == .targetsChanged)
        #expect(model.issues == [id: .projectUnavailable])
        #expect(await repository.pendingCommands().isEmpty, "Not even the other one")
        await repository.setArchived(false, of: "garden")
        await repository.setTeam(
            Team(me: "me", memberships: [ProjectMembership(projectID: "garden", role: .viewer)]))
        #expect(!model.canSave, "The list still shows the project as gone")

        model.setProject(nil, of: id)
        #expect(await model.save())
        #expect(await repository.task(id)?.projectID == nil)
    }

    @Test("Another workspace on this device asks first, then takes the tasks")
    func workspaceChanged() async throws {
        let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
        let work = Workspace(id: "ws-work", name: "Work", isDefault: false)
        let base = RambleTest.repository(workspaces: [personal, work])
        let selection = WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore())
        let scoped = WorkspaceScopedRepository(base: base, selection: selection)
        let (model, _) = ramble("Buy seeds for the Garden project\nCall Anna", in: scoped)
        await model.propose()?.value
        let ids = model.proposals.map(\.id)
        #expect(model.workspace?.id == personal.id)
        #expect(!model.targets.contains { $0.id == "website" })

        selection.choose(work.id)
        #expect(await model.save() == false)
        #expect(model.problem == .workspaceChanged)
        #expect(await base.pendingCommands().isEmpty)

        await model.useShownWorkspace()
        #expect(model.problem == nil)
        #expect(model.workspace?.id == work.id)
        #expect(model.targets.map(\.id) == ["website"])
        #expect(model.proposals.map(\.id) == ids)
        #expect(model.proposals.map(\.projectID) == [nil, nil], "Garden isn't in this one")
        #expect(await base.pendingCommands().isEmpty, "The user looks at the list again first")
        #expect(await model.save())
        #expect(await base.allTasks().map(\.workspaceID) == [work.id, work.id])
    }

    @Test("A workspace the account left can't take the tasks")
    func workspaceGone() async throws {
        let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
        let work = Workspace(id: "ws-work", name: "Work", isDefault: false)
        let base = RambleTest.repository(workspaces: [personal, work])
        let selection = WorkspaceSelection(account: "a", store: InMemoryWorkspaceChoiceStore())
        selection.choose(work.id)
        let scoped = WorkspaceScopedRepository(base: base, selection: selection)
        let (model, _) = ramble("Call Anna", in: scoped)
        await model.propose()?.value
        #expect(model.workspace?.id == work.id)
        await base.setWorkspaces([personal])
        #expect(await model.save() == false)
        #expect(model.problem == .workspaceGone)
        #expect(await base.pendingCommands().isEmpty)
    }

    @Test("Sample data never offers the microphone or the model")
    func sampleData() async throws {
        let lists = TaskLists(repository: repository, now: { Fixtures.referenceDate })
        let microphone = FakeMicrophone()
        let model = lists.rambleModel(speech: microphone.speech, proposer: Self.answering([])) { true }
        await model.load(preferred: [Locale(identifier: "en-US")])
        #expect(!model.offersSpeech)
        #expect(model.unavailable == .notSupported)
        #expect(microphone.calls.isEmpty)
    }
}
