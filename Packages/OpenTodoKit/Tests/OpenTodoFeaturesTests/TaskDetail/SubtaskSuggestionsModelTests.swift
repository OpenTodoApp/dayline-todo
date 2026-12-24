import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Suggesting and adding subtasks (issue #46) on sample data: what is read, what is written,
/// and what is checked before a write. Invented texts only.
@Suite("Subtask suggestions")
@MainActor
struct SubtaskSuggestionsModelTests {
    private let repository = makeDetailRepository()
    private let home = P.home.en
    /// "longTitle" in Home, which has a subtask.
    private let parentID = T.longTitle.en

    private nonisolated static let english = "Clear the bed\nOrder gravel\nPlant herbs"
    private nonisolated static let german = "Beet räumen\nKies bestellen\nKräuter pflanzen"

    private static func model(_ steps: [SuggestedStep]) -> SubtaskStepGenerator {
        SubtaskStepGenerator(unavailable: { _ in nil }, generate: { _ in steps })
    }

    private func suggestions(
        _ text: String, title: String = "", generator: SubtaskStepGenerator = .linesOnly, parent: TaskID? = nil
    ) async throws -> (SubtaskSuggestionsModel, UndoCoordinator) {
        let task = try #require(await repository.task(parent ?? parentID))
        let undo = UndoCoordinator(
            repository: repository, toastDuration: .seconds(60), now: { Fixtures.referenceDate })
        let model = SubtaskSuggestionsModel(
            task: task, title: title, notes: text, generator: generator, repository: repository, undo: undo,
            now: { Fixtures.referenceDate })
        return (model, undo)
    }

    private func subtasks() async throws -> [TaskItem] { try await repository.currentSubtasks(of: parentID) }

    // MARK: Suggesting

    @Test("Suggesting writes nothing and keeps the model's order, in English and German", arguments: [english, german])
    func readOnly(text: String) async throws {
        let lines = text.split(separator: "\n").map(String.init)
        let before = await repository.allTasks()
        let (model, undo) = try await suggestions(
            text, generator: Self.model(lines.map { SuggestedStep(title: $0 + "!", source: $0) }))
        await model.suggest()?.value
        #expect(model.stage == .review)
        #expect(model.proposals.map(\.title) == lines.map { $0 + "!" })
        #expect(model.proposals.map(\.source?.text) == lines)
        #expect(model.notice == nil)
        #expect(await repository.allTasks() == before)
        #expect(await repository.pendingCommands().isEmpty)
        #expect(undo.latestUndo == nil)
    }

    @Test(
        "Without the model the lines become the steps, and the notice says why",
        arguments: [SubtaskStepGenerator.Unavailable.notEnabled, .notReady, .notSupported])
    func unavailable(reason: SubtaskStepGenerator.Unavailable) async throws {
        let (model, _) = try await suggestions(
            Self.german, generator: SubtaskStepGenerator(unavailable: { _ in reason }, generate: { _ in [] }))
        await model.suggest()?.value
        #expect(model.proposals.map(\.title) == ["Beet räumen", "Kies bestellen", "Kräuter pflanzen"])
        #expect(model.notice == .unavailable(reason))
        #expect(model.notice?.canRetry == false, "It only explains the steps, so it comes after them")
        #expect(model.reviewStart == .step(model.proposals[0].id))
    }

    @Test("A failed or unfounded answer falls back to the lines; trying again can use the model")
    func generationFails() async throws {
        let answers = Mutex<[[SuggestedStep]?]>([
            nil, [SuggestedStep(title: "Buy a boat", source: "a boat")],
            [SuggestedStep(title: "Order the gravel", source: "Order gravel")],
        ])
        let (model, _) = try await suggestions(
            Self.english,
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in
                guard let steps = answers.withLock({ $0.removeFirst() }) else { throw AppError.timeout() }
                return steps
            })
        for _ in 0..<2 {
            await model.suggest()?.value
            #expect(model.notice == .failed)
            #expect(model.notice?.canRetry == true)
            #expect(model.reviewStart == .failure, "Try Again comes before the steps it would replace")
            #expect(model.proposals.count == 3)
        }
        await model.suggest()?.value
        #expect(model.notice == nil)
        #expect(model.proposals.map(\.title) == ["Order the gravel"])
        #expect(model.reviewStart == .step(model.proposals[0].id))
    }

    @Test("Stopping keeps the text and drops an answer that arrives later")
    func cancel() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let (model, _) = try await suggestions(
            Self.english,
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in
                start.yield()
                // Ignores the cancellation, as a model may.
                await Task.detached { for await _ in gate { break } }.value
                return [SuggestedStep(title: "Order gravel", source: "Order gravel")]
            })
        let run = try #require(model.suggest())
        #expect(model.stage == .suggesting)
        for await _ in started { break }
        model.cancelSuggesting()
        #expect(model.stage == .text)
        open.yield()
        await run.value
        #expect(model.stage == .text)
        #expect(model.proposals.isEmpty)
        #expect(model.text == Self.english)
        await model.suggest(usingModel: false)?.value
        #expect(model.proposals.count == 3)
        #expect(model.notice == nil, "Lines were asked for")
    }

    @Test("Stopping before the run begins never asks the model, and both drafts stay")
    func stopAtOnce() async throws {
        let calls = Mutex(0)
        let (model, _) = try await suggestions(
            "Original notes", title: "Garden",
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in
                calls.withLock { $0 += 1 }
                return []
            })
        model.text = "Buy roses"
        model.choose(.title)
        model.text = "Garden shed"
        let run = try #require(model.suggest())
        model.choose(.notes)
        #expect(model.choice == .title, "The text can't be switched under a run")
        model.cancelSuggesting()
        await run.value
        #expect(calls.withLock { $0 } == 0)
        #expect(model.stage == .text)
        #expect(model.text == "Garden shed")
        model.choose(.notes)
        #expect(model.text == "Buy roses")
    }

    @Test("Stopping Try Again goes back to the listed steps, with their edits and IDs")
    func stopTryAgain() async throws {
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        let (started, start) = AsyncStream.makeStream(of: Void.self)
        let calls = Mutex(0)
        let (model, _) = try await suggestions(
            Self.english,
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in
                let call = calls.withLock { calls in
                    calls += 1
                    return calls
                }
                if call == 1 { throw AppError.timeout() }
                start.yield()
                await Task.detached { for await _ in gate { break } }.value
                return [SuggestedStep(title: "Order the gravel", source: "Order gravel")]
            })
        await model.suggest()?.value
        model.setTitle("Clear the old bed", of: model.proposals[0].id)
        model.setSelected(false, of: model.proposals[1].id)
        let reviewed = model.proposals

        let run = try #require(model.suggest())
        #expect(model.stage == .suggesting)
        #expect(model.hasWork, "A swipe can't drop the steps meanwhile")
        #expect(!model.canAdd)
        for await _ in started { break }
        model.cancelSuggesting()
        #expect(model.stage == .review)
        #expect(model.proposals == reviewed)
        #expect(model.reviewStart == .failure)
        open.yield()
        await run.value
        #expect(model.stage == .review)
        #expect(model.proposals == reviewed, "The late answer is dropped")
        #expect(model.reviewedText == Self.english)
        #expect(await model.add())
        let added = Array(try await subtasks().map(\.id).suffix(2))
        #expect(added == [reviewed[0].id, reviewed[2].id])
    }

    @Test("When Try Again fails too, the edited steps stay with their IDs")
    func tryAgainFails() async throws {
        let (model, _) = try await suggestions(
            Self.german,
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in throw AppError.timeout() })
        await model.suggest()?.value
        model.setTitle("Hochbeet räumen", of: model.proposals[0].id)
        let own = try #require(model.addStep())
        model.setTitle("Schubkarre leihen", of: own)
        let reviewed = model.proposals
        await model.suggest()?.value
        #expect(model.stage == .review)
        #expect(model.notice == .failed)
        #expect(model.proposals == reviewed)
    }

    @Test("Notes come first, the title is the other choice, and encrypted text is never offered")
    func texts() async throws {
        let (both, _) = try await suggestions("Notes", title: "Title")
        #expect(both.choices == [.notes, .title])
        both.choose(.title)
        #expect(both.text == "Title")
        let (title, _) = try await suggestions("enc:v1:abc:def", title: "Title")
        #expect(title.choices == [.title])
        let (none, _) = try await suggestions(" ", title: "enc:v1:abc:def")
        #expect(none.text.isEmpty)
        #expect(!none.canSuggest)
        none.text = String(repeating: "a", count: SubtaskSteps.maximumSourceLength + 1)
        #expect(none.isTextTooLong)
        #expect(none.suggest() == nil)
    }

    // MARK: Closing

    @Test("Switching sources keeps both drafts and protects hidden edits from dismissal")
    func sourceDrafts() async throws {
        let (model, _) = try await suggestions("Original notes", title: "Garden")
        model.text = "Buy roses"
        model.choose(.title)
        #expect(model.text == "Garden")
        #expect(model.hasWork)
        model.text = ""
        model.choose(.notes)
        #expect(model.text == "Buy roses")
        await model.suggest(usingModel: false)?.value
        #expect(model.proposals.map(\.title) == ["Buy roses"])
        model.changeText()
        model.text = "Original notes"
        #expect(model.hasWork)
        model.choose(.title)
        #expect(model.text.isEmpty)
        #expect(!model.canSuggest)
        model.text = "Garden"
        #expect(!model.hasWork)
    }

    @Test("Drafts belong to one sheet: another one starts from the task's own texts")
    func draftsEndWithTheSheet() async throws {
        let before = await repository.allTasks()
        let (first, _) = try await suggestions("Original notes", title: "Garden")
        first.text = "Buy roses"
        first.choose(.title)
        first.text = "Garden shed"
        let (second, _) = try await suggestions("Original notes", title: "Garden")
        #expect(second.text == "Original notes")
        second.choose(.title)
        #expect(second.text == "Garden")
        #expect(!second.hasWork)
        #expect(await repository.allTasks() == before)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Edited text keeps the sheet from being swiped away; the untouched copy doesn't")
    func editedText() async throws {
        let (model, _) = try await suggestions(Self.english, title: "Garden")
        #expect(!model.hasWork)
        model.choose(.title)
        #expect(!model.hasWork, "The other text is a copy too")
        model.text = "Garden shed"
        #expect(model.hasWork)
        model.text = "Garden"
        #expect(!model.hasWork, "Changed back")

        // No step comes of it, so only the text itself is left to lose.
        model.text = "---"
        let run = try #require(model.suggest())
        #expect(model.stage == .suggesting)
        #expect(model.hasWork)
        await run.value
        #expect(model.stage == .review)
        #expect(model.proposals.isEmpty)
        #expect(model.reviewStart == .noSteps)
        #expect(model.hasWork)
        model.changeText()
        #expect(model.text == "---")
        #expect(model.hasWork)
    }

    @Test("Steps keep the sheet from being swiped away until they are given up")
    func listedSteps() async throws {
        let (model, _) = try await suggestions(Self.english)
        await model.suggest()?.value
        #expect(model.hasWork)
        for proposal in model.proposals { model.setSelected(false, of: proposal.id) }
        #expect(model.hasWork, "Deselected steps can be edited ones")
        model.changeText()
        #expect(!model.hasWork)
    }

    // MARK: Adding

    @Test("The selected steps are added after the subtasks that are there, as one undo step")
    func addSelected() async throws {
        let before = try await subtasks()
        #expect(!before.isEmpty)
        let (model, undo) = try await suggestions(Self.english)
        await model.suggest()?.value
        let ids = model.proposals.map(\.id)
        model.setSelected(false, of: ids[1])
        model.setTitle("Clear the\nold bed", of: ids[0])
        #expect(model.proposals.map(\.id) == ids, "Editing keeps the IDs")
        #expect(await model.add())

        let after = try await subtasks()
        #expect(Array(after.prefix(before.count)) == before, "Existing subtasks are untouched")
        #expect(after.dropFirst(before.count).map(\.id) == [ids[0], ids[2]])
        #expect(after.dropFirst(before.count).map(\.title) == ["Clear the old bed", "Plant herbs"])
        #expect(after.last?.projectID == home)
        #expect(after.last?.parentID == parentID)
        #expect(undo.latestUndo?.action == .subtaskAdded(title: "Clear the old bed (+1)"))

        await undo.undo()
        #expect(try await subtasks() == before)
    }

    @Test("A step the task already has starts unselected and can't be added")
    func existingSubtask() async throws {
        let taken = try #require(try await subtasks().first?.title)
        let (model, _) = try await suggestions("\(taken.uppercased())\nOrder gravel")
        await model.suggest()?.value
        #expect(model.proposals.map(\.isSelected) == [false, true])
        #expect(model.canAdd)
        model.setSelected(true, of: model.proposals[0].id)
        #expect(!model.canAdd)
        #expect(await model.add() == false)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Own steps can be typed up to the limit; an empty one blocks adding")
    func ownSteps() async throws {
        let (model, _) = try await suggestions("Order gravel")
        await model.suggest()?.value
        let own = try #require(model.addStep())
        #expect(model.issues[own] == .empty)
        #expect(!model.canAdd)
        model.setTitle("Rent a van", of: own)
        #expect(model.canAdd)
        while model.canAddStep { model.addStep() }
        #expect(model.proposals.count == SubtaskSteps.limit)
        #expect(model.addStep() == nil)
    }

    @Test("What failed stays with its ID and is added by the next try, nothing twice")
    func partialFailure() async throws {
        let before = try await subtasks()
        let (model, undo) = try await suggestions(Self.german)
        await model.suggest()?.value
        let ids = model.proposals.map(\.id)
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await model.add() == false)
        #expect(model.problem == .notStored(added: 2, failed: 1))
        #expect(model.hasWork, "A swipe can't hide what failed")
        #expect(model.proposals.map(\.id) == [ids[0]])
        #expect(undo.failure == nil, "Retried here, with the checks")
        #expect(undo.latestUndo?.action == .subtaskAdded(title: "Kies bestellen (+1)"))

        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await model.add() == false)
        #expect(model.problem == .notStored(added: 0, failed: 1))

        #expect(await model.add())
        let added = try await subtasks().dropFirst(before.count)
        #expect(added.map(\.title) == ["Kies bestellen", "Kräuter pflanzen", "Beet räumen"])
        #expect(Set(added.map(\.id)) == Set(ids))
        // The retry is an undo step of its own.
        await undo.undo()
        #expect(try await subtasks().count == before.count + 2)
    }

    @Test("After a failed Add no Try Again can replace the steps that are left")
    func failedAddKeepsSteps() async throws {
        let before = try await subtasks()
        let (model, _) = try await suggestions(
            Self.english,
            generator: SubtaskStepGenerator(unavailable: { _ in nil }) { _ in throw AppError.timeout() })
        await model.suggest()?.value
        #expect(model.notice == .failed)
        let ids = model.proposals.map(\.id)
        await repository.setFailure(.throwingOnce(.timeout()))
        #expect(await model.add() == false)
        #expect(model.problem == .notStored(added: 2, failed: 1))
        #expect(model.notice == nil)
        #expect(model.proposals.map(\.id) == [ids[0]])
        #expect(await model.add())
        let added = try await subtasks().dropFirst(before.count).map(\.id)
        #expect(Set(added) == Set(ids))
    }

    // MARK: Checks before a write

    @Test("Nothing is added to a task that was deleted, completed or made read-only meanwhile")
    func refusals() async throws {
        let (model, _) = try await suggestions(Self.english)
        await model.suggest()?.value
        let task = try #require(await repository.task(parentID))

        await repository.setTeam(
            Team(me: "me", memberships: [ProjectMembership(projectID: home, role: .viewer)]))
        #expect(await model.add() == false)
        #expect(model.problem == .readOnly)
        await repository.setTeam(.none)

        let completed = try await repository.perform(.complete(task, at: Fixtures.referenceDate))
        #expect(await model.add() == false)
        #expect(model.problem == .taskCompleted)
        try await repository.undo(completed)

        let deleted = try await repository.perform(.delete(task))
        #expect(await model.add() == false)
        #expect(model.problem == .taskGone)
        #expect(model.proposals.count == 3, "The steps are kept")
        try await repository.undo(deleted)

        #expect(await model.add())
    }

    @Test("A task that moved to another project asks again, then takes the steps there")
    func moved() async throws {
        let (model, _) = try await suggestions(Self.english)
        await model.suggest()?.value
        let task = try #require(await repository.task(parentID))
        try await repository.perform(try #require(Command.move(task, toProject: P.work.en)))
        #expect(await model.add() == false)
        #expect(model.problem == .taskMoved)
        #expect(try await subtasks().isEmpty)
        #expect(await model.add())
        #expect(try await subtasks().map(\.projectID) == [P.work.en, P.work.en, P.work.en])
    }

    @Test("Another project's task that has the ID since a server restore gets no steps", arguments: [true, false])
    func otherTaskWithID(isTheirsFirst: Bool) async throws {
        let task = try #require(await repository.task(parentID))
        let before = try await subtasks().map(\.id)
        let undo = UndoCoordinator(repository: repository, now: { Fixtures.referenceDate })
        if isTheirsFirst { await repository.simulateWithheld(["part"], of: parentID, showing: task) }
        let model = SubtaskSuggestionsModel(
            task: task, title: "", notes: Self.english,
            opened: OpenedTask(parentID, withheldKeys: isTheirsFirst ? ["part"] : []),
            generator: .linesOnly, repository: repository, undo: undo, now: { Fixtures.referenceDate })
        await model.suggest()?.value
        // Even with the same project and values: the one kept aside is out of sight, or back.
        await repository.simulateWithheld(isTheirsFirst ? [] : ["part"], of: parentID, showing: task)

        #expect(await model.add() == false)
        #expect(model.problem == .taskGone)
        #expect(model.proposals.count == 3)
        #expect(try await subtasks().map(\.id) == before)

        await repository.simulateWithheld(isTheirsFirst ? ["part"] : [], of: parentID, showing: task)
        let ids = model.proposals.map(\.id)
        #expect(await model.add())
        #expect(try await subtasks().map(\.id) == before + ids)
    }

    @Test("A copy in a shared project takes the steps with the same IDs, after asking again")
    func movedIntoSharedProject() async throws {
        await repository.setTeam(
            Team(me: "me", memberships: [ProjectMembership(projectID: P.work.en, role: .editor, ownerID: "alex")]))
        let (model, _) = try await suggestions(Self.english)
        await model.suggest()?.value
        let ids = model.proposals.map(\.id)
        let task = try #require(await repository.task(parentID))
        try await repository.perform(try #require(Command.move(task, toProject: P.work.en)))
        let copy = try #require(await repository.replacement(of: parentID))
        #expect(await model.add() == false)
        #expect(model.problem == .taskMoved)
        #expect(model.proposals.map(\.id) == ids)
        #expect(await model.add())
        let added = try await repository.currentSubtasks(of: copy).filter { ids.contains($0.id) }
        #expect(added.map(\.id) == ids)
        #expect(added.allSatisfy { $0.projectID == P.work.en })
    }

    @Test("A subtask added elsewhere meanwhile is not added twice")
    func addedMeanwhile() async throws {
        let (model, _) = try await suggestions(Self.english)
        await model.suggest()?.value
        try await repository.perform(
            .create(
                id: .generate(),
                task: TaskItem(
                    id: "other", title: "order gravel", projectID: home, parentID: parentID,
                    createdAt: Fixtures.referenceDate)))
        #expect(await model.add() == false)
        #expect(model.problem == .stepsChanged)
        let repeated = model.proposals[1].id
        #expect(model.issues == [repeated: .alreadySubtask])
        model.setSelected(false, of: repeated)
        #expect(await model.add())
        #expect(try await subtasks().filter { $0.title.lowercased() == "order gravel" }.map(\.id) == ["other"])
    }
}
