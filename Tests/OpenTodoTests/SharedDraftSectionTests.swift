#if os(iOS)
import OpenTodoExtensionBridge
import OpenTodoModel
import PDFKit
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo
@testable import OpenTodoFeatures

/// The shares and widget changes that wait in Settings › Account & Server (issues #60 and #81), as
/// the section draws them in real windows. Invented data in memory only: no intake is open, so
/// nothing can be stored or deleted, and every attempt fails like one of a locked account.
@Suite("Waiting shares in Settings", .serialized)
@MainActor
struct SharedDraftSectionTests {
    private nonisolated static let phone = CGSize(width: 390, height: 844)
    /// iPhone SE, the narrowest current iPhone, and half of an iPad.
    private nonisolated static let widths: [CGFloat] = [375, 390, 507]
    private nonisolated static let title = "Read the article about balcony gardens in northern cities"
    private nonisolated static let notes = "https://example.com/balcony-gardens\nAsk Robin about the seeds for spring."

    private var review: ShareReview { AppExtensionLink.shared.shareReview }

    @Test(
        "An ordinary title and note show whole, also at the largest text size", arguments: widths,
        [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge])
    func showsWhole(width: CGFloat, textSize: UIContentSizeCategory) async throws {
        show([Self.share()])
        // Tall enough for the list to build every row.
        let window = try ReviewWindow(size: CGSize(width: width, height: 2600), textSize: textSize)
        defer { close(window) }

        try await window.wait("The fields never settled") {
            window.fields.map(\.text) == [Self.title, Self.notes]
                // The size of the text is rounded up to whole points.
                && window.fields.allSatisfy { $0.bounds.height > 0 && $0.contentSize.height < $0.bounds.height + 1 }
        }
        for field in window.fields {
            let frame = field.convert(field.bounds, to: window.window)
            #expect(frame.minX >= 0 && frame.maxX <= width, "A field reaches past the side: \(frame)")
        }
        let list = try #require(window.list)
        #expect(list.contentSize.width <= width + 0.5, "The list scrolls sideways")
        #expect(window.buttons.count == 2)
        for button in window.buttons {
            let frame = button.convert(button.bounds, to: window.window)
            #expect(frame.minX >= 0 && frame.maxX <= width, "A button reaches past the side: \(frame)")
        }
    }

    @Test("A very long note leaves room to scroll past it at the largest text size")
    func longNote() async throws {
        show([Self.share(notes: String(repeating: "Water the balcony plants. ", count: 400))])
        let window = try ReviewWindow(size: Self.phone, textSize: .accessibilityExtraExtraExtraLarge)
        defer { close(window) }
        let list = try await window.settledList()

        list.contentOffset.y = list.contentSize.height / 2
        try await window.wait("The note never showed") { window.fields.contains { $0.contentSize.height > 5000 } }
        let note = try #require(window.fields.max { $0.contentSize.height < $1.contentSize.height })
        #expect(note.bounds.height < Self.phone.height * 0.75, "The note takes \(note.bounds.height) points")
    }

    @Test("The lock takes the text, the question and the widget changes out of every window")
    func locking() async throws {
        show(
            [Self.share(due: .allDay(year: 2026, month: 3, day: 13)), Self.share("Another task")],
            changes: [Self.change("Buy seeds")])
        let first = try ReviewWindow(size: Self.phone)
        let second = try ReviewWindow(size: Self.phone)
        defer { close(first, second) }
        for window in [first, second] {
            try await window.wait("The share never showed") {
                window.visibleText.contains(Self.title) && window.buttons.count == 3
            }
        }
        // Typed in one window, shown in both, and only in memory.
        let field = try #require(first.fields.first)
        #expect(field.becomeFirstResponder())
        field.insertText(" tomorrow")
        try await second.wait("The other window shows the old title") {
            second.visibleText.contains(Self.title + " tomorrow")
        }
        try second.tap(1)
        try await second.wait("Discard… asks nothing") { second.question != nil }
        #expect(second.question?.message?.contains(Self.title) != true)

        review.show(nil)

        for window in [first, second] {
            try await window.wait("Something of the locked account stays") {
                window.visibleText.isEmpty && window.buttons.isEmpty && window.question == nil && window.rowCount == 0
            }
        }
        #expect(!field.isFirstResponder)
    }

