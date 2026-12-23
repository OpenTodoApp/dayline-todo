import Foundation
import OpenTodoModel
@testable import OpenTodoRepository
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
            destinationName: revision, contentRevision: [])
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
        prompt.attach(UUID())
        let shown = request()
        let answer = Task { await prompt.confirm(shown) }
        #expect(await pending(prompt) == shown)
        prompt.answer(request("other"), confirmed: true)
        #expect(prompt.pending == shown, "An answer for another request is ignored")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
        #expect(prompt.pending == nil)
    }

    @Test("The sheet identifies creation and previews approved fields", arguments: [false, true])
    func editing(creating: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var edit = request("Garden")
        edit.operation = creating ? .createSharedTask(notes: "New note") : .editTaskText(notes: "New note")
        edit.contentRevision = [
            FieldWrite(.task, "own", "priority", .json(Data("2".utf8)), previous: nil),
            FieldWrite(.task, "own", "due", .json(Data(#"{"date":"2026-12-01"}"#.utf8)), previous: nil),
        ]
        let answer = Task { await prompt.confirm(edit) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.isTextEdit != creating)
        #expect(shown.isCreation == creating)
        #expect(!shown.isRestoration)
        #expect(shown.priority == 2)
        #expect(shown.changesDate)
        #expect(shown.due == Due.allDay(year: 2026, month: 12, day: 1))
        #expect(shown.title == edit.title)
        #expect(shown.project == "Garden")
        #expect(shown.editedNotes == "New note")
        prompt.answer(shown, confirmed: true)
        #expect(await answer.value)
    }

    @Test("A restore flags a private copy going to Trash only for a move", arguments: [false, true])
    func restore(fromPrivate: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var restore = request()
        restore.sourceProjectID = fromPrivate ? nil : restore.destinationProjectID
        restore.taskCount = fromPrivate ? 3 : 1
        restore.operation = .createSharedTask(notes: "Previously shared")
        restore.contentRevision = [
            FieldWrite(.task, "own", "deleted_at", .json(Data("null".utf8)), previous: .json(Data("1234".utf8)))
        ]
        let answer = Task { await prompt.confirm(restore) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.isRestoration && shown.isCreation)
        #expect(shown.trashesPrivateCopy == fromPrivate)
        #expect(shown.count == restore.taskCount)
        #expect(shown.editedNotes == "Previously shared")
        prompt.answer(shown, confirmed: false)
        #expect(await !answer.value)
    }

    @Test("The sheet distinguishes completion from reopening", arguments: [false, true])
    func completion(_ completed: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        let data = Data((completed ? "1234" : "null").utf8)
        edit.contentRevision = [
            FieldWrite(.task, "own", "completed_at", .json(data), previous: nil),
            FieldWrite(.task, "own", "completed_by", .json(Data("null".utf8)), previous: nil),
        ]
        let answer = Task { await prompt.confirm(edit) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        #expect(shown.completion == completed)
        #expect(!shown.clearsNotes && !shown.changesDate)
        prompt.answer(shown, confirmed: false)
        #expect(await !answer.value)
    }

    private func write(_ field: String, _ json: String) -> FieldWrite {
        FieldWrite(.task, "own", field, .json(Data(json.utf8)), previous: nil)
    }

    /// What the sheet shows for `request`, which is then declined.
    private func shown(_ request: SharedDisclosureRequest) async throws -> SharedDisclosurePrompt.Presentation {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        prompt.attach(window)
        let answer = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: window))
        prompt.answer(shown, confirmed: false)
        #expect(await !answer.value)
        return shown
    }

    @Test("The sheet names both projects of a move between shared projects, and only then")
    func betweenSharedProjects() async throws {
        var move = request("Loft")
        #expect(try await shown(move).leavesProject == nil)
        move.operation = .moveTaskBetweenSharedProjects(
            from: .init(projectID: "renovation", ownerID: "u-alex", name: "Renovation"))
        move.taskCount = 2
        let sheet = try await shown(move)
        #expect(sheet.leavesProject == "Renovation" && sheet.project == "Loft" && sheet.count == 2)
        #expect(!sheet.isTextEdit && !sheet.isCreation && !sheet.isDeletion && !sheet.trashesPrivateCopy)
    }

    @Test("A move that stopped halfway isn't offered again, one that never started is")
    func moveFailures() {
        let halfway = WriteFailure.Reason(SharedDisclosureError.incompleteMove)
        #expect(halfway == .incompleteMove && !halfway.isRetryable)
        let offline = WriteFailure.Reason(SharedDisclosureError.unreachable(.offline))
        #expect(offline == .error(.offline) && offline.isRetryable)
    }

    @Test("The sheet shows the plan, labels, location and assignee being sent")
    func fields() async throws {
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        edit.names = .init(labels: ["Home", "Urgent"], assignee: "Alex")
        edit.contentRevision = [
            write("start", #""2026-12-01""#), write("deadline", #""2026-12-24""#),
            write("labels", #"["home","urgent"]"#),
            write("location", #"{"address":"Main Street 1","lat":1.5,"lon":2.25,"name":"Shop"}"#),
            write("evening", "false"), write("day_part", #""morning""#), write("assignee_id", #""u-alex""#),
        ]
        var sheet = try await shown(edit)
        #expect(
            sheet.details == [
                .init(field: .when, value: .starts(CalendarDay(year: 2026, month: 12, day: 1))),
                .init(field: .deadline, value: .day(CalendarDay(year: 2026, month: 12, day: 24))),
                .init(field: .labels, value: .text("Home, Urgent")),
                .init(field: .location, value: .text("Shop\nMain Street 1\n1.5, 2.25")),
                .init(field: .partOfDay, value: .morning),
            ])
        #expect(sheet.assignee == .member(ProjectMember(id: "u-alex", name: "Alex")))
        #expect(sheet.comment == nil && sheet.parent == nil && !sheet.changesDate)

        edit.names = .init()
        edit.contentRevision = [
            write("start", "null"), write("deadline", "null"), write("labels", "[]"), write("location", "null"),
            write("evening", "false"), write("day_part", "null"), write("sector", #""""#), write("assignee_id", "null"),
        ]
        sheet = try await shown(edit)
        #expect(sheet.details.map(\.field) == [.when, .deadline, .labels, .location, .partOfDay, .sector])
        #expect(sheet.details.map(\.value) == [.none, .none, .none, .none, .none, .none])
        #expect(sheet.assignee == .nobody)

        edit.contentRevision = [write("assignee_id", #""u-me""#)]
        #expect(try await shown(edit).assignee == .you)
    }

    @Test("The sheet shows a new duration, a removed one, and none when it isn't sent", arguments: [false, true])
    func duration(creating: Bool) async throws {
        var change = request()
        change.operation = creating ? .createSharedTask(notes: nil) : .editTaskText(notes: nil)
        change.contentRevision = [write("estimate_minutes", "90")]
        var sheet = try await shown(change)
        #expect(sheet.changesEstimate && sheet.estimate == 90)
        #expect(!sheet.changesDate && sheet.details.isEmpty)

        change.contentRevision = [write("estimate_minutes", "null")]
        sheet = try await shown(change)
        #expect(sheet.changesEstimate && sheet.estimate == nil)

        change.contentRevision = [write("priority", "2")]
        sheet = try await shown(change)
        #expect(!sheet.changesEstimate && sheet.estimate == nil)
    }

    /// A write of the repeat rule; `nil` for none.
    private func rule(_ new: String?, replacing old: String?) -> FieldWrite {
        func json(_ rule: String?) -> FieldValue { .json(Data((rule.map { "\"\($0)\"" } ?? "null").utf8)) }
        return FieldWrite(.task, "own", "recurrence", json(new), previous: json(old))
    }

    @Test("The sheet shows the rule exactly as it is sent, and says when it changes a whole series")
    func repeatRule() async throws {
        let monthly = "every 3 months after completion until 2027-01-31"
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        edit.contentRevision = [write("due", #"{"date":"2026-12-07"}"#), rule(monthly, replacing: nil)]
        var sheet = try await shown(edit)
        #expect(sheet.repetition == .rule(monthly) && !sheet.changesSeries)
        #expect(sheet.changesDate && sheet.details.isEmpty)

        edit.contentRevision = [rule(monthly, replacing: "every week")]
        sheet = try await shown(edit)
        #expect(sheet.repetition == .rule(monthly) && sheet.changesSeries)
        #expect(!sheet.changesDate)

        // Not a rule this client reads: shown as it is.
        edit.contentRevision = [rule("every full moon", replacing: "every week")]
        #expect(try await shown(edit).repetition == .rule("every full moon"))

        edit.contentRevision = [rule(nil, replacing: "every week")]
        sheet = try await shown(edit)
        #expect(sheet.repetition == .never && sheet.changesSeries)

        edit.contentRevision = [write("priority", "2")]
        sheet = try await shown(edit)
        #expect(sheet.repetition == nil && !sheet.changesSeries)
    }

    @Test("A series that moves shows every date that moves with it, and the rule it keeps")
    func movedSeries() async throws {
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        edit.keptRule = "every week"
        edit.contentRevision = [
            write("due", #"{"date":"2026-12-08"}"#), write("deadline", #""2026-12-10""#),
            write("start", #""2026-12-06""#),
        ]
        let sheet = try await shown(edit)
        #expect(sheet.repetition == .rule("every week") && sheet.changesSeries)
        #expect(sheet.due == Due.allDay(year: 2026, month: 12, day: 8))
        #expect(
            sheet.details == [
                .init(field: .when, value: .starts(CalendarDay(year: 2026, month: 12, day: 6))),
                .init(field: .deadline, value: .day(CalendarDay(year: 2026, month: 12, day: 10))),
            ])
    }

    @Test("One date of a series is shown with its rule, its notes and what happens to it")
    func occurrence() async throws {
        let due = Due.allDay(year: 2026, month: 12, day: 7)
        var action = request()
        action.keptRule = "every week"
        action.operation = .occurrence(
            .init(kind: .complete, due: due, at: Date(timeIntervalSince1970: 0), notes: "Open every window"))
        var sheet = try await shown(action)
        #expect(sheet.occurrence == SharedDisclosurePrompt.Occurrence(action: .complete, passesOn: false))
        #expect(sheet.changesDate && sheet.due == due && sheet.repetition == .rule("every week"))
        #expect(sheet.editedNotes == "Open every window" && !sheet.clearsNotes)
        // Not a change of the whole series, and not the completion of the task.
        #expect(sheet.isTextEdit && !sheet.changesSeries && sheet.completion == nil)

        action.operation = .occurrence(
            .init(kind: .skip, due: due, at: Date(timeIntervalSince1970: 0), passesOn: true))
        sheet = try await shown(action)
        #expect(sheet.occurrence == SharedDisclosurePrompt.Occurrence(action: .skip, passesOn: true))
        #expect(sheet.editedNotes == nil)
    }

    @Test("Taking back an occurrence shows the date and every plan it puts back, not the record's own fields")
    func undoneOccurrence() async throws {
        var undo = request()
        undo.keptRule = "every week"
        undo.names = .init(assignee: "Alex")
        undo.operation = .occurrence(
            .init(
                kind: .undo, due: .allDay(year: 2026, month: 12, day: 7), at: Date(timeIntervalSince1970: 0)))
        undo.contentRevision = [
            write("due", #"{"date":"2026-12-07"}"#), write("deadline", #""2026-12-09""#),
            write("assignee_id", #""u-alex""#),
            FieldWrite(.task, "record", "deleted_at", .json(Data("1234".utf8)), previous: nil),
            FieldWrite(.task, "record", "completed_at", .json(Data("null".utf8)), previous: nil),
        ]
        let sheet = try await shown(undo)
        #expect(sheet.occurrence == SharedDisclosurePrompt.Occurrence(action: .undo, passesOn: false))
        #expect(sheet.changesDate && sheet.due == .allDay(year: 2026, month: 12, day: 7))
        #expect(sheet.details == [.init(field: .deadline, value: .day(CalendarDay(year: 2026, month: 12, day: 9)))])
        #expect(sheet.assignee == .member(ProjectMember(id: "u-alex", name: "Alex")))
        #expect(sheet.completion == nil && !sheet.changesSeries && !sheet.isRestoration)
    }

    @Test("A new repeating task and one that comes back show their rule", arguments: [false, true])
    func repeatingCreation(restoring: Bool) async throws {
        var creation = request()
        creation.operation = .createSharedTask(notes: nil)
        if restoring {
            creation.keptRule = "every week"
            creation.contentRevision = [
                FieldWrite(.task, "own", "deleted_at", .json(Data("null".utf8)), previous: .json(Data("1234".utf8)))
            ]
        } else {
            creation.contentRevision = [
                write("due", #"{"date":"2026-12-07"}"#), write("recurrence", #""every week""#),
            ]
        }
        let sheet = try await shown(creation)
        #expect(sheet.isCreation && sheet.isRestoration == restoring)
        #expect(sheet.repetition == .rule("every week") && !sheet.changesSeries)
    }

    @Test("What a new plan clears gets no row of its own")
    func replacedPlan() async throws {
        var edit = request()
        edit.operation = .editTaskText(notes: nil)
        edit.contentRevision = [
            write("due", #"{"date":"2026-12-01"}"#), write("start", "null"), write("sector", #""""#),
        ]
        var sheet = try await shown(edit)
        #expect(sheet.changesDate && sheet.details.isEmpty)

        edit.contentRevision = [
            write("due", "null"), write("start", "null"), write("evening", "false"), write("day_part", "null"),
            write("sector", #""2026-W50""#),
        ]
        sheet = try await shown(edit)
        #expect(sheet.changesDate && sheet.due == nil)
        #expect(sheet.details == [.init(field: .sector, value: .text("2026-W50"))])
    }

    @Test("A new subtask names its parent and leaves out what it doesn't have")
    func subtask() async throws {
        var creation = request()
        creation.operation = .createSharedTask(notes: nil)
        creation.names = .init(parent: "Paint")
        creation.contentRevision = [write("labels", "[]"), write("due", "null"), write("parent_id", #""theirs""#)]
        let sheet = try await shown(creation)
        #expect(sheet.isCreation && sheet.parent == "Paint")
        #expect(sheet.details.isEmpty && sheet.assignee == nil && !sheet.changesDate)
    }

    @Test("A deletion shows the notes, parent and rule that go, and shares nothing new")
    func deletion() async throws {
        var change = request()
        change.operation = .deleteTask(notes: "Two coats")
        change.names = .init(parent: "Paint")
        change.keptRule = "every week"
        change.contentRevision = [
            FieldWrite(.task, "own", "deleted_at", .bool(true), previous: .json(Data("null".utf8)))
        ]
        var sheet = try await shown(change)
        #expect(sheet.isDeletion && !sheet.isCreation && !sheet.isRestoration && !sheet.leavesParent)
        #expect(sheet.editedNotes == "Two coats" && sheet.parent == "Paint")
        #expect(sheet.repetition == .rule("every week") && sheet.changesSeries)
        #expect(sheet.completion == nil && sheet.comment == nil && sheet.details.isEmpty)

        change.operation = .deleteTask(notes: nil)
        change.keptRule = nil
        sheet = try await shown(change)
        #expect(sheet.isDeletion && !sheet.clearsNotes && !sheet.changesSeries && sheet.repetition == nil)

        change.operation = .editTaskText(notes: nil)
        #expect(try await !shown(change).isDeletion)
    }

    @Test("A restored subtask says when its parent stays in the Trash", arguments: [false, true])
    func restoredSubtask(leaving: Bool) async throws {
        var restore = request()
        restore.sourceProjectID = restore.destinationProjectID
        restore.operation = .createSharedTask(notes: nil)
        restore.contentRevision = [
            FieldWrite(.task, "own", "deleted_at", .json(Data("null".utf8)), previous: .json(Data("1234".utf8)))
        ]
        if leaving {
            restore.contentRevision.append(
                FieldWrite(
                    .task, "own", "parent_id", .json(Data("null".utf8)), previous: .json(Data(#""theirs""#.utf8))))
        } else {
            restore.names = .init(parent: "Paint")
        }
        let sheet = try await shown(restore)
        #expect(sheet.isRestoration && !sheet.isDeletion && !sheet.trashesPrivateCopy)
        #expect(sheet.leavesParent == leaving && sheet.parent == (leaving ? nil : "Paint"))

        // A new top-level task leaves nothing.
        restore.contentRevision = [write("parent_id", "null")]
        #expect(try await !shown(restore).leavesParent)
    }

    @Test("The sheet shows the section a task goes to and both parents, and tells a new order from a move")
    func placement() async throws {
        var change = request()
        change.sourceProjectID = change.destinationProjectID
        change.operation = .placeTask(
            .init(isReorder: false, sectionID: "hall", section: "Hall", previousParents: ["theirs"]))
        change.names = .init(previousParent: "Paint")
        change.contentRevision = [
            write("project_id", #""renovation""#), write("section_id", #""hall""#),
            FieldWrite(.task, "own", "parent_id", .json(Data("null".utf8)), previous: .json(Data(#""theirs""#.utf8))),
        ]
        var sheet = try await shown(change)
        #expect(
            sheet.placement
                == SharedDisclosurePrompt.Placement(
                    isReorder: false, section: "Hall", changesParent: true, previousParent: "Paint"))
        #expect(sheet.isTextEdit && !sheet.isCreation && !sheet.isRestoration && !sheet.isDeletion)
        #expect(sheet.leavesParent && sheet.parent == nil && !sheet.trashesPrivateCopy)
        #expect(sheet.details.isEmpty && !sheet.changesDate && !sheet.clearsNotes && sheet.editedNotes == nil)

        // The undo takes it back under its parent, outside every section.
        change.operation = .placeTask(.init(isReorder: false, parents: ["theirs"]))
        change.names = .init(parent: "Paint")
        change.contentRevision = [
            write("project_id", #""renovation""#), write("section_id", "null"),
            FieldWrite(.task, "own", "parent_id", .json(Data(#""theirs""#.utf8)), previous: .json(Data("null".utf8))),
        ]
        sheet = try await shown(change)
        #expect(
            sheet.placement
                == SharedDisclosurePrompt.Placement(
                    isReorder: false, section: nil, changesParent: true, previousParent: nil))
        #expect(!sheet.leavesParent && sheet.parent == "Paint")

        // A new order keeps the parent, so only that one is named.
        change.operation = .placeTask(
            .init(
                isReorder: true, sectionID: "hall", section: "Hall", parents: ["theirs", "weekly"],
                previousParents: ["theirs", "weekly"]))
        change.contentRevision = [write("position", "5")]
        sheet = try await shown(change)
        #expect(
            sheet.placement
                == SharedDisclosurePrompt.Placement(
                    isReorder: true, section: "Hall", changesParent: false, previousParent: nil))
        #expect(!sheet.leavesParent && sheet.parent == "Paint")

        change.operation = .editTaskText(notes: nil)
        #expect(try await shown(change).placement == nil)
    }

    @Test("The sheet shows what happens to a section, by name, and nothing of a task")
    func sections() async throws {
        typealias Change = SharedDisclosureRequest.SectionChange
        typealias Shown = SharedDisclosurePrompt.SectionChange
        let tasks: [Change.Item] = [.init(id: "theirs", name: "Paint"), .init(id: "weekly", name: "Air")]
        let cases: [(Change, Shown)] = [
            (
                Change(kind: .create, sectionID: "hall"),
                Shown(action: .create, previousName: nil, order: [], tasks: [])
            ),
            (
                Change(kind: .rename(from: "Corridor"), sectionID: "hall"),
                Shown(action: .rename, previousName: "Corridor", order: [], tasks: [])
            ),
            (
                Change(
                    kind: .reorder, sectionID: "hall",
                    order: [.init(id: "hall", name: "Hall"), .init(id: "kitchen", name: "Kitchen")]),
                Shown(action: .reorder, previousName: nil, order: ["Hall", "Kitchen"], tasks: [])
            ),
            (
                Change(kind: .delete, sectionID: "hall", tasks: tasks),
                Shown(action: .delete, previousName: nil, order: [], tasks: ["Paint", "Air"])
            ),
            (
                Change(kind: .restore, sectionID: "hall", tasks: tasks),
                Shown(action: .restore, previousName: nil, order: [], tasks: ["Paint", "Air"])
            ),
        ]
        var change = request("Renovation")
        change.sourceProjectID = change.destinationProjectID
        change.taskID = ""
        change.title = "Hall"
        for (section, expected) in cases {
            change.operation = .changeSection(section)
            change.taskCount = section.tasks.count
            change.contentRevision = [
                FieldWrite(.section, "hall", "deleted_at", .null, previous: .milliseconds(5)),
                FieldWrite(.task, "theirs", "section_id", .string("hall"), previous: .null),
            ]
            let sheet = try await shown(change)
            #expect(sheet.section == expected)
            #expect(sheet.title == "Hall" && sheet.project == "Renovation")
            // The wording of a task never applies, not even for a deletion or a return.
            #expect(sheet.isTextEdit && !sheet.isCreation && !sheet.isDeletion && !sheet.isRestoration)
            #expect(sheet.placement == nil && sheet.comment == nil && sheet.occurrence == nil)
            #expect(sheet.details.isEmpty && !sheet.changesDate && !sheet.clearsNotes && sheet.completion == nil)
            #expect(!sheet.changesSeries && !sheet.trashesPrivateCopy && !sheet.leavesParent)
        }
        change.operation = .editTaskText(notes: nil)
        #expect(try await shown(change).section == nil)
    }

    @Test("The sheet shows what happens to the project itself, before and after, and nothing of a task or section")
    func projectChanges() async throws {
        typealias Change = SharedDisclosureRequest.ProjectChange
        typealias Shown = SharedDisclosurePrompt.ProjectChange
        let name = FieldChange<String>(old: "Renovation", new: "Conversion")
        let color = FieldChange<String?>(old: "#ef4444", new: "#3b82f6")
        let first = FieldChange<String?>(old: nil, new: "#3b82f6")
        let order: [Change.Item] = [
            .init(id: "renovation", name: "Renovation"), .init(id: "garden", name: "Garden"),
        ]
        let cases: [(Change.Kind, [Change.Item], Shown)] = [
            (.edit(name: name, color: nil), [], Shown(action: .edit, name: name)),
            (.edit(name: nil, color: color), [], Shown(action: .edit, color: color)),
            (.edit(name: name, color: first), [], Shown(action: .edit, name: name, color: first)),
            (.reorder, order, Shown(action: .reorder, order: ["Renovation", "Garden"])),
            (.archive, [], Shown(action: .archive)),
            (.restore, [], Shown(action: .restore)),
        ]
        var change = request("Renovation")
        change.sourceProjectID = change.destinationProjectID
        change.taskID = ""
        change.taskCount = 0
        for (kind, order, expected) in cases {
            change.operation = .changeProject(
                Change(kind: kind, role: .admin, members: ["u-alex", "u-me"], order: order))
            change.title = expected.name?.new ?? "Renovation"
            change.contentRevision = [
                FieldWrite(.project, "renovation", "archived", .bool(true), previous: .bool(false))
            ]
            let sheet = try await shown(change)
            #expect(sheet.projectChange == expected)
            // The name after the change, and the project as its members know it now.
            #expect(sheet.title == change.title && sheet.project == "Renovation")
            #expect(sheet.isTextEdit && !sheet.isCreation && !sheet.isDeletion && !sheet.isRestoration)
            #expect(sheet.section == nil && sheet.placement == nil && sheet.comment == nil && sheet.occurrence == nil)
            #expect(sheet.details.isEmpty && !sheet.changesDate && !sheet.clearsNotes && sheet.completion == nil)
            #expect(!sheet.changesSeries && !sheet.trashesPrivateCopy && !sheet.leavesParent)
        }
        change.operation = .editTaskText(notes: nil)
        #expect(try await shown(change).projectChange == nil)
        change.operation = .changeSection(.init(kind: .create, sectionID: "hall"))
        #expect(try await shown(change).projectChange == nil)
    }

    @Test("The sheet shows a comment with its action, text and mentions")
    func comments() async throws {
        var change = request()
        change.operation = .addComment(body: "Blue, @Alex?")
        change.names = .init(mentions: ["Alex"])
        var sheet = try await shown(change)
        #expect(sheet.comment == SharedDisclosurePrompt.Comment(action: .add, body: "Blue, @Alex?", mentions: ["Alex"]))
        #expect(sheet.isTextEdit && !sheet.isCreation && !sheet.isRestoration && !sheet.clearsNotes)

        change.names = .init()
        change.operation = .deleteComment(body: "Typo")
        sheet = try await shown(change)
        #expect(sheet.comment == SharedDisclosurePrompt.Comment(action: .delete, body: "Typo", mentions: []))
        change.operation = .restoreComment(body: "Typo")
        sheet = try await shown(change)
        #expect(sheet.comment == SharedDisclosurePrompt.Comment(action: .restore, body: "Typo", mentions: []))
        #expect(sheet.completion == nil && sheet.details.isEmpty)
    }

    @Test("An open sheet keeps the question above its window on return", arguments: [false, true])
    func returningToSheet(sheetFirst: Bool) async throws {
        let prompt = SharedDisclosurePrompt()
        let window = UUID()
        let sheet = UUID()
        let request = request()
        prompt.attach(window)
        prompt.attach(sheet, covering: window)
        prompt.detach(window)
        prompt.detach(sheet)

        if sheetFirst { prompt.attach(sheet, covering: window) }
        prompt.attach(window)
        if !sheetFirst { prompt.attach(sheet, covering: window) }
        let answer = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        #expect(prompt.presentation(in: window) == nil)
        let first = try #require(prompt.presentation(in: sheet))
        prompt.detach(sheet)
        #expect(await answer.value == false)

        let retry = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        let next = try #require(prompt.presentation(in: window))
        prompt.answer(first, confirmed: true)
        #expect(prompt.presentation(in: window) == next)
        prompt.answer(next, confirmed: true)
        #expect(await retry.value)
    }

    @Test("Closing the presenting window revokes only its own prompt, even on an identical retry")
    func staleWindow() async throws {
        let prompt = SharedDisclosurePrompt()
        let request = request()
        #expect(await prompt.confirm(request) == false)
        let first = UUID()
        let second = UUID()
        prompt.attach(first)
        prompt.attach(second)
        let answer = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        let shown = try #require(prompt.presentation(in: second))
        #expect(prompt.presentation(in: first) == nil)
        prompt.detach(second)
        #expect(await answer.value == false)
        let retry = Task { await prompt.confirm(request) }
        _ = try #require(await pending(prompt))
        prompt.answer(shown, confirmed: true)
        #expect(prompt.pending == request)
        prompt.close()
        #expect(await retry.value == false)
        prompt.attach(first)
        #expect(await prompt.confirm(request) == false)
    }

    @Test("Declining, cancelling and a second request all refuse")
    func refuses() async throws {
        let prompt = SharedDisclosurePrompt()
        prompt.attach(UUID())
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
