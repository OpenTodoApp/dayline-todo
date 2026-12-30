#if os(macOS)
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// Return in the toolbar's search field takes the keyboard to the results, once they are there
/// (``MacSearchHandover``).
@Suite("Return in Search goes to the results")
struct MacSearchHandoverTests {
    @Test("Results that are there take the keyboard at once, and only once")
    func resultsShown() {
        var handover = MacSearchHandover()
        let now = handover.submit("milk", phase: .results)
        #expect(now)
        let again = handover.update("milk", phase: .results, isFieldFocused: true)
        #expect(!again, "⌘F back into the field keeps the keyboard there")
    }

    @Test("While the search runs the keyboard waits in the field")
    func resultsLater() {
        var handover = MacSearchHandover()
        let now = handover.submit("milk", phase: .searching)
        #expect(!now)
        let searching = handover.update("milk", phase: .searching, isFieldFocused: true)
        #expect(!searching)
        let found = handover.update("milk", phase: .results, isFieldFocused: true)
        #expect(found)
    }

    @Test("Without a match the keyboard stays in the field, also when a match arrives later")
    func noResults() {
        var handover = MacSearchHandover()
        _ = handover.submit("zzzz", phase: .searching)
        let nothing = handover.update("zzzz", phase: .noResults, isFieldFocused: true)
        #expect(!nothing)
        let synced = handover.update("zzzz", phase: .results, isFieldFocused: true)
        #expect(!synced, "A task that syncs in doesn't take the keyboard")
    }

    @Test("An empty field has nowhere to go")
    func emptyField() {
        var handover = MacSearchHandover()
        let now = handover.submit("", phase: .idle)
        #expect(!now)
        #expect(handover.pending == nil)
    }

    @Test("Typing on, or leaving the field, ends the wait")
    func userGoesOn() {
        var typing = MacSearchHandover()
        _ = typing.submit("mil", phase: .searching)
        let typed = typing.update("milk", phase: .searching, isFieldFocused: true)
        #expect(!typed)
        let results = typing.update("milk", phase: .results, isFieldFocused: true)
        #expect(!results)

        var leaving = MacSearchHandover()
        _ = leaving.submit("milk", phase: .searching)
        let left = leaving.update("milk", phase: .searching, isFieldFocused: false)
        #expect(!left)
        let back = leaving.update("milk", phase: .results, isFieldFocused: true)
        #expect(!back)
    }
}
#endif
