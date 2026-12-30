import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// How a note becomes tasks (issue #11): without a model, from a model's answer, and what may be
/// saved. In English and German, on Wednesday 11 March 2026, 11:00 in Berlin. Invented texts only.
@Suite("Ramble proposals")
struct RambleProposalsTests {
    /// What a test expects of one task.
    struct Expected: Equatable, Sendable, CustomTestStringConvertible {
        let title: String
        let due: Due?
        var project: ProjectID?

        var testDescription: String { title }
    }

    private static let thursday = CalendarDay(year: 2026, month: 3, day: 12)
    private static let friday = CalendarDay(year: 2026, month: 3, day: 13)
    private static let saturday = CalendarDay(year: 2026, month: 3, day: 14)

    private let reading = RambleReading(
        now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar, dayStart: .midnight,
        projects: [
            Project(id: "garden", name: "Garden", position: 1), Project(id: "garten", name: "Garten", position: 2),
            Project(id: "relaunch", name: "Website Relaunch", position: 3),
            Project(id: "twin-1", name: "Twin", position: 4), Project(id: "twin-2", name: "Twin", position: 5),
        ])

    private func expected(_ list: [RambleProposal]) -> [Expected] {
        list.map { Expected(title: $0.title, due: $0.due, project: $0.projectID) }
    }

    // MARK: Without a model

    @Test(
        "Each sentence or line is a task, with its own day and time",
        arguments: [
            (
                "Call the dentist on Friday at 9am. Water the plants tomorrow.",
                [
                    Expected(title: "Call the dentist", due: .floating(friday, hour: 9)),
                    Expected(title: "Water the plants", due: .allDay(thursday)),
                ]
            ),
            (
                "Am Freitag um 9 Uhr den Zahnarzt anrufen. Morgen die Pflanzen gießen.",
                [
                    Expected(title: "den Zahnarzt anrufen", due: .floating(friday, hour: 9)),
                    Expected(title: "die Pflanzen gießen", due: .allDay(thursday)),
                ]
            ),
            (
                "- Buy milk\n- Order new glasses",
                [Expected(title: "Buy milk", due: nil), Expected(title: "Order new glasses", due: nil)]
            ),
            (
                "1. Milch kaufen\n2. Brille bestellen",
                [Expected(title: "Milch kaufen", due: nil), Expected(title: "Brille bestellen", due: nil)]
            ),
        ])
    func lines(note: String, tasks: [Expected]) {
        let (list, isShortened) = RambleProposals.lineProposals(in: note, reading: reading)
        #expect(expected(list) == tasks)
        #expect(!isShortened)
        #expect(list.allSatisfy { $0.isSelected })
        for proposal in list {
            #expect(proposal.source.map { String(note[$0.range]) == $0.text } == true, "The words are the note's own")
        }
    }

    @Test(
        "“And” makes two tasks only between two actions with a day each",
        arguments: [
            (
                "Buy milk tomorrow and call Anna on Friday",
                [
                    Expected(title: "Buy milk", due: .allDay(thursday)),
                    Expected(title: "call Anna", due: .allDay(friday)),
                ]
            ),
            (
                "Morgen Milch kaufen und am Freitag Anna anrufen",
                [
                    Expected(title: "Milch kaufen", due: .allDay(thursday)),
                    Expected(title: "Anna anrufen", due: .allDay(friday)),
                ]
            ),
            (
                "Buy milk by Friday and call Anna by Monday",
                [Expected(title: "Buy milk by Friday", due: nil), Expected(title: "call Anna by Monday", due: nil)]
            ),
            ("Buy milk and bread tomorrow", [Expected(title: "Buy milk and bread", due: .allDay(thursday))]),
            ("Morgen Milch und Brot kaufen", [Expected(title: "Milch und Brot kaufen", due: .allDay(thursday))]),
        ])
    func parts(note: String, tasks: [Expected]) {
        #expect(expected(RambleProposals.lineProposals(in: note, reading: reading).list) == tasks)
    }

    @Test(
        "After a spoken correction the last day counts",
        arguments: [
            "Call Anna on Tuesday, no wait, on Thursday", "Anna am Dienstag anrufen, nein, am Donnerstag",
        ])
    func correction(note: String) {
        let list = RambleProposals.lineProposals(in: note, reading: reading).list
        #expect(list.map(\.due) == [.allDay(Self.thursday)])
    }

    @Test(
        "Without a model a project counts only next to the word “project”",
        arguments: [
            ("Buy seeds for the Garden project", "garden" as ProjectID?), ("Samen kaufen für Projekt Garten", "garten"),
            ("Fix the menu for project Website Relaunch", "relaunch"), ("Water the garden", nil),
            ("Den Garten gießen", nil), ("Plan the project", nil), ("Call them about project Twin", nil),
        ])
    func spokenProject(line: String, project: ProjectID?) {
        #expect(reading.spokenProject(in: line) == project)
    }

