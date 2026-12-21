import Foundation
import OpenTodoModel
import OpenTodoRepository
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
            contentRevision: revision)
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
        let shown = request()
        let answer = Task { await prompt.confirm(shown) }
        #expect(await pending(prompt) == shown)
        prompt.answer(request("other"), confirmed: true)
        #expect(prompt.pending == shown, "An answer for another request is ignored")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
        #expect(prompt.pending == nil)
    }

    @Test("Declining, cancelling and a second request all refuse")
    func refuses() async throws {
        let prompt = SharedDisclosurePrompt()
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