    @Test("The question goes with its share and never asks about the next one")
    func nextShare() async throws {
        show([Self.share()])
        let window = try ReviewWindow(size: Self.phone)
        defer { close(window) }
        try await window.wait("The share never showed") { window.buttons.count == 2 }
        try window.tap(1)
        try await window.wait("Discard… asks nothing") { window.question != nil }

        // Added in another window meanwhile.
        show([Self.share("Another task", notes: nil)])

        try await window.wait("The question about the first share stays") {
            window.question == nil && window.visibleText.contains("Another task")
        }
        #expect(!window.visibleText.contains(Self.title))
        #expect(review.editor?.saving == false)
    }

    @Test("Save waits for a destination, and a refused save keeps the text")
    func destination() async throws {
        let share = Self.share()
        let garden = Workspace(id: "garden", name: "Garden")
        let work = Workspace(id: "work", name: "Work")
        show([share], workspaces: [garden, work])
        let window = try ReviewWindow(size: Self.phone)
        defer { close(window) }
        let editor = try #require(review.editor)
        try await window.wait("Save doesn't wait for a destination") { window.buttons.map(\.isOn) == [false, true] }

        editor.place = ExtensionCommand.Destination(workspaceID: work.id)
        try await window.wait("Save stays off") { window.buttons.map(\.isOn) == [true, true] }
        try window.tap(0)
        try await window.wait("The refused save isn't reported") {
            editor.earlierResult == .kept && !editor.saving && window.showsFooter
        }
        #expect(!editor.failed)
        #expect(window.visibleText.contains(Self.title))

        // The picked workspace goes too: nothing else is picked for the user.
        show([share], workspaces: [garden])
        try await window.wait("Save goes on without a destination") { window.buttons.map(\.isOn) == [false, true] }
        #expect(review.editor === editor)
        #expect(editor.place == nil)
    }

    // MARK: Why it still waits

    /// How each refusal begins, in English and German.
    private nonisolated static let messages: [(EarlierShareResult, String, String)] = [
        (.kept, "Couldn’t add the task.", "Die Aufgabe konnte nicht übernommen werden."),
        (
            .changesNotSaved, "This task was already added, so your changes weren’t saved.",
            "Diese Aufgabe wurde bereits übernommen, deshalb wurden deine Änderungen nicht gesichert."
        ),
        (
            .deletedSince, "This task was already added and has since been deleted.",
            "Diese Aufgabe wurde bereits übernommen und seitdem gelöscht."
        ),
    ]

    @Test("Every refusal has its own message, and a share that was added has none")
    func messages() throws {
        func text(_ editor: ShareReview.Editor, _ language: String) throws -> String {
            var message = try #require(editor.saveFailure)
            message.locale = Locale(identifier: language)
            return String(localized: message)
        }
        defer { review.show(nil) }
        show([Self.share()])
        let earlier = try #require(review.editor)
        #expect(earlier.saveFailure == nil)
        for (result, english, german) in Self.messages {
            earlier.earlierResult = result
            #expect(try text(earlier, "en").hasPrefix(english))
            #expect(try text(earlier, "de").hasPrefix(german))
        }
        for result in [EarlierShareResult.added, .alreadyAdded] {
            earlier.earlierResult = result
            #expect(earlier.saveFailure == nil)
        }

        review.show(Self.share())
        let ordinary = try #require(review.editor)
        #expect(!ordinary.isEarlier && ordinary.saveFailure == nil)
        ordinary.failed = true
        #expect(try text(ordinary, "en").hasPrefix("Couldn’t update the waiting task."))
        #expect(try text(ordinary, "de").hasPrefix("Die wartende Aufgabe konnte nicht aktualisiert werden."))
    }

    @Test(
        "A share that was added before says so in every window and keeps the edit until it is discarded",
        arguments: [EarlierShareResult.changesNotSaved, .deletedSince])
    func addedBefore(result: EarlierShareResult) async throws {
        let share = Self.share()
        show([share])
        let first = try ReviewWindow(size: Self.phone)
        let second = try ReviewWindow(size: Self.phone)
        defer { close(first, second) }
        for window in [first, second] {
            try await window.wait("The share never showed") { window.buttons.count == 2 }
            #expect(!window.showsFooter)
        }
        let editor = try #require(review.editor)
        editor.title = "Another title"
        editor.earlierResult = result
        for window in [first, second] {
            try await window.wait("The message never showed") {
                window.showsFooter && window.visibleText.contains("Another title")
            }
        }

        // Neither a refresh nor the intake takes it away.
        show([share])
        #expect(!review.letGo(of: share))
        #expect(review.editor === editor && editor.earlierResult == result && editor.title == "Another title")
        try first.tap(1)
        try await first.wait("Discard… asks nothing") { first.question != nil }
        let onlyTheCopy = String(
            localized: "Only this waiting copy is deleted. Your tasks stay as they are.", table: "Settings")
        #expect(first.question?.message == onlyTheCopy)
        // Nothing was decided in these windows.
        #expect(first.announcements.isEmpty && second.announcements.isEmpty)

        review.show(nil)
        for window in [first, second] {
            try await window.wait("Something of the locked account stays") {
                window.visibleText.isEmpty && window.question == nil && !window.showsFooter
            }
        }
    }

