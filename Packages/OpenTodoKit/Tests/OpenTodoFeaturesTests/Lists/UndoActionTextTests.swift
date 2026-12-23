import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoModel

/// What Undo says about each change (``UndoActionText``, issue #178), in English and
/// German, from the app's String Catalogs as they are in the repository: the
/// `Localizable` catalog (App/Shared/Localizable.xcstrings), the task detail's
/// (App/iOS/TaskDetail/TaskDetail.xcstrings) and the task trees'
/// (App/Shared/TaskTrees/TaskTrees.xcstrings).
@Suite("Undo action text")
struct UndoActionTextTests {
    /// `table → key → language → value`; table `nil` is `Localizable`.
    private static let catalogs: [String?: [String: [String: String]]] = {
        // Tests/OpenTodoFeaturesTests/Lists/ → the repository root, five levels up.
        var root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<5 { root.deleteLastPathComponent() }
        var catalogs: [String?: [String: [String: String]]] = [:]
        catalogs[nil] = catalog(at: root.appendingPathComponent("App/Shared/Localizable.xcstrings"))
        catalogs[UndoActionText.taskDetailTable] = catalog(
            at: root.appendingPathComponent("App/iOS/TaskDetail/TaskDetail.xcstrings"))
        catalogs[UndoActionText.taskTreesTable] = catalog(
            at: root.appendingPathComponent("App/Shared/TaskTrees/TaskTrees.xcstrings"))
        catalogs[UndoActionText.whenTable] = catalog(at: root.appendingPathComponent("App/Shared/When/When.xcstrings"))
        catalogs[UndoActionText.selectionTable] = catalog(
            at: root.appendingPathComponent("App/Shared/Selection/Selection.xcstrings"))
        catalogs[UndoActionText.structureTable] = catalog(
            at: root.appendingPathComponent("App/Shared/Structure/Structure.xcstrings"))
        catalogs[UndoActionText.teamsTable] = catalog(at: root.appendingPathComponent("App/Shared/Teams/Teams.xcstrings"))
        catalogs[UndoActionText.repeatTable] = catalog(
            at: root.appendingPathComponent("App/Shared/Repeat/Repeat.xcstrings"))
        catalogs[UndoActionText.orderingTable] = catalog(
            at: root.appendingPathComponent("App/Shared/Ordering/Ordering.xcstrings"))
        catalogs[UndoActionText.rambleTable] = catalog(
            at: root.appendingPathComponent("App/Shared/Ramble/Ramble.xcstrings"))

        catalogs[UndoActionText.timelineTable] = catalog(
            at: root.appendingPathComponent("App/Shared/DayTimeline/Timeline.xcstrings"))
        return catalogs
    }()

    private static func catalog(at file: URL) -> [String: [String: String]]? {
        guard let data = try? Data(contentsOf: file),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let strings = json["strings"] as? [String: [String: Any]]
        else { return nil }
        return strings.mapValues { entry in
            let localizations = entry["localizations"] as? [String: [String: Any]] ?? [:]
            return localizations.compactMapValues { localization in
                (localization["stringUnit"] as? [String: Any])?["value"] as? String
            }
        }
    }

    private static let occurrenceDay = CalendarDay(year: 2026, month: 12, day: 8)
    private static let nextDay = CalendarDay(year: 2026, month: 12, day: 9)

