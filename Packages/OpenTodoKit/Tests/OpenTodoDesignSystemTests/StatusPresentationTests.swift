import Foundation
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoDesignSystem

@Suite("Sync status, completion, empty states, quick add")
struct StatusPresentationTests {
    static let english = Locale(identifier: "en_US")
    static let german = Locale(identifier: "de_DE")

    @Test("Every sync state has words and a symbol")
    func syncStates() {
        let cases: [(SyncState, String, String)] = [
            (.synced, "Synced", "Synchronisiert"),
            (.notSynced, "Waiting to sync", "Wartet auf Abgleich"),
            (.savedOnWatch, "Saved on Watch", "Auf der Watch gespeichert"),
            (.sentToPhone, "Sent to iPhone", "An iPhone gesendet"),
            (.failed(.offline), "Not synced", "Nicht synchron"),
            (.rejected(reason: "forbidden"), "Change refused", "Änderung abgelehnt"),
        ]
        for (state, english, german) in cases {
            let presentation = SyncStatusPresentation(state, locale: Self.english)
            #expect(presentation.label == english)
            #expect(SyncStatusPresentation(state, locale: Self.german).label == german)
            #expect(!presentation.symbolName.isEmpty)
        }
    }

    @Test("The Watch stages are distinguishable without colour")
    func watchStagesDistinct() {
        let stages: [SyncState] = [.savedOnWatch, .sentToPhone, .synced]
        let presentations = stages.map { SyncStatusPresentation($0, locale: Self.english) }
        #expect(Set(presentations.map(\.label)).count == 3)
        #expect(Set(presentations.map(\.symbolName)).count == 3)
    }

    @Test("A failed change says why and can be retried")
    func failed() {
        let presentation = SyncStatusPresentation(.failed(.offline), locale: Self.english)
        #expect(presentation.detail == "You're offline")
        #expect(presentation.canRetry)
        #expect(presentation.tone == .problem)
        #expect(presentation.accessibilityLabel == "Not synced, You're offline")
        // Unsent but not failed: no retry, and a different symbol than failed.
        let pending = SyncStatusPresentation(.notSynced, locale: Self.english)
        #expect(!pending.canRetry)
        #expect(pending.detail == nil)
        #expect(pending.symbolName != presentation.symbolName)
    }

    @Test("A refused change explains known reasons")
    func rejected() {
        #expect(SyncStatusPresentation(.rejected(reason: "forbidden"), locale: Self.english).detail
            == "You don't have permission to make this change.")
        #expect(SyncStatusPresentation(.rejected(reason: "invalid"), locale: Self.english).detail
            == "The server didn't accept this value.")
        #expect(SyncStatusPresentation(.rejected(reason: "something-new"), locale: Self.english).detail
            == "The server refused this change.")
        #expect(!SyncStatusPresentation(.rejected(reason: "invalid"), locale: Self.english).canRetry)
    }

    @Test("Completion action names")
    func completion() {
        #expect(CompletionPresentation(isCompleted: false, locale: Self.english).actionName == "Complete")
        #expect(CompletionPresentation(isCompleted: false, locale: Self.german).actionName == "Erledigen")
        #expect(CompletionPresentation(isCompleted: true, locale: Self.english).actionName == "Mark as Not Done")
        #expect(CompletionPresentation(isCompleted: true, locale: Self.german).actionName
            == "Als nicht erledigt markieren")
        #expect(CompletionPresentation(isCompleted: true, locale: Self.english).statusText == "Completed")
        #expect(CompletionPresentation(isCompleted: false, locale: Self.english).statusText == nil)
        #expect(CompletionPresentation(isCompleted: false).symbolName
            != CompletionPresentation(isCompleted: true).symbolName)
    }

    @Test("A skipped occurrence reads Skipped and offers Undo Skip, in both languages (#417)")
    func skipped() {
        let english = CompletionPresentation(isCompleted: true, isSkipped: true, priority: 1, locale: Self.english)
        #expect(english.actionName == "Undo Skip")
        #expect(english.statusText == "Skipped")
        #expect(english.isSkipped)
        #expect(english.tint == nil)
        let german = CompletionPresentation(isCompleted: true, isSkipped: true, locale: Self.german)
        #expect(german.actionName == "Überspringen widerrufen")
        #expect(german.statusText == "Übersprungen")
        // Not the checkmark of a completion, and not the open circle.
        #expect(english.symbolName != CompletionPresentation(isCompleted: true).symbolName)
        #expect(english.symbolName != CompletionPresentation(isCompleted: false).symbolName)
        // A record reopened since is an open occurrence, whatever `skipped` still holds.
        let reopened = CompletionPresentation(isCompleted: false, isSkipped: true, locale: Self.english)
        #expect(reopened == CompletionPresentation(isCompleted: false, locale: Self.english))
        #expect(!reopened.isSkipped)
    }

    @Test("Empty states")
    func emptyStates() {
        let today = EmptyStatePresentation(.today, locale: Self.english)
        #expect(today.title == "Nothing planned for today")
        #expect(today.actionTitle == "Add Task")
        #expect(EmptyStatePresentation(.inbox, locale: Self.english).title == "Inbox zero")
        #expect(EmptyStatePresentation(.today, locale: Self.german).title == "Für heute ist nichts geplant")
        #expect(EmptyStatePresentation(.inbox, locale: Self.german).actionTitle == "Aufgabe hinzufügen")
    }

    @Test("Quick add texts")
    func quickAdd() {
        #expect(QuickAddPresentation(locale: Self.english).placeholder == "New task")
        #expect(QuickAddPresentation(locale: Self.german).placeholder == "Neue Aufgabe")
        #expect(QuickAddPresentation(locale: Self.english).addActionName == "Add Task")
    }
}

