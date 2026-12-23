import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing

/// Issue #42: a line typed key by key, with choices made by hand, × on a chip and Return.
/// The device alone reads it. The clock is ``Fixtures/referenceDate``: Wednesday 11 March
/// 2026, 11:00 in Berlin. Invented data only.
@Suite("Quick Add: a typed line, its chips and Return (issue #42)")
@MainActor
struct QuickAddTypedLineTests {
    private let repository = FixtureRepository(
        projects: [
            Project(id: "launch", name: "🚀 Launch", position: 1),
            Project(id: "plans", name: "Plans", position: 2),
            Project(id: "client", name: "Client", position: 3),
            Project(id: "client-plans", name: "Plans", position: 4, parentID: "client"),
        ],
        labels: [
            TaskLabel(id: "phone", name: "Phone", position: 1),
            TaskLabel(id: "waiting", name: "Waiting for", position: 2),
        ],
        calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })

    private func makeModel() async -> (QuickAddModel, TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let model = QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            parsing: LocalQuickAddParser(
                repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }),
            // Typing never pauses long enough: a line is read by `parseNow()` or a save.
            parseDelay: .seconds(3_600), calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        model.team = lists.team
        model.present(in: .inbox)
        #expect(await eventually { !model.projectOptions.isEmpty && !model.knownLabels.isEmpty })
        return (model, lists, run)
    }

    /// Types `text` at the end of the line, one key at a time, as the editor hands it over.
    /// - Returns: Whether the last key was Return.
    @discardableResult
    private func type(_ text: String, in model: QuickAddModel) -> Bool {
        var submits = false
        for key in text {
            let input = QuickAddLine.input(old: model.title, new: model.title + String(key))
            model.title = input.line
            submits = input.submits
        }
        return submits
    }

    // MARK: - × and choices by hand

    struct Chip: Sendable, CustomTestStringConvertible {
        var option: QuickAddOption
        var text: String
        var words: String
        var testDescription: String { "\(text) \(words)" }
    }

    @Test(
        "× keeps the words as text; the same words deleted and typed again are read",
        arguments: [
            Chip(option: .due, text: "Call Anna", words: "tomorrow"),
            Chip(option: .due, text: "Anna anrufen", words: "übermorgen"),
            Chip(option: .due, text: "Zahnarzt", words: "morgen früh um 8"),
            Chip(option: .priority, text: "Call Anna", words: "p2"),
            Chip(option: .recurrence, text: "Blumen gießen", words: "jeden Montag"),
            Chip(option: .project, text: "Draft the page", words: "#Launch"),
            Chip(option: .labels, text: "Call Anna", words: "@Phone"),
        ])
    func typedAgain(chip: Chip) async {
        let (model, _, run) = await makeModel()
        defer { run.cancel() }
        type("\(chip.text) \(chip.words)", in: model)
        await model.parseNow()
        #expect(model.isRecognised(chip.option) && model.savedTitle == chip.text)

        model.clear(chip.option)
        #expect(!model.isRecognised(chip.option) && model.savedTitle == "\(chip.text) \(chip.words)")
        type(" now", in: model)
        await model.parseNow()
        #expect(!model.isRecognised(chip.option) && model.savedTitle == "\(chip.text) \(chip.words) now")

        model.title = chip.text
        await model.parseNow()
        type(" \(chip.words)", in: model)
        await model.parseNow()
        #expect(model.isRecognised(chip.option) && model.savedTitle == chip.text)
    }

    @Test("A choice by hand holds the words of the line, not words that only contain them")
    func partOfAWord() async {
        let (model, _, run) = await makeModel()
        defer { run.cancel() }
        type("Order valve p10 from Montagebau", in: model)
        model.priority = 3
        model.setDueDay(model.today)
        type(" p1 Montag", in: model)
        await model.parseNow()
        #expect(model.priority == 1 && model.due == .allDay(year: 2026, month: 3, day: 16))
        #expect(model.savedTitle == "Order valve p10 from Montagebau")
    }

    @Test(
        "Words that contradicted each other stay text after a date was chosen by hand",
        arguments: [("Call Anna tomorrow", " or Friday"), ("Anna anrufen morgen", " oder Freitag")])
    func contradiction(kept: String, deleted: String) async {
        let (model, _, run) = await makeModel()
        defer { run.cancel() }
        type(kept + deleted, in: model)
        await model.parseNow()
        #expect(model.due == nil && model.savedTitle == kept + deleted)

        let day = model.today.adding(days: 9)
        model.setDueDay(day)
        model.title = kept
        await model.parseNow()
        #expect(model.due == .allDay(day) && model.savedTitle == kept)
    }

    // MARK: - Keyboard

    struct Typed: Sendable, CustomTestStringConvertible {
        var line: String
        var title: String
        var due: Due?
        var priority = TaskItem.defaultPriority
        var testDescription: String { line }
    }

    private nonisolated static let thursday = Due.allDay(year: 2026, month: 3, day: 12)
    private nonisolated static let thursdayAtEight = Due.floating(
        CalendarDay(year: 2026, month: 3, day: 12), hour: 8)
    nonisolated static let typed: [Typed] = [
        Typed(line: "Call Anna tomorrow p2", title: "Call Anna", due: thursday, priority: 2),
        Typed(line: "Anna anrufen p1 morgen", title: "Anna anrufen", due: thursday, priority: 1),
        // "morgen früh" alone is 09:00; the last key makes it 08:00.
        Typed(line: "Zahnarzt morgen früh um 8", title: "Zahnarzt", due: thursdayAtEight),
        Typed(line: "Dentist tomorrow morning at 8", title: "Dentist", due: thursdayAtEight),
        Typed(line: "Zahnarzt morgen früh um 20 Uhr", title: "Zahnarzt morgen früh um 20 Uhr"),
        // The last key decides: "p1", then "p10" is no priority.
        Typed(line: "Order valve p10", title: "Order valve p10"),
        Typed(line: "Lies „Ruf morgen an“ p3", title: "Lies „Ruf morgen an“", priority: 3),
        Typed(line: "Mail tom.o'brien@example.invalid 🎉", title: "Mail tom.o'brien@example.invalid 🎉"),
    ]

    @Test("The last key counts, typed with Return right after it", arguments: typed)
    func lastKey(typed: Typed) async throws {
        let (model, _, run) = await makeModel()
        defer { run.cancel() }
        type(String(typed.line.dropLast()), in: model)
        await model.parseNow()
        // The last key and Return arrive in one change.
        let input = QuickAddLine.input(old: model.title, new: typed.line + "\n")
        #expect(input.submits && input.line == typed.line)
        model.title = input.line
        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == typed.title && task.due == typed.due && task.priority == typed.priority)
        #expect(model.title.isEmpty && model.tokens.isEmpty)
    }

    @Test("Suggestions chosen while typing are saved as that project and label")
    func chosenSuggestions() async throws {
        let (model, _, run) = await makeModel()
        defer { run.cancel() }
        type("Draft the page #lau", in: model)
        for name in ["🚀 Launch", "Waiting for"] {
            let completion = try #require(model.completion(caret: model.title.count))
            let item = try #require(completion.items.first)
            #expect(completion.items.count == 1 && item.name == name)
            let accepted = completion.accepting(item, in: model.title)
            model.title = accepted.line
            #expect(accepted.caret == model.title.count, "Typing goes on after the name")
            if name == "🚀 Launch" { type("@wai", in: model) }
        }
        #expect(type("p1\n", in: model))
        #expect(await model.save())
        let task = try #require(model.lastSaved?.task)
        #expect(task.title == "Draft the page" && task.priority == 1)
        #expect(task.projectID == "launch" && task.labelIDs == ["waiting"])
    }

    // MARK: - Access

    @Test("A project that became view-only is not suggested, and its namesake still names the right one")
    func lostAccess() async throws {
        let (model, lists, run) = await makeModel()
        defer { run.cancel() }
        type("Sort #pla", in: model)
        #expect(model.completion(caret: model.title.count)?.items.map(\.text) == ["/Plans", "Client/Plans"])

        await repository.setTeam(
            Team(me: "me", memberships: [ProjectMembership(projectID: "client-plans", role: .viewer)]))
        #expect(await eventually { lists.team.isReadOnly("client-plans") })
        let completion = try #require(model.completion(caret: model.title.count))
        #expect(completion.items.map(\.text) == ["/Plans"])
        model.title = completion.accepting(completion.items[0], in: model.title).line
        await model.parseNow()
        #expect(model.projectID == "plans" && model.savedTitle == "Sort")

        // Typed out, the view-only one is not applied.
        model.title = "Sort #Client/Plans"
        await model.parseNow()
        #expect(model.projectID == nil && model.savedTitle == "Sort #Client/Plans")
        #expect(model.projectHint?.reason == .viewOnly("Plans"))
    }
}
