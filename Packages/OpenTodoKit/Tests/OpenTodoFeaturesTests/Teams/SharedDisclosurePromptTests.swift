import Foundation
import OpenTodoModel
@testable import OpenTodoRepository
import Testing

@testable import OpenTodoFeatures

/// Issue #81: the confirmation an encrypted Debug session shows before a move discloses a
/// task to a shared project.
@MainActor
@Suite("Shared disclosure prompt")
struct SharedDisclosurePromptTests {
    private func request(_ revision: String = "r1") -> SharedDisclosureRequest {
        SharedDisclosureRequest(
            operation: .moveTaskAcrossScopes, accountID: "home", server: URL(string: "https://opentodo.example.com")!,
            user: "u-me", commandID: .generate(), taskID: "own", sourceProjectID: "garden",
            destinationProjectID: "renovation", ownerID: "u-alex", title: "Task", taskCount: 1,
            destinationName: revision, contentRevision: [])
    }

    private func pending(_ prompt: SharedDisclosurePrompt) async -> SharedDisclosureRequest? {
        for _ in 0..<200 {
            if let pending = prompt.pending { return pending }
            await Task.yield()
        }
        return nil
    }

    @Test("Only the confirm answer for the shown request confirms it")
    func confirms() async throws {
        let prompt = SharedDisclosurePrompt()
        prompt.attach(UUID())
        let shown = request()
        let answer = Task { await prompt.confirm(shown) }
        #expect(await pending(prompt) == shown)
        prompt.answer(request("other"), confirmed: true)
        #expect(prompt.pending == shown, "An answer for another request is ignored")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
        #expect(prompt.pending == nil)
    }

    @Test("The sheet identifies creation and previews approved fields", arguments: [false, true])
    func editing(creating: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var edit = request("Garden")
        edit.operation = creating ? .createSharedTask(notes: "New note") : .editTaskText(notes: "New note")
        edit.contentRevision = [
            FieldWrite(.task, "own", "priority", .json(Data("2".utf8)), previous: nil),
            FieldWrite(.task, "own", "due", .json(Data(#"{"date":"2026-12-01"}"#.utf8)), previous: nil),
        ]
        let answer = Task { await prompt.confirm(edit) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.isTextEdit != creating)
        #expect(shown.isCreation == creating)
        #expect(!shown.isRestoration)
        #expect(shown.priority == 2)
        #expect(shown.changesDate)
        #expect(shown.due == Due.allDay(year: 2026, month: 12, day: 1))
        #expect(shown.title == edit.title)
        #expect(shown.project == "Garden")
        #expect(shown.editedNotes == "New note")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
    }

    @Test("A restore flags a private copy going to Trash only for a move", arguments: [false, true])
    func restore(fromPrivate: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var restore = request()
        restore.sourceProjectID = fromPrivate ? nil : restore.destinationProjectID
        restore.taskCount = fromPrivate ? 3 : 1
        restore.operation = .createSharedTask(notes: "Previously shared")
        restore.contentRevision = [
            FieldWrite(.task, "own", "deleted_at", .json(Data("null".utf8)), previous: .json(Data("1234".utf8)))
        ]
        let answer = Task { await prompt.confirm(restore) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.isRestoration && shown.isCreation)
        #expect(shown.trashesPrivateCopy == fromPrivate)
        #expect(shown.count == restore.taskCount)
        #expect(shown.editedNotes == "Previously shared")
        prompt.answer(shown, confirmed: false)
        #expect(await !answer.value)
    }

    @Test("The sheet distinguishes completion from reopening", arguments: [false, true])
    func completion(_ completed: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        let data = Data((completed ? "1234" : "null").utf8)
        edit.contentRevision = [
            FieldWrite(.task, "own", "completed_at", .json(data), previous: nil),
            FieldWrite(.task, "own", "completed_by", .json(Data("null".utf8)), previous: nil),
        ]
        let answer = Task { await prompt.confirm(edit) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.completion == completed)
        #expect(!shown.clearsNotes && !shown.changesDate)
        prompt.answer(shown, confirmed: false)
        #expect(await !answer.value)
    }

    @Test("Closing the presenting window revokes only its own prompt, even on an identical retry")
    func staleWindow() async throws {
        let prompt = SharedDisclosurePrompt()
        let request = request()
        #expect(await prompt.confirm(request) == false)
        let first = UUID()
        let second = UUID()
        prompt.attach(first)
        prompt.attach(second)
        let answer = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: second))
        #expect(prompt.presentation(in: first) == nil)
        prompt.detach(second)
        #expect(await answer.value == false)
        let retry = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        prompt.answer(shown, confirmed: true)
        #expect(prompt.pending == request)
        prompt.close()
        #expect(await retry.value == false)
        prompt.attach(first)
        #expect(await prompt.confirm(request) == false)
    }

    @Test("Declining, cancelling and a second request all refuse")
    func refuses() async throws {
        let prompt = SharedDisclosurePrompt()
        prompt.attach(UUID())
        let first = Task { await prompt.confirm(request()) }
        let shown = try #require(await pending(prompt))
        #expect(await prompt.confirm(request("second")) == false, "One request at a time")
        prompt.answer(shown, confirmed: false)
        #expect(await first.value == false)

        let second = Task { await prompt.confirm(request("r2")) }
        _ = try #require(await pending(prompt))
        prompt.cancel()
        #expect(await second.value == false)

        let third = Task { await prompt.confirm(request("r3")) }
        _ = try #require(await pending(prompt))
        third.cancel()
        #expect(await third.value == false)
        #expect(prompt.pending == nil)
    }
}