/// VoiceOver reads a row as title, due date, project, labels, priority, status, then
/// the actions (docs/design.md "Task row", "Design acceptance").
@Suite("TaskRowPresentation")
struct TaskRowPresentationTests {
    static let english = Locale(identifier: "en_GB")
    static let german = Locale(identifier: "de_DE")

    static func task(_ key: Fixtures.SampleTask, _ language: FixtureLanguage = .english) -> TaskItem {
        Fixtures.sample(language).tasks.first { $0.id == key.id(language) }!
    }

    static func row(
        _ task: TaskItem,
        project: String?,
        labels: [String] = [],
        context: TaskRowContext = .standard,
        locale: Locale = english,
        showsSyncedStatus: Bool = false,
        differentiateWithoutColor: Bool = false
    ) -> TaskRowPresentation {
        TaskRowPresentation(
            task: task, projectName: project, labelNames: labels, context: context,
            now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar, locale: locale,
            showsSyncedStatus: showsSyncedStatus, differentiateWithoutColor: differentiateWithoutColor)
    }

    @Test("Order: title, due, project, labels, priority, status, then actions")
    func readingOrder() {
        var task = Self.task(.expenseReport)
        task.syncState = .failed(.offline)
        let row = Self.row(task, project: "Work", labels: ["Paperwork", "Quick", "Office"])
        #expect(row.accessibilityLabel
            == "Submit expense report, Overdue since yesterday, Project: Work, "
            + "Labels: Paperwork, Quick, Office, Priority 1, Not synced, You're offline")
        #expect(row.completion.actionName == "Complete")
        #expect(row.retryActionName == "Retry")
        #expect(row.actionNames == ["Complete", "Retry"])
    }

    @Test("Completed task with priority: priority before status")
    func completedWithPriority() {
        var task = Self.task(.waterPlants)
        task.priority = 2
        let row = Self.row(task, project: "Home")
        #expect(row.accessibilityLabel == "Water the plants, Due: Today, Project: Home, Priority 2, Completed")
        #expect(row.actionNames == ["Mark as Not Done"])
        // A done circle is the accent, whatever the priority (design review L-8); the
        // priority stays in the words.
        #expect(row.completion.tint == nil)
    }

    @Test("A skipped occurrence record's row says Skipped, not Completed, and offers Undo Skip (#417)")
    func skippedRecord() {
        // The sample's skipped record of a daily habit: `completed_at` and `skipped`.
        let task = Self.task(.waterVegetables)
        #expect(task.isSkippedOccurrence)
        let row = Self.row(task, project: "Home")
        #expect(row.skippedText == "Skipped")
        #expect(row.completion.statusText == "Skipped")
        #expect(row.completion.isSkipped)
        #expect(row.hasMetadata)
        #expect(row.accessibilityLabel.hasSuffix("Project: Home, Skipped"))
        #expect(!row.accessibilityLabel.contains("Completed"))
        #expect(row.actionNames == ["Undo Skip"])

        let german = Self.row(Self.task(.waterVegetables, .german), project: "Zuhause", locale: Self.german)
        #expect(german.skippedText == "Übersprungen")
        #expect(german.accessibilityLabel.hasSuffix("Projekt: Zuhause, Übersprungen"))
        #expect(!german.accessibilityLabel.contains("Erledigt"))
        #expect(german.actionNames == ["Überspringen widerrufen"])
    }

    @Test("Only a skipped record reads Skipped: a done record and a reopened one do not (#417)")
    func notSkipped() {
        // A done occurrence record.
        let done = Self.row(Self.task(.weeklyReview), project: "Work")
        #expect(done.skippedText == nil)
        #expect(done.completion.statusText == "Completed")
        #expect(done.actionNames == ["Mark as Not Done"])
        // The skipped record after Undo Skip: `completed_at` cleared, `skipped` left as it is
        // (docs/server-contract.md, "Reopening a skipped record").
        var reopened = Self.task(.waterVegetables)
        reopened.completedAt = nil
        #expect(!reopened.isSkippedOccurrence)
        let row = Self.row(reopened, project: "Home")
        #expect(row.skippedText == nil)
        #expect(row.completion.statusText == nil)
        #expect(row.actionNames == ["Complete"])
    }

    @Test("German reading order")
    func readingOrderGerman() {
        var task = Self.task(.longTitle, .german)
        task.syncState = .savedOnWatch
        let row = Self.row(task, project: "Zuhause", locale: Self.german)
        #expect(row.accessibilityLabel == task.title + ", Fällig: Heute, 18:00, Projekt: Zuhause, Auf der Watch gespeichert")
        var urgent = Self.task(.renewPassport, .german)
        urgent.priority = 1
        #expect(Self.row(urgent, project: nil, labels: ["Papierkram"], locale: Self.german).accessibilityLabel
            == urgent.title + ", Seit 3 Tagen überfällig, Labels: Papierkram, Priorität 1")
        #expect(row.completion.actionName == "Erledigen")
        #expect(row.retryActionName == nil)
    }

    @Test("Completed task: status says Completed, action reopens")
    func completed() {
        let row = Self.row(Self.task(.waterPlants), project: "Home")
        #expect(row.accessibilityLabel == "Water the plants, Due: Today, Project: Home, Completed")
        #expect(row.completion.actionName == "Mark as Not Done")
        #expect(row.due?.isOverdue == false)
    }

    /// Voice Control (audit H-3): "Tap Submit expense report", and for a long title also
    /// its first words ("Tap Renew passport"), never the whole spoken label with its
    /// metadata.
    @Test("Voice Control names a row by its title, and a long title also by its first words")
    func inputLabels() {
        let short = Self.row(Self.task(.expenseReport), project: "Work", labels: ["Paperwork"])
        #expect(short.inputLabels == ["Submit expense report"])
        var long = Self.task(.buyMilk)
        long.title = "Renew passport: book an appointment, bring photos"
        #expect(Self.row(long, project: nil).inputLabels
            == ["Renew passport: book an appointment, bring photos", "Renew passport"])
        long.title = "Call the plumber about the kitchen sink"
        #expect(Self.row(long, project: nil).inputLabels
            == ["Call the plumber about the kitchen sink", "Call the plumber"])
        long.title = "  Water   the plants  "
        #expect(Self.row(long, project: nil).inputLabels == ["Water the plants"])
        // An encrypted title is named by its placeholder, never by the stored value.
        var encrypted = Self.task(.buyMilk)
        encrypted.title = "enc:v1:abcdefghijklmnop"
        #expect(Self.row(encrypted, project: nil).inputLabels == ["Encrypted title"])
        #expect(Self.row(encrypted, project: nil, locale: Self.german).inputLabels == ["Verschlüsselter Titel"])
    }

    @Test(
        "Voice Control's names for a title: single spaces, then its first words",
        arguments: [
            ("", []),
            (" \n\t ", []),
            ("Milk", ["Milk"]),
            ("Buy oat milk", ["Buy oat milk"]),
            ("Buy oat milk today", ["Buy oat milk today", "Buy oat milk"]),
            // Any white space parts words, a no-break and an ideographic space too.
            ("Buy\u{A0}oat\r\nmilk\u{3000}today", ["Buy oat milk today", "Buy oat milk"]),
            // The clause ends the short form, and its marks are taken off.
            ("Call: Anna", ["Call: Anna", "Call"]),
            ("(Maybe) call Anna", ["(Maybe) call Anna", "Maybe"]),
            ("Pay rent – before Friday", ["Pay rent – before Friday", "Pay rent"]),
            ("Done!", ["Done!", "Done"]),
            ("v1.2 release notes today", ["v1.2 release notes today", "v1.2 release notes"]),
            // Only marks: no short form.
            ("— ?", ["— ?"]),
            ("... call Anna", ["... call Anna"]),
            // Accents (composed or not), emoji sequences, and scripts without spaces.
            ("Überweisung für Müller prüfen", ["Überweisung für Müller prüfen", "Überweisung für Müller"]),
            ("U\u{308}ber cafe\u{301}, dann heim", ["U\u{308}ber cafe\u{301}, dann heim", "U\u{308}ber cafe\u{301}"]),
            ("👩‍👩‍👧‍👦 Foto 🇩🇪 ✈️ drucken", ["👩‍👩‍👧‍👦 Foto 🇩🇪 ✈️ drucken", "👩‍👩‍👧‍👦 Foto 🇩🇪"]),
            ("明日までに報告書を提出する、部長に確認", ["明日までに報告書を提出する、部長に確認"]),
            ("اتصل بالطبيب غدا صباحا", ["اتصل بالطبيب غدا صباحا", "اتصل بالطبيب غدا"]),
        ] as [(String, [String])])
    func inputLabelWords(_ title: String, _ expected: [String]) {
        #expect(TaskRowPresentation.inputLabels(for: title) == expected)
    }

    @Test("The circle's tint is the priority's, for every priority and outside 1...4", arguments: -1...6)
    func completionTint(priority: Int) {
        let tint = PriorityPresentation(priority: priority, locale: Self.english)?.tint
        #expect(CompletionPresentation(isCompleted: false, priority: priority, locale: Self.english).tint == tint)
        #expect(CompletionPresentation(isCompleted: true, priority: priority, locale: Self.english).tint == nil)
        #expect(tint == [1: .red, 2: .orange][priority])
    }

    @Test("Inbox task: title only; synced status is quiet unless asked")
    func minimal() {
        let task = Self.task(.buyMilk)
        let row = Self.row(task, project: nil)
        #expect(row.accessibilityLabel == "Buy milk")
        #expect(row.syncStatus == nil)
        #expect(row.due == nil)
        let watch = Self.row(task, project: nil, showsSyncedStatus: true)
        #expect(watch.accessibilityLabel == "Buy milk, Synced")
    }
}

