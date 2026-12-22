import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

#if os(iOS)
import UIKit
#endif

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

#if os(iOS)
/// The list at the largest text size, in a real window the size of the smallest current
/// iPhone's. The sample repository has no model, so the list explains itself with the longest
/// notice.
@Suite("Subtask suggestions layout", .serialized)
@MainActor
struct SubtaskSuggestionsLayoutTests {
    private static let size = CGSize(width: 390, height: 844)

    @Test("The first step is on the screen without scrolling", arguments: ["en", "de"])
    func firstStepIsVisible(_ language: String) async throws {
        let task = TaskItem(id: "garden", title: "Garden", createdAt: .distantPast)
        let lists = TaskLists(repository: FixtureRepository(tasks: [task]))
        let model = lists.subtaskSuggestionsModel(
            for: lists.detailModel(task.id, initialTask: task), task: task, generator: .linesOnly)
        model.text = "Gravel\nHerbs\nBenches"
        await model.suggest()?.value
        try #require(model.notice == .unavailable(.notSupported))
        let step = try #require(model.proposals.first?.title)

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: Self.size)
        window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        window.rootViewController = UIHostingController(
            rootView: SubtaskSuggestionsSheet(model: model).environment(\.locale, Locale(identifier: language)))
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        let frame = try #require(
            try await settledFrame(ofField: step, in: window), "The list never showed the first step's field")
        #expect(window.bounds.contains(frame), "The first step is at \(frame), outside \(window.bounds)")
    }

    /// Where the text field with `text` is once three layout passes agree; `nil` when it isn't
    /// there after three seconds, as for a row far below the screen, which the list leaves out.
    private func settledFrame(ofField text: String, in window: UIWindow) async throws -> CGRect? {
        let deadline = ContinuousClock.now + .seconds(3)
        var previous: CGRect?
        var matching = 0
        repeat {
            window.layoutIfNeeded()
            let field = textViews(in: window).first { $0.text == text && !$0.bounds.isEmpty }
            let current = field.map { $0.convert($0.bounds, to: window) }
            matching = current != nil && current == previous ? matching + 1 : 0
            if matching == 2 { return current }
            previous = current
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        return nil
    }

    private func textViews(in view: UIView) -> [UITextView] {
        (view as? UITextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }
}
#endif