    @Test("Each refused save is announced once, only in its own window, with the text below the share")
    func announcesOnce() async throws {
        show([Self.share()])
        let first = try ReviewWindow(size: Self.phone)
        let second = try ReviewWindow(size: Self.phone)
        defer { close(first, second) }
        for window in [first, second] {
            try await window.wait("The share never showed") { window.buttons.count == 2 }
        }
        let editor = try #require(review.editor)

        for attempt in 1...2 {
            try first.tap(0)
            try await first.wait("The refused save isn't announced") {
                !editor.saving && first.announcements.count == attempt
            }
            try await second.wait("The other window doesn't show why") { second.showsFooter }
            #expect(first.showsFooter)
        }
        let message = String(localized: try #require(editor.saveFailure))
        #expect(first.announcements == [message, message])
        #expect(second.announcements.isEmpty)
        #expect(!message.contains(Self.title) && !message.contains(Self.notes))
    }

    @Test("A refused save of an ordinary share is announced with its own message")
    func announcesOrdinary() async throws {
        review.show(Self.share())
        let window = try ReviewWindow(size: Self.phone)
        defer { close(window) }
        // Copy Text, then Save.
        try await window.wait("The share never showed") { window.buttons.count == 2 }
        let editor = try #require(review.editor)

        try window.tap(1)
        try await window.wait("The refused save isn't announced") { !window.announcements.isEmpty }
        #expect(editor.failed && !editor.saving && editor.earlierResult == nil)
        #expect(window.announcements == [String(localized: try #require(editor.saveFailure))])
        #expect(window.visibleText == [Self.title, Self.notes])
    }

    enum Interruption: CaseIterable { case locked, lockedAndUnlocked, nextShare }

    @Test("Nothing is announced once the share is off the screen", arguments: Interruption.allCases)
    func staysSilent(after interruption: Interruption) async throws {
        let share = Self.share()
        show([share])
        let window = try ReviewWindow(size: Self.phone)
        defer { close(window) }
        try await window.wait("The share never showed") { window.buttons.count == 2 }
        let editor = try #require(review.editor)

        try window.tap(0)
        #expect(editor.saving)
        // Before the attempt comes back.
        switch interruption {
        case .locked: review.show(nil)
        case .lockedAndUnlocked:
            review.show(nil)
            show([share])
        case .nextShare: show([Self.share("Another task", notes: nil)])
        }

        try await window.wait("The attempt never ended") { !editor.saving }
        #expect(editor.earlierResult == .kept)
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.announcements.isEmpty)
        #expect(!window.showsFooter)
    }

    // MARK: Tasks from Siri and Shortcuts

    /// "Shared" as each language wrote it here. A task from Siri waits in the same queue.
    private nonisolated static let sharedWords = [
        "ar": "المشترك", "de": "geteilt", "en": "shared", "es": "compartid", "fr": "partagé", "hi": "शेयर",
        "it": "condivis", "ja": "共有", "ko": "공유", "nl": "gedeeld", "pl": "wspóln", "pt-BR": "compartilhad",
        "ru": "общ", "tr": "paylaşıl", "zh-Hans": "共享", "zh-Hant": "共享",
    ]