/// The row leaves out what the list already says (docs/design.md "Task row").
@Suite("TaskRow context, labels and priority")
struct TaskRowAnatomyTests {
    static func task(_ key: Fixtures.SampleTask) -> TaskItem { TaskRowPresentationTests.task(key) }

    static func row(
        _ task: TaskItem,
        project: String? = "Work",
        labels: [String] = [],
        context: TaskRowContext = .standard,
        differentiateWithoutColor: Bool = false
    ) -> TaskRowPresentation {
        TaskRowPresentationTests.row(
            task, project: project, labels: labels, context: context,
            differentiateWithoutColor: differentiateWithoutColor)
    }

    @Test("Today: the time only; all-day today shows no date; overdue stays in words")
    func today() {
        let timed = Self.row(Self.task(.longTitle), context: .today)
        #expect(timed.due?.text == "18:00")
        let allDay = Self.row(Self.task(.callPlumber), project: nil, context: .today)
        #expect(allDay.due == nil)
        #expect(allDay.accessibilityLabel == Self.task(.callPlumber).title)
        let overdue = Self.row(Self.task(.expenseReport), context: .today)
        #expect(overdue.due?.text == "Overdue since yesterday")
        #expect(overdue.due?.isOverdue == true)
        // The standard context keeps the day.
        #expect(Self.row(Self.task(.longTitle)).due?.text == "Today, 18:00")
    }

