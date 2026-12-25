import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: Quick Add shows the projects in its menu and while `#` is typed, and only then a server
/// restore puts another owner's under the same ID, with the same values. What the user picks there still
/// means the earlier one, also once the form has heard of the restore: the private text stays in the form
/// until the user chooses again. ``LiveRestoreOpenFormTests`` has the choices made before the restore,
/// ``LiveRestoreTypedProjectTests`` a project typed by hand.
/// Synthetic data only.
@Suite("A project that Quick Add showed before a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreShownQuickAddTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written
    typealias Start = LiveRestoreShownTargetTests.Start

    static let title = "Call the notary"

    // MARK: - What the form shows

    /// Quick Add of `window`, as the app makes it. A line is read by `parseNow()` or a save, unless
    /// `parseDelay` is shorter.
    func quickAdd(
        _ window: Window, draft: QuickAddDraft? = nil, parsing: (any QuickAddParsing)? = nil,
        parseDelay: Duration = .seconds(3_600),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) -> QuickAddModel {
        let repository = window.lists.repository
        let local = LocalQuickAddParser(
            repository: repository, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        let add = QuickAddModel(
            repository: repository, projects: window.lists.projects, store: InMemoryQuickAddDraftStore(draft: draft),
            parsing: parsing ?? local, parseDelay: parseDelay, serverInterval: .zero,
            sleep: sleep, calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate })
        add.team = window.lists.team
        add.present(in: .inbox)
        return add
    }

    /// The form has heard of every restore.
    func hears(_ add: QuickAddModel, _ h: Harness) async throws {
        let mark = try await h.repository.restoreMark()
        try #require(await Account.eventually { add.restoreMark == mark })
    }

    /// Where Quick Add shows the projects.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case menu
        /// The names below the line after a `#`.
        case suggestions
        var testDescription: String { rawValue }
    }

    /// A project as the form showed it to the private text, until the user picks it.
    private struct Shown {
        let row: ProjectRow
        let suggestions: QuickAddCompletion?

        @MainActor
        init(_ place: Place, in add: QuickAddModel, _ project: ProjectID = "reno") async throws {
            add.title = title + (place == .suggestions ? " #" : "")
            await add.parseNow()
            row = try #require(add.projectOptions.first { $0.id == project })
            suggestions = place == .suggestions ? add.completion(caret: add.title.count) : nil
            try #require(place == .menu || suggestions != nil)
        }

        /// As `QuickAddView`: the tag of the menu's row, or a click on the name.
        @MainActor
        func pick(in add: QuickAddModel) throws {
            guard let suggestions else {
                add.shownProject = row.shown
                return
            }
            let item = try #require(suggestions.items.first { $0.name == row.project.name })
            #expect(add.accept(item, of: suggestions) == add.title.count)
        }
    }

    // MARK: - Where the text goes

    /// However often Add is pressed, nothing changed since `before`, the server gets nothing, and the form
    /// keeps the text and says that the project is unavailable.
    func expectKept(
        _ h: Harness, since before: Written, _ add: QuickAddModel, naming project: ProjectID = "reno",
        titled title: String = Self.title, _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        for _ in 1...2 {
            #expect(await add.save() == false, note, sourceLocation: sourceLocation)
            #expect(add.failure == .projectUnavailable, note, sourceLocation: sourceLocation)
            #expect(add.savedTitle == title, note, sourceLocation: sourceLocation)
            #expect(add.projectID == project, "Not the Inbox either", sourceLocation: sourceLocation)
            #expect(add.isPresented, note, sourceLocation: sourceLocation)
        }
        #expect(try await Written(h) == before, note, sourceLocation: sourceLocation)
        await h.repository.flush()
        #expect(h.server.sentOps.count == before.sent, note, sourceLocation: sourceLocation)
        #expect(!Lists.titlesOnServer(h).contains(title), note, sourceLocation: sourceLocation)
    }

    /// The text is one task in `project`, here and on the server.
    func expectSaved(
        _ h: Harness, _ add: QuickAddModel, into project: ProjectID? = "reno", titled title: String = Self.title,
        _ note: Comment? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        #expect(await add.save(), note, sourceLocation: sourceLocation)
        try await Account.settle(h)
        let id = try #require(add.lastSaved?.task.id, note, sourceLocation: sourceLocation)
        let task = try #require(try await h.task(id), note, sourceLocation: sourceLocation)
        #expect(task.title == title, note, sourceLocation: sourceLocation)
        #expect(task.projectID == project, note, sourceLocation: sourceLocation)
        let there = h.server.taskIDs.compactMap { h.server.entity("task", $0) }
            .filter { $0["title"] == .string(title) }
        #expect(there.count == 1, note, sourceLocation: sourceLocation)
        #expect(
            there.first?["project_id"] ?? .null == project.map { .string($0.rawValue) } ?? .null, note,
            sourceLocation: sourceLocation)
    }

    /// The user picks the project where the form shows it now.
    private func expectSavedWhenPickedAgain(
        _ h: Harness, _ place: Place, _ add: QuickAddModel, _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let shown = try await Shown(place, in: add)
        try shown.pick(in: add)
        #expect(add.failure == nil, note, sourceLocation: sourceLocation)
        #expect(add.projectName == "Reno", note, sourceLocation: sourceLocation)
        #expect(add.shownProject == shown.row.shown, note, sourceLocation: sourceLocation)
        try await expectSaved(h, add, note, sourceLocation: sourceLocation)
    }

    // MARK: - Shown before, picked after

    @Test(
        "A project shown before the restore isn't the next owner's once the form has heard of it",
        arguments: Place.allCases, Start.allCases)
    func heard(_ place: Place, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = quickAdd(window)
            let shown = try await Shown(place, in: add)
            try await start.takeOver(h)
            try await window.showsStored()
            try await hears(add, h)
            let now = try #require(add.projectOptions.first { $0.id == "reno" })
            #expect(now.project == shown.row.project, "It looks the same")
            let before = try await Written(h)

            try shown.pick(in: add)

            #expect(add.projectName == nil, "The other project is not named as the target")
            #expect(!add.isRecognised(.project), note)
            #expect(add.shownProject != now.shown, "The menu doesn't check the other project")
            try await expectKept(h, since: before, add, note)
            try await expectSavedWhenPickedAgain(h, place, add, note)
        }
    }

    /// The form and its list of projects each hear of a restore by themselves.
    @Test(
        "A project that the form still lists isn't the next owner's once the form has heard of the restore",
        arguments: Place.allCases, Start.allCases)
    func halfHeard(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = quickAdd(window)
        await window.cover()
        try await start.takeOver(h)
        try await hears(add, h)
        #expect(window.lists.projects.mark != add.restoreMark)
        let shown = try await Shown(place, in: add)
        let before = try await Written(h)

        try shown.pick(in: add)

        #expect(add.shownProject == shown.row.shown, "The menu checks what was picked")
        try await expectKept(h, since: before, add)
        try await window.uncover()
        try await expectSavedWhenPickedAgain(h, place, add)
    }

    // MARK: - After the pick

    @Test(
        "A picked project isn't the next owner's when the user types on after the restore",
        arguments: Place.allCases, Start.allCases)
    func typedOn(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = quickAdd(window)
        try await Shown(place, in: add).pick(in: add)
        #expect(add.projectName == "Reno")
        try await start.takeOver(h)
        try await window.showsStored()
        try await hears(add, h)
        let before = try await Written(h)

        add.title += " today"

        try await expectKept(h, since: before, add)
    }

    @Test(
        "A suggestion taken before the words of a project doesn't make them the next owner's",
        arguments: Start.allCases)
    func suggestedBeforeOtherWords(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = quickAdd(window)
        let line = Self.title + " #"
        add.title = line + " #Reno"
        await add.parseNow()
        #expect(add.projectName == "Reno")
        try await start.takeOver(h)
        try await window.showsStored()
        try await hears(add, h)
        let before = try await Written(h)

        let suggestions = try #require(add.completion(caret: line.count))
        let garden = try #require(suggestions.items.first { $0.name == "Garden" })
        #expect(add.accept(garden, of: suggestions) == Array(line + "Garden ").count)

        // The last words count, and the others are text.
        try await expectKept(h, since: before, add, titled: line + "Garden")
    }

    @Test(
        "A picked project isn't the next owner's right before the write",
        arguments: Place.allCases, Start.allCases)
    func beforeWrite(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let add = quickAdd(window)
        try await Shown(place, in: add).pick(in: add)
        await held.hold.arm()
        let saving = Task { await add.save() }
        try await held.hold.reached()
        try await start.takeOver(h)
        let before = try await Written(h)
        await held.hold.release()

        #expect(await saving.value == false)

        try await expectKept(h, since: before, add)
        try await window.showsStored()
        try await hears(add, h)
        try await expectSavedWhenPickedAgain(h, place, add)
    }

    #if canImport(CryptoKit)
    @Test(
        "An encrypted account isn't asked about the next owner of a project shown before the restore",
        arguments: Place.allCases, Start.allCases)
    func encrypted(_ place: Place, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let asked = Account.Asked()
        let repository = try await Account.encryptedSession(h, asked)
        let window = try await Window(repository)
        defer { window.close() }
        let add = quickAdd(window)
        let shown = try await Shown(place, in: add)
        try await start.takeOver(h, hearing: repository)
        try await window.showsStored()
        try await hears(add, h)
        let before = try await Written(h)

        try shown.pick(in: add)

        try await expectKept(h, since: before, add)
        #expect(await asked.count == 0)
        // The next owner's project is asked about by itself.
        try await Shown(place, in: add).pick(in: add)
        #expect(await add.save())
        #expect(await asked.count == 1)
    }
    #endif

    // MARK: - What still works

    @Test(
        "A project shown before the restore takes the text when it has the same owner after it",
        arguments: Place.allCases, Account.Course.allCases)
    func sameOwner(_ place: Place, _ course: Account.Course) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = quickAdd(window)
        let shown = try await Shown(place, in: add)
        await window.cover()
        try await Account.takeOver(h, course, owner: "u-first")
        try await window.uncover()
        try await hears(add, h)
        try shown.pick(in: add)
        #expect(add.shownProject == add.projectOptions.first { $0.id == "reno" }?.shown)
        try await expectSaved(h, add)
    }

    @Test("The account's own project takes the text when it is back", arguments: Place.allCases)
    func ownIsBack(_ place: Place) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = quickAdd(window)
        let shown = try await Shown(place, in: add)
        try await Start.ownAfterGap.takeOver(h)
        try await window.showsStored()
        try await Account.bringBack(h)
        try await window.showsStored()
        try await hears(add, h)
        try shown.pick(in: add)
        try await expectSaved(h, add)
    }

    @Test(
        "Another project shown before the restore takes the text, and so does the Inbox",
        arguments: Place.allCases, Start.allCases)
    func elsewhere(_ place: Place, _ start: Start) async throws {
        for project: ProjectID? in ["garden", nil] {
            let note: Comment = "\(project?.rawValue ?? "the Inbox")"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = quickAdd(window)
            let garden = try await Shown(place, in: add, "garden")
            let reno = try await Shown(place, in: add)
            try await start.takeOver(h)
            try await window.showsStored()
            try await hears(add, h)
            // First the one that is gone.
            try reno.pick(in: add)
            #expect(await add.save() == false, note)
            if project == nil {
                add.title = Self.title
                add.shownProject = nil
            } else {
                if place == .suggestions { add.title = Self.title + " #" }
                try garden.pick(in: add)
            }
            #expect(add.failure == nil, note)
            try await expectSaved(h, add, into: project, note)
        }
    }
}