    @Test("No text about a waiting task calls it shared, in any language", arguments: sharedWords.keys.sorted())
    func namesNoSource(language: String) throws {
        let shared = try #require(Self.sharedWords[language])
        defer { review.show(nil) }
        review.show(Self.share())
        let ordinary = try #require(review.editor)
        ordinary.failed = true
        let texts: [LocalizedStringResource] = [
            LocalizedStringResource("Review Waiting Task", table: "Settings"),
            LocalizedStringResource("Tasks waiting", table: "Settings"),
            LocalizedStringResource("Discard this waiting task?", table: "Settings"),
            LocalizedStringResource(
                "This task is waiting on this device. Edit it to fit before saving.", table: "Settings"),
            LocalizedStringResource(
                "Saved before this account was encrypted. Add it to your tasks or discard it.", table: "Settings"),
            try #require(ordinary.saveFailure),
        ]
        for var text in texts {
            text.locale = Locale(identifier: language)
            let shown = String(localized: text)
            // A key that is missing from the catalog comes back as it is.
            #expect(language == "en" || shown != text.key, "Not translated: \(text.key)")
            #expect(!shown.localizedCaseInsensitiveContains(shared), "\(shown)")
        }
    }

    @Test("With a task from Siri and a share, the section speaks only of waiting tasks", arguments: ["en", "de"])
    func mixedSources(language: String) throws {
        defer { review.show(nil) }
        // What Siri leaves looks like a share. Only the due date is more.
        show([Self.share(due: .allDay(year: 2026, month: 3, day: 13)), Self.share("Another task")])
        let text = try drawnText(language)
        let shared = try #require(Self.sharedWords[language])
        #expect(text.contains(language == "en" ? "Review Waiting Task" : "Wartende Aufgabe prüfen"), "\(text)")
        #expect(text.contains(language == "en" ? "Tasks waiting" : "Wartende Aufgaben"), "\(text)")
        #expect(!text.localizedCaseInsensitiveContains(shared), "\(text)")
    }

    struct DueCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let due: Due
        let english: String
        let german: String
    }

    /// Thursday, 12 March 2026, 10:00 in Berlin.
    private nonisolated static let now = Date(timeIntervalSince1970: 1_773_306_000)
    private nonisolated static let dues = [
        DueCase(
            testDescription: "all day", due: .allDay(year: 2026, month: 3, day: 13), english: "Tomorrow",
            german: "Morgen"),
        DueCase(
            testDescription: "with a time",
            due: .floating(CalendarDay(year: 2026, month: 3, day: 14), hour: 9, minute: 30),
            english: "Saturday, 09:30", german: "Samstag, 09:30"),
        // On the evening before in Berlin.
        DueCase(
            testDescription: "in another time zone",
            due: Due(
                date: CalendarDay(year: 2026, month: 3, day: 13), time: WallTime(hour: 6),
                timeZoneIdentifier: "Asia/Tokyo"),
            english: "Today, 22:00 · 06:00 in Tokyo", german: "Heute, 22:00 · 06:00 in Tokio"),
        // The day and the time that are saved, not "Overdue for 3 days".
        DueCase(
            testDescription: "past", due: .floating(CalendarDay(year: 2026, month: 3, day: 9), hour: 18),
            english: "Mon 9 Mar, 18:00", german: "Mo. 9. März, 18:00"),
    ]

    @Test("The due date shows with its time and time zone, and only for a task that has one", arguments: dues)
    func showsDue(_ due: DueCase) throws {
        defer { review.show(nil) }
        for isEarlier in [true, false] {
            func texts(_ share: ExtensionCommand) throws -> (english: String, german: String) {
                if isEarlier { show([share]) } else { review.show(share) }
                return (try drawnText("en_GB"), try drawnText("de_DE"))
            }
            let with = try texts(Self.share(due: due.due))
            #expect(with.english.contains("Due Date") && with.english.contains(due.english), "\(with.english)")
            #expect(with.german.contains("Fälligkeitsdatum") && with.german.contains(due.german), "\(with.german)")
            let without = try texts(Self.share())
            #expect(!without.english.contains("Due Date") && !without.english.contains(due.english))
            #expect(!without.german.contains("Fälligkeitsdatum") && !without.german.contains(due.german))
        }
    }

    /// The text the section draws, read from a PDF of it. The two fields are UIKit's and not in it.
    private func drawnText(_ language: String) throws -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let renderer = ImageRenderer(
            content: VStack { SharedDraftSection() }
                .frame(width: 800)
                .environment(\.fixedNow, Self.now)
                .environment(\.calendar, calendar)
                .environment(\.locale, Locale(identifier: language)))
        let data = NSMutableData()
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data),
                let pdf = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        return try #require(PDFDocument(data: data as Data)?.string)
    }

    // MARK: Data

    private static func share(
        _ title: String = title, notes: String? = notes, due: Due? = nil
    ) -> ExtensionCommand {
        ExtensionCommand(
            accountID: "invented",
            action: .create(taskID: TaskID(rawValue: UUID().uuidString), title: title, notes: notes),
            issuedAt: Date(timeIntervalSince1970: 1_772_000_000), source: .share, due: due)
    }

    private static func change(_ title: String) -> EarlierWidgetChange {
        EarlierWidgetChange(
            command: ExtensionCommand(
                accountID: "invented", action: .complete(TaskID(rawValue: "seeds")),
                issuedAt: Date(timeIntervalSince1970: 1_772_000_000), source: .widget),
            task: .open(title: title))
    }

    private func show(
        _ shares: [ExtensionCommand], workspaces: [Workspace]? = nil, changes: [EarlierWidgetChange] = []
    ) {
        var saves = EarlierSaves()
        saves.shares = shares
        saves.workspaces = workspaces
        saves.widgetChanges = changes
        review.show(nil, sealedReport: ExtensionIntakeReport(), earlier: saves)
    }

    private func close(_ windows: ReviewWindow...) {
        review.show(nil)
        for window in windows { window.close() }
    }
}