    /// One action of every kind; the switch in ``expected(_:)`` makes a new kind fail to
    /// compile until it has its texts here.
    private static let actions: [UndoAction] = [
        .completed(title: "Buy milk"),
        .completedOccurrence(RepeatCompletion(title: "Water the plants", date: occurrenceDay, next: nextDay)),
        .completedOccurrence(RepeatCompletion(title: "Water the plants", date: occurrenceDay, next: nil)),
        .reopened(title: "Buy milk"),
        .skipped(title: "Water the plants"),
        .retitled,
        .notesChanged,
        .dueChanged,
        .moved(projectName: "Work"),
        .moved(projectName: nil),
        .reordered,
        .priorityChanged(priority: TaskItem.defaultPriority),
        .priorityChanged(priority: 1),
        .timeChanged,
        .durationChanged,
        .deadlineChanged,
        .labelsChanged,
        .repeatChanged,
        .repeatStopped,
        .locationChanged,
        .locationRemoved,
        .reminderAdded,
        .reminderChanged,
        .reminderArmedAgain,
        .reminderRemoved,
        .commentAdded,
        .commentDeleted,
        .subtaskAdded(title: "Oat milk"),
        .tasksAdded(title: "Buy milk (+2)"),
        .deleted(title: "Buy milk"),
        .scheduled(.today),
        .scheduled(.thisEvening),
        .scheduled(.tomorrow),
        .scheduled(.weekend),
        .scheduled(.nextWeek),
        .scheduled(.someday),
        .scheduled(.noDate),
        .completedTasks(count: 3),
        .reopenedTasks(count: 2),
        .deletedTasks(count: 12),
        .assigneeChanged,
        .projectArchived(name: "Garden"),
        .projectRestored(name: "Garden"),
    ] + StructureUndo.Kind.allCases.flatMap { kind in
        StructureUndo.Change.allCases.map { UndoAction.structure(StructureUndo(kind, $0, name: "Garden")) }
    }

    /// The text in English and in German.
    private func expected(_ action: UndoAction) -> (english: String, german: String) {
        switch action {
        case .completed: ("Completed: Buy milk", "Erledigt: Buy milk")
        case let .completedOccurrence(completion): Self.occurrenceTexts(completion)
        case .reopened: ("Marked as not done: Buy milk", "Als nicht erledigt markiert: Buy milk")
        case .skipped: ("Skipped: Water the plants", "Übersprungen: Water the plants")
        case .retitled: ("Title changed", "Titel geändert")
        case .notesChanged: ("Notes changed", "Notizen geändert")
        case .dueChanged: ("Due date changed", "Fälligkeitsdatum geändert")
        case .moved(projectName: _?): ("Moved to Work", "Verschoben nach Work")
        case .moved(nil): ("Removed from project", "Aus dem Projekt entfernt")
        case .reordered: ("Order changed", "Reihenfolge geändert")
        case .priorityChanged(TaskItem.defaultPriority): ("Priority removed", "Priorität entfernt")
        case .priorityChanged: ("Priority set to 1", "Priorität auf 1 gesetzt")
        case .timeChanged: ("Time changed", "Uhrzeit geändert")
        case .durationChanged: ("Duration changed", "Dauer geändert")
        case .deadlineChanged: ("Deadline changed", "Deadline geändert")
        case .labelsChanged: ("Labels changed", "Labels geändert")
        case .repeatChanged: ("Repeat changed", "Wiederholung geändert")
        case .repeatStopped: ("Repeat stopped", "Wiederholung beendet")
        case .locationChanged: ("Location changed", "Ort geändert")
        case .locationRemoved: ("Location removed", "Ort entfernt")
        case .reminderAdded: ("Reminder added", "Erinnerung hinzugefügt")
        case .reminderChanged: ("Reminder changed", "Erinnerung geändert")
        case .reminderArmedAgain: ("Reminder armed again", "Erinnerung wieder aktiviert")
        case .reminderRemoved: ("Reminder removed", "Erinnerung entfernt")
        case .commentAdded: ("Comment added", "Kommentar hinzugefügt")
        case .commentDeleted: ("Comment deleted", "Kommentar gelöscht")
        case .subtaskAdded: ("Subtask added: Oat milk", "Unteraufgabe hinzugefügt: Oat milk")
        case .tasksAdded: ("Added: Buy milk (+2)", "Hinzugefügt: Buy milk (+2)")
        case .deleted: ("Deleted: Buy milk", "Gelöscht: Buy milk")
        case .scheduled(.today): ("Moved to Today", "Auf heute verschoben")
        case .scheduled(.thisEvening): ("Moved to This Evening", "Auf heute Abend verschoben")
        case .scheduled(.tomorrow): ("Moved to Tomorrow", "Auf morgen verschoben")
        case .scheduled(.weekend): ("Moved to the Weekend", "Aufs Wochenende verschoben")
        case .scheduled(.nextWeek): ("Moved to Next Week", "Auf nächste Woche verschoben")
        case .scheduled(.someday): ("Moved to Someday", "Nach Irgendwann verschoben")
        case .scheduled(.noDate): ("Due date removed", "Fälligkeitsdatum entfernt")
        case .scheduled(.date): ("", "")
        case .completedTasks: ("Completed 3 tasks", "3 Aufgaben erledigt")
        case .reopenedTasks: ("Marked 2 tasks as not done", "2 Aufgaben als nicht erledigt markiert")
        case .deletedTasks: ("Deleted 12 tasks", "12 Aufgaben gelöscht")
        case let .structure(change): Self.structureTexts(change)
        case .projectArchived: ("Project archived: Garden", "Projekt archiviert: Garden")
        case .projectRestored: ("Project restored: Garden", "Projekt wiederhergestellt: Garden")
        case .assigneeChanged: ("Assignee changed", "Zuständige Person geändert")
        }
    }

