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

    @Test("A shared text edit presents exactly the note and destination being approved")
    func editing() async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var edit = request("Garden")
        edit.operation = .editTaskText(notes: "New note")
        let answer = Task { await prompt.confirm(edit) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.isTextEdit)
        #expect(shown.title == edit.title)
        #expect(shown.project == "Garden")
        #expect(shown.editedNotes == "New note")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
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