/// The section in a form, as the page Account & Server shows it.
@MainActor
private final class ReviewWindow {
    let window: UIWindow
    /// What this window gave VoiceOver to say about a refusal.
    private(set) var announcements: [String] = []

    init(size: CGSize, textSize: UIContentSizeCategory = .large) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.preferredContentSizeCategory = textSize
        window.traitOverrides.horizontalSizeClass = .compact
        window.rootViewController = UIHostingController(
            rootView: Form {
                SharedDraftSection(announce: { [weak self] in self?.announcements.append($0) })
            }
            .buttonStyle(ReviewButtonStyle()))
        window.makeKeyAndVisible()
    }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
    }

    var list: UICollectionView? { visible(UICollectionView.self).first }
    /// The title, then the notes. A cell the list keeps for later is hidden and doesn't count.
    var fields: [UITextView] { visible(UITextView.self) }
    var visibleText: [String] { fields.map(\.text) }
    /// Save and Discard… of the share, then Discard… of the widget changes.
    var buttons: [ReviewButtonMarker] { visible(ReviewButtonMarker.self) }
    var rowCount: Int { list.map { list in (0..<list.numberOfSections).map(list.numberOfItems).reduce(0, +) } ?? 0 }
    /// Whether there is text below the share: a refusal is the only one it has.
    var showsFooter: Bool {
        list?.visibleSupplementaryViews(ofKind: UICollectionView.elementKindSectionFooter)
            .contains { !$0.isHidden && $0.bounds.height > 1 } ?? false
    }
    var question: UIAlertController? { window.rootViewController?.presentedViewController as? UIAlertController }

    func tap(_ index: Int) throws {
        try #require(buttons.indices.contains(index), "There is no button \(index)")
        buttons[index].trigger()
    }

    func settledList() async throws -> UICollectionView {
        try await wait("The list is empty") { (list?.contentSize.height ?? 0) > 0 }
        return try #require(list)
    }

    func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        Issue.record(problem)
        throw CancellationError()
    }

    /// From top to bottom.
    private func visible<Kind: UIView>(_ kind: Kind.Type) -> [Kind] {
        func search(_ view: UIView) -> [Kind] {
            guard !view.isHidden, view.alpha > 0 else { return [] }
            if let match = view as? Kind { return [match] }
            return view.subviews.flatMap(search)
        }
        guard let root = window.rootViewController?.view else { return [] }
        return search(root).sorted { $0.convert($0.bounds, to: window).minY < $1.convert($1.bounds, to: window).minY }
    }
}

@MainActor
private final class ReviewButtonMarker: UIView {
    var isOn = false
    var trigger: () -> Void = {}
}

/// Exposes a button's place, its action and whether it is on, without private API.
private struct ReviewButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(configuration)
            .buttonStyle(.automatic)
            .background(Marker(configuration: configuration).allowsHitTesting(false))
    }

    private struct Marker: UIViewRepresentable {
        let configuration: PrimitiveButtonStyleConfiguration

        func makeUIView(context: Context) -> ReviewButtonMarker { ReviewButtonMarker() }

        func updateUIView(_ uiView: ReviewButtonMarker, context: Context) {
            uiView.isOn = context.environment.isEnabled
            uiView.trigger = { configuration.trigger() }
        }
    }
}
#endif