    /// A repeating task's occurrence (issue #410), with the days as the When picker
    /// writes them.
    private static func occurrenceTexts(_ completion: RepeatCompletion) -> (String, String) {
        let planner = WhenPlanner(now: Date(), calendar: .current)
        func day(_ day: CalendarDay, _ locale: String) -> String {
            planner.shortDate(day, locale: Locale(identifier: locale))
        }
        let english = "Completed: Water the plants (\(day(completion.date, "en_US")))."
        let german = "Erledigt: Water the plants (\(day(completion.date, "de_DE")))."
        guard let next = completion.next else {
            return (english + " That was the last one.", german + " Das war der letzte Termin.")
        }
        return (english + " Next: \(day(next, "en_US"))", german + " Nächster Termin: \(day(next, "de_DE"))")
    }

    /// Projects, sections and labels (issue #320).
    private static func structureTexts(_ change: StructureUndo) -> (String, String) {
        let kind: (String, String) =
            switch change.kind {
            case .project: ("Project", "Projekt")
            case .section: ("Section", "Abschnitt")
            case .label: ("Label", "Label")
            }
        let verb: (String, String) =
            switch change.change {
            case .added: ("added", "hinzugefügt")
            case .changed: ("changed", "geändert")
            case .deleted: ("deleted", "gelöscht")
            case .moved: ("moved", "verschoben")
            }
        return ("\(kind.0) \(verb.0): Garden", "\(kind.1) \(verb.1): Garden")
    }

    /// `text` in `language`, from its catalog.
    private func resolved(_ text: UndoActionText, language: String, locale: String) throws -> String {
        let catalog = try #require(Self.catalogs[text.table] ?? nil, "The catalog of table \(text.table ?? "nil")")
        let format = try #require(catalog[text.key]?[language], "\(text.key) has a \(language) text")
        return text.filling(format, locale: Locale(identifier: locale))
    }

    @Test("Each change reads in English", arguments: actions)
    func english(_ action: UndoAction) throws {
        #expect(try resolved(UndoActionText(action), language: "en", locale: "en_US") == expected(action).english)
    }

    @Test("Each change reads in German", arguments: actions)
    func german(_ action: UndoAction) throws {
        #expect(try resolved(UndoActionText(action), language: "de", locale: "de_DE") == expected(action).german)
    }

    @Test("Each key's placeholder matches its argument")
    func placeholders() {
        for action in Self.actions {
            let text = UndoActionText(action)
            switch text.argument {
            case nil: #expect(!text.key.contains("%"), "\(text.key)")
            case .text: #expect(text.key.contains("%@"), "\(text.key)")
            case .number: #expect(text.key.contains("%lld"), "\(text.key)")
            case .day: #expect(text.key.contains("%@"), "\(text.key)")
            case let .occurrence(completion):
                #expect(text.key.contains("%1$@") && text.key.contains("%2$@"), "\(text.key)")
                #expect(text.key.contains("%3$@") == (completion.next != nil), "\(text.key)")
            }
        }
    }

