import OpenTodoFeatures
import OpenTodoModel
import Testing

@Suite("Quick Add: suggestions for @labels and #projects")
struct QuickAddCompletionTests {
    private static let labels: [TaskLabel] = [
        TaskLabel(id: LabelID("errands"), name: "Errands"),
        TaskLabel(id: LabelID("phone"), name: "Phone"),
        TaskLabel(id: LabelID("photos"), name: "Photos"),
        TaskLabel(id: LabelID("waiting"), name: "Waiting for"),
        TaskLabel(id: LabelID("encrypted"), name: "enc:v1:invented"),
    ]
    private static let projects: [Project] = [
        Project(id: ProjectID("studio"), name: "Studio"),
        Project(id: ProjectID("paper"), name: "Paper Work"),
        Project(id: ProjectID("proto-a"), name: "Prototypes", parentID: ProjectID("studio")),
        Project(id: ProjectID("proto-b"), name: "Prototypes", parentID: ProjectID("paper")),
    ]

    private func suggestions(_ line: String, caret: Int? = nil) -> QuickAddCompletion? {
        QuickAddCompletion.suggestions(
            in: line, caret: caret ?? line.count, labels: Self.labels, projects: Self.projects)
    }

    @Test("A bare @ offers every label, in list order; encrypted names are left out")
    func bareTrigger() throws {
        let completion = try #require(suggestions("Call Sam @"))
        #expect(completion.kind == .label)
        #expect(completion.items.map(\.name) == ["Errands", "Phone", "Photos", "Waiting for"])
        #expect(completion.range == 9..<10)
    }

    @Test("Typed letters narrow the list: the start of a name, then of a word, then any part")
    func narrowing() throws {
        #expect(try #require(suggestions("Call @ph")).items.map(\.name) == ["Phone", "Photos"])
        #expect(try #require(suggestions("Call @for")).items.map(\.name) == ["Waiting for"])
        #expect(try #require(suggestions("Call @RRAND")).items.map(\.name) == ["Errands"])
        #expect(suggestions("Call @zzz") == nil)
    }

    @Test("Only right after an @word or #word that starts a word")
    func onlyAtAReference() {
        #expect(suggestions("Mail sam@") == nil)
        #expect(suggestions("Call @ph later") == nil)
        #expect(suggestions("Call @ph later", caret: 8) != nil)
        #expect(suggestions("Call @phone", caret: 7) == nil, "the name goes on after the insertion point")
        #expect(suggestions("Call @Phone") == nil, "a whole name leaves nothing to choose")
        #expect(suggestions("") == nil)
    }

    @Test("# suggests projects; a shared name gets its parent's name")
    func projects() throws {
        let completion = try #require(suggestions("Plan #pro"))
        #expect(completion.kind == .project)
        #expect(completion.items.map(\.text) == ["Studio/Prototypes", "PaperWork/Prototypes"])
        #expect(completion.items.map(\.detail) == ["Studio", "Paper Work"])
        #expect(try #require(suggestions("Plan #st")).items.map(\.text) == ["Studio"])
    }

    @Test("Choosing writes the whole name and one space, and moves the insertion point after it")
    func accepting() throws {
        let completion = try #require(suggestions("Call @ph"))
        let result = completion.accepting(completion.items[0], in: "Call @ph")
        #expect(result.line == "Call @Phone ")
        #expect(result.caret == 12)

        let middle = try #require(suggestions("Call @wa tomorrow", caret: 8))
        let inMiddle = middle.accepting(middle.items[0], in: "Call @wa tomorrow")
        #expect(inMiddle.line == "Call @Waiting for tomorrow")
        #expect(inMiddle.caret == 18)
    }

    @Test("A chosen name is read back as that label or project")
    func roundTrip() async throws {
        let parser = LocalQuickAddParser(projects: { Self.projects }, labels: { Self.labels })
        let labelCompletion = try #require(suggestions("Call @wai"))
        let labelLine = labelCompletion.accepting(labelCompletion.items[0], in: "Call @wai").line
        #expect(try await parser.parse(labelLine)?.tokens.map(\.value) == [.label(LabelID("waiting"), name: "Waiting for")])

        let projectCompletion = try #require(suggestions("Plan #pro"))
        let projectLine = projectCompletion.accepting(projectCompletion.items[1], in: "Plan #pro").line
        #expect(try await parser.parse(projectLine)?.tokens.map(\.value) == [.project(ProjectID("proto-b"))])
    }
}
