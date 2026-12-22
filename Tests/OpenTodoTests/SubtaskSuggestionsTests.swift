import Foundation
import OpenTodoFeatures
import Testing
@testable import OpenTodo

/// The app's side of Suggest Subtasks… (issue #46): its sentences in English and German, and
/// what the on-device model is told. The model itself is not asked: its answer depends on the
/// device. Invented texts only.
@Suite("Subtask suggestions in the app")
struct SubtaskSuggestionsTests {
    private static let english = Locale(identifier: "en_GB")
    private static let german = Locale(identifier: "de_DE")

    @Test("A partial failure says how many steps were added")
    func partialFailure() {
        let problem = SubtaskSuggestionsModel.Problem.notStored(added: 2, failed: 1)
        #expect(
            SubtaskSuggestionsWording.problem(problem, locale: Self.english)
                == "Added: 2. Not added: 1. The steps that are missing are still here.")
        #expect(
            SubtaskSuggestionsWording.problem(problem, locale: Self.german)
                == "Hinzugefügt: 2. Nicht hinzugefügt: 1. Die fehlenden Schritte sind noch hier.")
    }

    @Test("Issues are named in the reader's language")
    func issues() {
        #expect(SubtaskSuggestionsWording.issue(.alreadySubtask, locale: Self.english) == "Already a subtask.")
        #expect(
            SubtaskSuggestionsWording.issue(.alreadySubtask, locale: Self.german) == "Bereits eine Unteraufgabe.")
    }

    @Test("The model is told to answer in the language of the text")
    func language() {
        let german = SubtaskStepPrompt.language(of: "Wir müssen noch die Bänke leihen und den Kies bestellen.")
        #expect(german == "de")
        #expect(SubtaskStepPrompt.instructions(language: german).contains("Write every title in German."))
        #expect(
            SubtaskStepPrompt.language(of: "We still have to borrow the benches and order the gravel.") == "en")
        #expect(SubtaskStepPrompt.language(of: "") == nil)
        #expect(
            SubtaskStepPrompt.instructions(language: nil)
                .contains("Write every title in the language of the text."))
    }
}