    @Test("The task detail's own changes use its catalog, the others the app's")
    func tables() {
        #expect(UndoActionText(.deadlineChanged).table == "TaskDetail")
        #expect(UndoActionText(.labelsChanged).table == "TaskDetail")
        #expect(UndoActionText(.subtaskAdded(title: "Oat milk")).table == "TaskDetail")
        #expect(UndoActionText(.completed(title: "Buy milk")).table == nil)
        #expect(UndoActionText(.priorityChanged(priority: 2)).table == nil)
        #expect(UndoActionText(.completedTasks(count: 2)).table == "Selection")
        #expect(UndoActionText(.deletedTasks(count: 2)).table == "Selection")
    }

    @Test("A task moved to a picked day names the day as the When picker does")
    func movedToADay() throws {
        let day = CalendarDay(year: 2026, month: 12, day: 8)
        let text = UndoActionText(.scheduled(.date(day)))
        #expect(text.key == "Moved to %@")
        #expect(text.table == UndoActionText.whenTable)
        #expect(text.argument == .day(day))
        let planner = WhenPlanner(now: Date(), calendar: .current)
        let english = planner.shortDate(day, locale: Locale(identifier: "en_US"))
        let german = planner.shortDate(day, locale: Locale(identifier: "de_DE"))
        #expect(try resolved(text, language: "en", locale: "en_US") == "Moved to \(english)")
        #expect(try resolved(text, language: "de", locale: "de_DE") == "Auf \(german) verschoben")
    }

    @Test("A repeating task's title is shown as typed, placeholders and all")
    func occurrenceTitleAsTyped() throws {
        let completion = RepeatCompletion(
            title: "Save 20 % (%3$@ and %@)", date: Self.occurrenceDay, next: Self.nextDay)
        let text = UndoActionText(.completedOccurrence(completion))
        #expect(text.table == UndoActionText.repeatTable)
        let english = try resolved(text, language: "en", locale: "en_US")
        #expect(english.hasPrefix("Completed: Save 20 % (%3$@ and %@) ("), "\(english)")
        #expect(!english.hasSuffix("%3$@"), "\(english)")
    }

    @Test("A name is shown as typed")
    func namesAsTyped() throws {
        let text = UndoActionText(.subtaskAdded(title: "Save 20 % (%@ test)"))
        #expect(try resolved(text, language: "en", locale: "en_US") == "Subtask added: Save 20 % (%@ test)")
        #expect(text.argument == .text("Save 20 % (%@ test)"))
    }

    @Test("A title in an action can be replaced before it is shown; other actions stay as they are")
    func showingTitles() {
        let shown: (String) -> String = { $0.hasPrefix("enc:v1:") ? "Encrypted title" : $0 }
        let secret = "enc:v1:bm9uY2U:Y2lwaGVydGV4dA"
        #expect(UndoAction.completed(title: secret).showingTitles(shown) == .completed(title: "Encrypted title"))
        #expect(UndoAction.reopened(title: secret).showingTitles(shown) == .reopened(title: "Encrypted title"))
        #expect(UndoAction.skipped(title: secret).showingTitles(shown) == .skipped(title: "Encrypted title"))
        #expect(UndoAction.deleted(title: secret).showingTitles(shown) == .deleted(title: "Encrypted title"))
        #expect(UndoAction.subtaskAdded(title: secret).showingTitles(shown) == .subtaskAdded(title: "Encrypted title"))
        #expect(UndoAction.tasksAdded(title: secret).showingTitles(shown) == .tasksAdded(title: "Encrypted title"))
        #expect(UndoAction.deleted(title: "Buy milk").showingTitles(shown) == .deleted(title: "Buy milk"))
        #expect(UndoAction.moved(projectName: secret).showingTitles(shown) == .moved(projectName: secret))
        #expect(UndoAction.retitled.showingTitles(shown) == .retitled)
        let text = UndoActionText(UndoAction.deleted(title: secret).showingTitles(shown))
        #expect(text.argument == .text("Encrypted title"))
    }

    @Test("The task detail's keys are the ones its catalog test knows")
    func taskDetailKeys() {
        for action in Self.actions {
            let text = UndoActionText(action)
            guard text.table == UndoActionText.taskDetailTable else { continue }
            #expect(TaskDetailRows.localizationKeys.contains(text.key), "\(text.key)")
        }
    }
}