    @Test("Inside a project: no project name; another project's tasks still show theirs")
    func project() {
        let work = Fixtures.SampleProject.work.id(.english)
        let task = Self.task(.prepareSlides)
        #expect(task.projectID == work)
        let inside = Self.row(task, context: .project(work))
        #expect(inside.projectName == nil)
        #expect(!inside.accessibilityLabel.contains("Project"))
        let elsewhere = Self.row(task, context: .project(Fixtures.SampleProject.home.id(.english)))
        #expect(elsewhere.projectName == "Work")
    }

    @Test("Under an Upcoming day: no date")
    func upcoming() {
        let tomorrow = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar).adding(days: 1)
        let task = Self.task(.prepareSlides)
        let row = Self.row(task, context: .upcoming(tomorrow))
        #expect(row.due == nil)
        #expect(row.accessibilityLabel == task.title + ", Project: Work")
        // Another day's heading keeps the date.
        let other = Self.row(task, context: .upcoming(tomorrow.adding(days: 1)))
        #expect(other.due?.text == "Tomorrow")
    }

    @Test("Labels: at most two chips, then +n; VoiceOver reads all")
    func labels() {
        let task = Self.task(.buyMilk)
        let one = Self.row(task, project: nil, labels: ["Errands"])
        #expect(one.labelChips == ["Errands"])
        #expect(one.labelOverflow == nil)
        let four = Self.row(task, project: nil, labels: ["A", "B", "C", "D"])
        #expect(four.labelChips == ["A", "B"])
        #expect(four.labelOverflow == "+2")
        #expect(four.accessibilityLabel == "Buy milk, Labels: A, B, C, D")
        let none = Self.row(task, project: nil, labels: ["", ""])
        #expect(none.labelChips.isEmpty)
        #expect(!none.hasMetadata)
    }

    @Test("Differentiate Without Color adds P1 and P2 to the metadata line")
    func differentiateWithoutColor() {
        var task = Self.task(.buyMilk)
        let expected: [(Int, String?)] = [(1, "P1"), (2, "P2"), (3, nil), (4, nil)]
        for (priority, text) in expected {
            task.priority = priority
            #expect(Self.row(task, project: nil, differentiateWithoutColor: true).priorityText == text)
            #expect(Self.row(task, project: nil).priorityText == nil)
        }
        task.priority = 1
        #expect(Self.row(task, project: nil, differentiateWithoutColor: true).hasMetadata)
        #expect(!Self.row(task, project: nil).hasMetadata)
    }

    @Test("Priority: tint for P1 and P2, words for P1 to P3, nothing for P4")
    func priority() {
        let english = Locale(identifier: "en_US")
        let german = Locale(identifier: "de_DE")
        #expect(PriorityPresentation(priority: 1, locale: english)?.tint == .red)
        #expect(PriorityPresentation(priority: 2, locale: english)?.tint == .orange)
        #expect(PriorityPresentation(priority: 3, locale: english)?.tint == nil)
        #expect(PriorityPresentation(priority: 3, locale: english)?.accessibilityLabel == "Priority 3")
        #expect(PriorityPresentation(priority: 1, locale: german)?.accessibilityLabel == "Priorität 1")
        #expect(PriorityPresentation(priority: 2, locale: german)?.shortText == "P2")
        #expect(PriorityPresentation(priority: 4, locale: english) == nil)
        #expect(PriorityPresentation(priority: 0, locale: english) == nil)
        #expect(CompletionPresentation(isCompleted: false, priority: 1).tint == .red)
        #expect(CompletionPresentation(isCompleted: false).tint == nil)
        // A done circle is the accent colour, whatever the priority (design review L-8).
        #expect(CompletionPresentation(isCompleted: true, priority: 1).tint == nil)
        #expect(CompletionPresentation(isCompleted: true, priority: 2).tint == nil)
    }
}

