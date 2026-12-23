import Foundation
import OpenTodoFeatures
import Testing

@testable import OpenTodo

/// Issue #81: why an encrypted account did not make a change of a project, as the alert says it.
@MainActor
@Suite("Why a change of a project was not made")
struct StructureFailureTextTests {
    @Test("A change the app can't make yet does not blame the user's role")
    func unsupported() {
        func text(_ key: String, _ table: String?) -> String {
            Bundle.main.localizedString(forKey: key, value: "missing", table: table)
        }
        let unsupported = StructureText.failure(.unsupported)
        let notAllowed = StructureText.failure(.notAllowed)
        #expect(unsupported == text("This app can't make this change yet.", nil))
        #expect(notAllowed == text("Your role in this shared project doesn't allow this change.", "Structure"))
        #expect(unsupported != notAllowed)
    }
}