    @Test("The same task twice is listed once, and a long list is cut with a notice")
    func limits() {
        #expect(RambleProposals.lineProposals(in: "Buy milk\nbuy milk.", reading: reading).list.count == 1)
        #expect(RambleProposals.lineProposals(in: "…\n---", reading: reading).list.isEmpty)
        let note = (1...RambleProposals.limit + 1).map { "Pack box \($0)" }.joined(separator: "\n")
        let (list, isShortened) = RambleProposals.lineProposals(in: note, reading: reading)
        #expect(list.count == RambleProposals.limit)
        #expect(isShortened)
    }

    // MARK: A model's answer

    @Test("Title and project come from the answer, the day from the note's own words")
    func answer() {
        let note = "Call the dentist on Friday at 9am and buy stamps for the Garden project."
        let (list, leftOut) = RambleProposals.proposals(
            from: [
                RambleProposedTask(title: "Call the dentist", source: "Call the dentist on Friday at 9am"),
                RambleProposedTask(title: "Buy stamps", source: "buy stamps for the Garden project", project: "Garden"),
            ], in: note, reading: reading)
        #expect(
            expected(list) == [
                Expected(title: "Call the dentist", due: .floating(Self.friday, hour: 9)),
                Expected(title: "Buy stamps", due: nil, project: "garden"),
            ])
        #expect(list.map(\.source?.text) == ["Call the dentist on Friday at 9am", "buy stamps for the Garden project"])
        #expect(leftOut == 0)
    }

    @Test("A task the note doesn't say is left out and counted")
    func ungrounded() {
        let (list, leftOut) = RambleProposals.proposals(
            from: [
                RambleProposedTask(title: "Book a flight", source: "book a flight to Rome"),
                RambleProposedTask(title: "Milch kaufen", source: "Milch kaufen"),
                RambleProposedTask(title: "", source: "Milch kaufen"),
                RambleProposedTask(title: "Boot kaufen", source: ""),
            ], in: "Milch kaufen", reading: reading)
        #expect(list.map(\.title) == ["Milch kaufen"])
        #expect(leftOut == 3)
    }

    @Test(
        "A project the note doesn't name, an unknown one and one of two with the name are not chosen",
        arguments: ["Website Relaunch", "Holidays", "Twin", ""])
    func unclearProject(name: String) {
        let note = "Buy seeds for the Twin project"
        let (list, _) = RambleProposals.proposals(
            from: [RambleProposedTask(title: "Buy seeds", source: note, project: name)], in: note, reading: reading)
        #expect(list.map(\.projectID) == [nil])
    }

    @Test("A project mentioned only by a different task cannot take this one")
    func separateProjects() {
        let note = "Buy seeds for the Garden project. Call the doctor tomorrow."
        let result = RambleProposals.proposals(
            from: [
                RambleProposedTask(title: "Buy seeds", source: "Buy seeds for the Garden project", project: "Garden"),
                RambleProposedTask(title: "Call the doctor", source: "Call the doctor tomorrow", project: "Garden"),
            ], in: note, reading: reading)
        #expect(result.list.map(\.projectID) == ["garden", nil])
        #expect(result.leftOut == 0)
    }

    @Test(
        "An explicit heading can name the project for several tasks",
        arguments: [
            ("Für das Projekt Garten: Samen kaufen, Rasen mähen.", "Garten", "Samen kaufen", "Rasen mähen", "garten"),
            (
                "Fürs Projekt Garten: um 14:30 Samen kaufen und Rasen mähen.", "Garten", "Samen kaufen", "Rasen mähen",
                "garten"
            ),
            ("Three things for the Garden project: buy seeds and mow.", "Garden", "buy seeds", "mow", "garden"),
            ("Website Relaunch: email Ben and call Anna.", "Website Relaunch", "email Ben", "call Anna", "relaunch"),
        ])
    func heading(note: String, name: String, first: String, second: String, id: String) {
        let answers = [first, second].map { RambleProposedTask(title: $0, source: $0, project: name) }
        let result = RambleProposals.proposals(from: answers, in: note, reading: reading)
        #expect(result.list.map(\.projectID) == [ProjectID(id), ProjectID(id)])
    }

    @Test(
        "A heading ends at a sentence, a new project or a line break",
        arguments: [
            "Not for the Garden project: Call Anna", "Project Garten, for the Garden project: Call Anna",
            "Garden: buy seeds. Call Anna", "Garden: buy seeds\nCall Anna",
            "Garden: buy seeds, Projekt Garten: Call Anna", "Garden tools: Call Anna",
        ])
    func unrelatedHeading(note: String) {
        let answer = RambleProposedTask(title: "Call Anna", source: "Call Anna", project: "Garden")
        let result = RambleProposals.proposals(from: [answer], in: note, reading: reading)
        #expect(result.list.map(\.projectID) == [nil])
    }

    @Test("The same task under two different headings is kept twice")
    func differentHeadings() {
        let answers = ["Garten", "Website Relaunch"].map {
            RambleProposedTask(title: "Plan", source: "Plan", project: $0)
        }
        let result = RambleProposals.proposals(
            from: answers, in: "Projekt Garten: Plan. Website Relaunch: Plan.", reading: reading)
        #expect(result.list.map(\.projectID) == ["garten", "relaunch"])
    }

    @Test("A repeated date already in the previous source does not extend it")
    func repeatedDay() {
        let note = "Anna morgen anrufen. Morgen Milch kaufen."
        let answers = ["Anna morgen anrufen", "morgen", "Morgen Milch kaufen"].map {
            RambleProposedTask(title: $0, source: $0)
        }
        let result = RambleProposals.proposals(from: answers, in: note, reading: reading)
        #expect(result.list.map(\.source?.text) == ["Anna morgen anrufen", "Morgen Milch kaufen"])
    }

    @Test("Repeated words point at successive occurrences, even with different casing")
    func repeatedSource() {
        let note = "Call Anna, call Anna"
        let result = RambleProposals.proposals(
            from: [
                RambleProposedTask(title: "Ask Anna about rent", source: "Call Anna"),
                RambleProposedTask(title: "Ask Anna about keys", source: "Call Anna"),
            ], in: note, reading: reading)
        #expect(result.list.map(\.source?.text) == ["Call Anna", "call Anna"])
    }

    @Test("A day the model made a task of its own goes to the task before it")
    func onlyADate() {
        let note = "Anna anrufen, nein, erst am Samstag um 11 Uhr"
        let (list, leftOut) = RambleProposals.proposals(
            from: [
                RambleProposedTask(title: "Anna anrufen", source: "Anna anrufen"),
                RambleProposedTask(title: "erst am Samstag um 11 Uhr", source: "nein, erst am Samstag um 11 Uhr"),
            ], in: note, reading: reading)
        #expect(expected(list) == [Expected(title: "Anna anrufen", due: .floating(Self.saturday, hour: 11))])
        #expect(list.map(\.source?.text) == [note])
        #expect(leftOut == 0)
    }

    @Test("The model hears only of projects with a word in the note")
    func projectNames() {
        #expect(reading.projectNames(in: "Den Garten gießen, dann der Relaunch") == ["Garten", "Website Relaunch"])
        #expect(reading.projectNames(in: "Buy milk").isEmpty)
    }

    // MARK: What may be saved

    @Test("What is wrong with the selected tasks")
    func issues() {
        let list = [
            RambleProposal(title: "Buy milk", source: nil, projectID: "garden"),
            RambleProposal(title: " ", source: nil),
            RambleProposal(title: String(repeating: "a", count: SubtaskSteps.maximumTitleLength + 1), source: nil),
            RambleProposal(title: "enc:v1:abc:def", source: nil),
            RambleProposal(title: "Buy seeds", source: nil, projectID: "gone"),
            RambleProposal(title: "buy  milk", source: nil, projectID: "garden"),
            // Another place or day is another task.
            RambleProposal(title: "Buy milk", source: nil),
            RambleProposal(title: "Buy milk", source: nil, projectID: "garden", due: .allDay(Self.friday)),
            RambleProposal(title: "", source: nil, isSelected: false),
        ]
        let issues = RambleProposals.issues(in: list, targets: ["garden"])
        #expect(
            list.map { issues[$0.id] } == [
                nil, .empty, .tooLong, .notAllowed, .projectUnavailable, .duplicate, nil, nil, nil,
            ])
    }

    // MARK: The spoken language

    @Test(
        "The first of the user's languages that can be transcribed, in its region when there is one",
        arguments: [
            (["de-DE"], "de_DE" as String?), (["de-AT", "en-US"], "de_DE"), (["en-GB"], "en_GB"),
            (["cy-GB", "en-US"], "en_US"), (["cy-GB"], nil),
        ])
    func language(preferred: [String], chosen: String?) {
        let offered = ["en_US", "en_GB", "de_DE"].map(Locale.init(identifier:))
        #expect(
            RambleSpeech.language(for: preferred.map(Locale.init(identifier:)), among: offered)?.identifier == chosen)
    }
}