/// Status text keeps 4.5:1 in light mode (issue #54) and in dark mode (audit H-1).
@Suite("Status text contrast")
struct StatusPaletteTests {
    static let white = SRGBColor(hex: 0xFFFFFF)

    @Test("Light tints reach 4.5:1 on every light background, with and without Increase Contrast")
    func lightTints() {
        for role in StatusRole.allCases {
            for increased in [false, true] {
                let tint = StatusPalette.light(role, increasedContrast: increased)
                for background in StatusPalette.lightBackgrounds {
                    let ratio = tint.contrastRatio(with: background)
                    #expect(ratio >= 4.5, "\(role) increased=\(increased) \(tint) on \(background): \(ratio)")
                }
            }
            // Increase Contrast is never weaker than standard.
            let standard = StatusPalette.light(role, increasedContrast: false)
            let increased = StatusPalette.light(role, increasedContrast: true)
            #expect(increased.contrastRatio(with: Self.white) > standard.contrastRatio(with: Self.white))
        }
    }

    /// The red family in dark mode (audit H-1): system red (#FF4245) reaches 4.5:1 only
    /// on #1C1C1E, not on the secondary and tertiary backgrounds of sheets and forms or on
    /// the Mac's #323232.
    @Test("Dark red reaches 4.5:1 on every dark background, with and without Increase Contrast")
    func darkRed() throws {
        let systemRed = SRGBColor(hex: 0xFF4245)
        #expect(systemRed.contrastRatio(with: SRGBColor(hex: 0x3A3A3C)) < 4.5, "the reason for the tint")
        for background in [0x2C2C2E, 0x3A3A3C, 0x323232].map(SRGBColor.init(hex:)) {
            #expect(StatusPalette.darkBackgrounds.contains(background), "\(background)")
        }
        for role in [StatusRole.overdue, .error] {
            for increased in [false, true] {
                let tint = try #require(StatusPalette.dark(role, increasedContrast: increased))
                for background in StatusPalette.darkBackgrounds {
                    let ratio = tint.contrastRatio(with: background)
                    #expect(ratio >= 4.5, "\(role) increased=\(increased) \(tint) on \(background): \(ratio)")
                }
            }
            // Increase Contrast is never weaker than standard.
            let standard = try #require(StatusPalette.dark(role, increasedContrast: false))
            let increased = try #require(StatusPalette.dark(role, increasedContrast: true))
            let tertiary = SRGBColor(hex: 0x3A3A3C)
            #expect(increased.contrastRatio(with: tertiary) > standard.contrastRatio(with: tertiary))
        }
    }

