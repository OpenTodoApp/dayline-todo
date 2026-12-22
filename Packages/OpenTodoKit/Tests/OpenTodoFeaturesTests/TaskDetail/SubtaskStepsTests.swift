import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// The rules for suggested steps (issue #46): how a text is split without a model, how a
/// model's answer is tied to the text, and which steps may be added. Invented texts only.
@Suite("Subtask steps")
struct SubtaskStepsTests {
    private func titles(_ text: String) -> [String] { SubtaskSteps.lineProposals(in: text).list.map(\.title) }

    struct Sample: CustomTestStringConvertible, Sendable {
        let name: String
        let text: String
        let steps: [String]
        var testDescription: String { name }
    }

    @Test(
        "The text's lines or sentences become steps",
        arguments: [
            Sample(
                name: "bullets, numbers and checkboxes",
                text: "- Clear the bed\n* Order gravel\n• [ ] Plant herbs\n",
                steps: ["Clear the bed", "Order gravel", "Plant herbs"]),
            Sample(name: "numbered list", text: "1. Bett räumen\n2) Kies bestellen", steps: ["Bett räumen", "Kies bestellen"]),
            Sample(
                name: "a date is no list number", text: "3. Mai Anna anrufen\nKuchen backen",
                steps: ["3. Mai Anna anrufen", "Kuchen backen"]),
            Sample(
                name: "headings and done lines are left out",
                text: "# Garden\nTo buy:\n- [x] Measure\n- Soil\n\n- Gravel", steps: ["Soil", "Gravel"]),
            Sample(
                name: "English sentences", text: "Borrow the benches. Call Dr. Weber! Is the tent dry? Pack it.",
                steps: ["Borrow the benches", "Call Dr. Weber!", "Is the tent dry?", "Pack it"]),
            Sample(
                name: "German sentences with a date and abbreviations",
                text: "Am 3. Mai Bänke leihen. Kies kaufen, z. B. bei Weber. Dann feiern",
                steps: ["Am 3. Mai Bänke leihen", "Kies kaufen, z. B. bei Weber", "Dann feiern"]),
            Sample(name: "semicolons", text: "Bett räumen; Kies bestellen", steps: ["Bett räumen", "Kies bestellen"]),
            Sample(name: "Chinese sentences", text: "清理花坛。订购砾石。", steps: ["清理花坛", "订购砾石"]),
            Sample(name: "repeated lines once", text: "Buy soil\nbuy  soil.\nWater", steps: ["Buy soil", "Water"]),
            Sample(name: "a single phrase", text: "  Plan the party ", steps: ["Plan the party"]),
            Sample(name: "nothing", text: " \n--\n...", steps: []),
        ])
    func lines(_ sample: Sample) {
        #expect(titles(sample.text) == sample.steps)
    }

    @Test("Each step points at its words in the text")
    func sources() throws {
        let text = "Notes:\n- Räume das Bett 🌱\n- Bestelle   Kies."
        let list = SubtaskSteps.lineProposals(in: text).list
        #expect(list.map(\.title) == ["Räume das Bett 🌱", "Bestelle Kies"])
        #expect(list.map(\.source?.text) == ["Räume das Bett 🌱", "Bestelle   Kies."])
        for source in list.compactMap(\.source) { #expect(String(text[source.range]) == source.text) }
        #expect(Set(list.map(\.id)).count == 2)
    }

    @Test("A long list is cut at the limit and says so; a long line is split into sentences")
    func bounds() {
        let many = (1...12).map { "- Step \($0)" }.joined(separator: "\n")
        let cut = SubtaskSteps.lineProposals(in: many)
        #expect(cut.list.count == SubtaskSteps.limit)
        #expect(cut.isShortened)
        let sentence = "Carry the " + String(repeating: "very ", count: 25) + "heavy bench"
        #expect(titles("\(sentence) one. \(sentence) two.\nRest").count == 3)
    }

    @Test("A model's steps keep their words from the text, across line breaks and in order")
    func grounded() {
        let text = "Call Mia. Order 12 kg of\ncharcoal, then call Mia again."
        let list = SubtaskSteps.proposals(
            from: [
                SuggestedStep(title: "Call Mia", source: "“call mia”"),
                SuggestedStep(title: "Order charcoal", source: "Order 12 kg of charcoal"),
                SuggestedStep(title: "Call Mia about the tent", source: "call Mia"),
                SuggestedStep(title: "Buy balloons", source: "balloons for the kids"),
                SuggestedStep(title: "  ", source: "again"),
                SuggestedStep(title: "order CHARCOAL.", source: "charcoal"),
            ], in: text)
        #expect(list.map(\.title) == ["Call Mia", "Order charcoal", "Call Mia about the tent"])
        #expect(list.map(\.source?.text) == ["Call Mia", "Order 12 kg of\ncharcoal", "call Mia"])
    }

    @Test("Words are found whole first; text without spaces matches anywhere")
    func ranges() {
        let text = "Bettwäsche waschen, Bett räumen"
        let found = SubtaskSteps.range(of: "Bett", in: text, from: text.startIndex)
        #expect(found.map { text[$0.upperBound...] } == " räumen")
        let chinese = "先清理花坛再订购砾石"
        #expect(SubtaskSteps.range(of: "清理花坛", in: chinese, from: chinese.startIndex) != nil)
        #expect(SubtaskSteps.range(of: "a (b", in: "x a (b) y", from: "x".startIndex) != nil)
        #expect(SubtaskSteps.range(of: "…", in: text, from: text.startIndex) == nil)
    }

    @Test("The model never sees checked-off lines")
    func doneLines() {
        #expect(SubtaskSteps.withoutDoneLines("- Soil\n- [x] Measure\n\nGravel") == "- Soil\n\nGravel")
    }

    @Test("Empty, long, encrypted-looking and repeated steps can't be added")
    func issues() {
        func step(_ title: String, _ isSelected: Bool = true) -> SubtaskProposal {
            SubtaskProposal(title: title, source: nil, isSelected: isSelected)
        }
        let long = String(repeating: "a", count: SubtaskSteps.maximumTitleLength)
        let steps = [
            step("Schön streichen"), step("schön  streichen."), step("Schon streichen"), step(" \n"), step(long),
            step(long + "b"), step("enc:v1:abc:def"), step("ORDER gravel", false), step("Order gravel"),
            step("", false), step("Schön streichen", false),
        ]
        let existing = [TaskItem(id: "x", title: "Order gravel", completedAt: .distantPast, createdAt: .distantPast)]
        let issues = SubtaskSteps.issues(in: steps, existing: existing)
        #expect(
            steps.map { issues[$0.id] } == [
                nil, .duplicate, nil, .empty, nil, .tooLong, .notAllowed, .alreadySubtask, .alreadySubtask, nil, nil,
            ])
    }
}
