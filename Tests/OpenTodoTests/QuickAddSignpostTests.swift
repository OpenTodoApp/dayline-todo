import Testing
@testable import OpenTodo

@MainActor
struct QuickAddSignpostTests {
    @Test func focusEndsOnlyOneIntervalDespiteRepeatedRequests() {
        let signpost = QuickAddSignpost()
        signpost.requested()
        signpost.requested()
        #expect(signpost.finished(.focused) == .focused)
        #expect(signpost.finished(.dismissed) == nil)
    }

    @Test func dismissalIgnoresLateFocusAndAllowsReopening() {
        let signpost = QuickAddSignpost()
        #expect(signpost.finished(.dismissed) == nil)
        signpost.requested()
        #expect(signpost.finished(.dismissed) == .dismissed)
        #expect(signpost.finished(.focused) == nil)

        signpost.requested()
        #expect(signpost.finished(.focused) == .focused)
    }
}