    /// The orange family keeps the system colour in dark mode: as iOS 26 and later and the
    /// Mac draw it, it already reaches 4.5:1 on every dark background.
    @Test("Dark mode keeps system orange, which reaches 4.5:1 already")
    func darkOrange() {
        #expect(StatusPalette.dark(.attention, increasedContrast: false) == nil)
        #expect(StatusPalette.dark(.attention, increasedContrast: true) == nil)
        for orange in [SRGBColor(hex: 0xFF9230), PriorityPalette.orangeDark] {
            for background in StatusPalette.darkBackgrounds {
                let ratio = orange.contrastRatio(with: background)
                #expect(ratio >= 4.5, "\(orange) on \(background): \(ratio)")
            }
        }
    }

    @Test("Contrast maths matches WCAG 2")
    func contrastMaths() {
        let black = SRGBColor(hex: 0x000000)
        #expect(abs(Self.white.contrastRatio(with: black) - 21) < 0.001)
        #expect(Self.white.contrastRatio(with: Self.white) == 1)
        // System orange as rendered on iOS 27 in light mode: 2.31:1 (issue #54).
        #expect(abs(SRGBColor(hex: 0xFF8D28).contrastRatio(with: Self.white) - 2.31) < 0.01)
        #expect(SRGBColor(hex: 0xB34700).description == "#B34700")
    }
}
