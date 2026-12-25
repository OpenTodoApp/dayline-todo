import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: a `#project` is typed by hand, and a server restore puts another owner's under the same name
/// and ID before the line is read. What the user types next to it doesn't make it the other owner's. Typing
/// the name again does. The lines are typed key by key, as the editor hands them over.
/// Synthetic data only.
@Suite("A project typed by hand before a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreTypedProjectTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Forms = LiveRestoreShownQuickAddTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written
    typealias Start = LiveRestoreShownTargetTests.Start

    private let forms = Forms()
    private static let title = Forms.title

    // MARK: - Keys

    /// Types `text` one key at a time, at the end or from `caret` on.
    static func type(_ text: String, in add: QuickAddModel, at caret: Int? = nil) {
        for (index, key) in text.enumerated() {
            var line = Array(add.title)
            line.insert(key, at: caret.map { $0 + index } ?? line.count)
            add.title = QuickAddLine.input(old: add.title, new: String(line)).line
        }
    }

    /// Deletes `count` characters at the end, one key at a time. The line is empty if it was saved by mistake.
    static func delete(_ count: Int, in add: QuickAddModel) {
        for _ in 0..<count where !add.title.isEmpty { add.title.removeLast() }
    }

    /// Deletes the line back to the `#Reno` in it and types it again, without a pause.
    static func retype(in add: QuickAddModel) throws {
        let name = try #require(add.title.range(of: "#Reno"))
        let rest = String(add.title[name.lowerBound...])
        delete(rest.count, in: add)
        type(rest, in: add)
    }

    /// `reno` gets another owner, and the window and the form have heard of it.
    private func takeOver(
        _ start: Start, _ h: Harness, _ window: Window, _ add: QuickAddModel, named names: [String: String] = [:]
    ) async throws {
        try await start.takeOver(h)
        try await Self.name(names, in: h)
        try await window.showsStored()
        try await forms.hears(add, h)
    }

    static func name(_ names: [String: String], in h: Harness) async throws {
        guard !names.isEmpty else { return }
        for (id, name) in names { h.server.write("project", id, "name", .string(name), ts: 5) }
        try await Account.settle(h)
        let stored = Dictionary(uniqueKeysWithValues: try await h.repository.currentProjects().map { ($0.id, $0.name) })
        for (id, name) in names { #expect(stored[ProjectID(id)] == name) }
    }

    // MARK: - Typed next to the name

    /// What the user does after the restore.
    enum Edit: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case after, before
        /// Another `#` in the line, which names no project.
        case number
        case lastLetter
        /// One change of the whole line, as by dictation.
        case wholeLine
        var testDescription: String { rawValue }

        /// The title that is saved then.
        @MainActor var title: String {
            switch self {
            case .after, .lastLetter: LiveRestoreTypedProjectTests.title
            case .before: "Please " + LiveRestoreTypedProjectTests.title
            case .number: LiveRestoreTypedProjectTests.title + " about #12"
            case .wholeLine: "Please call the notary about the lease"
            }
        }

        @MainActor
        func perform(in add: QuickAddModel) {
            typealias Keys = LiveRestoreTypedProjectTests
            switch self {
            case .after: Keys.type(" today", in: add)
            case .before: Keys.type("Please ", in: add, at: 0)
            case .number: Keys.type(" about #12", in: add)
            case .lastLetter:
                Keys.delete(1, in: add)
                Keys.type("o", in: add)
            case .wholeLine: add.title = "Please call the notary #Reno about the lease"
            }
        }
    }

    @Test(
        "Typing next to the name doesn't make the project the next owner's, typing the name again does",
        arguments: Edit.allCases, Start.allCases)
    func typedOn(_ edit: Edit, _ start: Start) async throws {
        // With and without a pause before the restore.
        for isRead in [false, true] {
            let note: Comment = "read before the restore: \(isRead)"
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Self.type(Self.title + " #Reno", in: add)
            if isRead { await add.parseNow() }
            #expect(add.projectID == (isRead ? "reno" : nil))
            try await takeOver(start, h, window, add)
            let before = try await Written(h)

            edit.perform(in: add)

            try await forms.expectKept(h, since: before, add, titled: edit.title, note)
            try Self.retype(in: add)
            try await forms.expectSaved(h, add, titled: edit.title, note)
        }
    }

    /// With the app's own pause. A line that was read in between has to stay in the form as well.
    @Test("The text of a user who types through the restore stays in the form", arguments: Start.allCases)
    func throughTheRestore(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window, parseDelay: .milliseconds(250))
        Self.type(Self.title + " #Reno", in: add)
        let typing = Task {
            for key in String(repeating: " or her office", count: 200) {
                Self.type(String(key), in: add)
                do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
            }
        }
        try await takeOver(start, h, window, add)
        typing.cancel()
        await typing.value
        let before = try await Written(h)
        Self.type(add.title.hasSuffix(" ") ? "too" : " too", in: add)

        let title = add.title.replacingOccurrences(of: " #Reno", with: "")
        try await forms.expectKept(h, since: before, add, titled: title)
    }

    // MARK: - Longer and unfinished names

    @Test(
        "A name of several words isn't the next owner's either",
        arguments: [
            (name: "#Paper Work", then: " today", title: ""),
            (name: "#Paper", then: " work out the plan", title: " out the plan"),
        ], Start.allCases)
    func severalWords(_ typed: (name: String, then: String, title: String), _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        try await Self.name(["reno": "Paper Work"], in: h)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type(Self.title + " " + typed.name, in: add)
        try await takeOver(start, h, window, add, named: ["reno": "Paper Work"])
        let before = try await Written(h)

        Self.type(typed.then, in: add)

        try await forms.expectKept(h, since: before, add, titled: Self.title + typed.title)
    }

    @Test("A name begun before the restore isn't the next owner's when it is finished", arguments: Start.allCases)
    func begun(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type(Self.title + " #Re", in: add)
        try await takeOver(start, h, window, add)
        let before = try await Written(h)

        Self.type("no", in: add)

        try await forms.expectKept(h, since: before, add)
    }

    /// The end of the line before the restore, and what the user makes of it.
    struct Naming: Sendable, CustomTestStringConvertible {
        var end: String
        var isRead = false
        var deleted = 0
        var typed: String
        var testDescription: String { "\(end)\(isRead ? ", read" : ""), then −\(deleted) +\(typed)" }

        static let all = [
            Naming(end: "", typed: " #Reno"),
            Naming(end: " #", typed: "Reno"),
            Naming(end: " #Rent", deleted: 4, typed: "Reno"),
            Naming(end: " #Reno", deleted: 6, typed: " #Reno"),
            // Read as another project, and as one of two.
            Naming(end: " #Rent", isRead: true, deleted: 1, typed: "o"),
            Naming(end: " #Re", isRead: true, typed: "no"),
        ]
    }

    @Test(
        "A project named only after the restore takes the text, also when the line had another name before",
        arguments: Naming.all, Start.allCases)
    func namedAfterwards(_ naming: Naming, _ start: Start) async throws {
        // Saved at once, and typed on after a pause.
        for pauses in [false, true] {
            let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
            try await Self.name(["garden": "Rent"], in: h)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let add = forms.quickAdd(window)
            Self.type(Self.title + naming.end, in: add)
            if naming.isRead { await add.parseNow() }
            #expect(add.projectID != "reno")
            try await takeOver(start, h, window, add, named: ["garden": "Rent"])

            Self.delete(naming.deleted, in: add)
            Self.type(naming.typed, in: add)
            if pauses {
                await add.parseNow()
                Self.type(" today", in: add)
            }

            try await forms.expectSaved(h, add, "typed on after a pause: \(pauses)")
        }
    }

    // MARK: - The server's reading, saves and drafts

    /// Quick Add with the server's reading, whose answers pass `answers`. The server reads `#flat` as `reno`.
    private func asking(_ h: Harness, _ window: Window, _ answers: Hold) -> QuickAddModel {
        let (calendar, now) = (Fixtures.referenceCalendar, Fixtures.referenceDate)
        let start = Self.title.utf16.count + 1
        h.server.update {
            $0.quickAddAnswer = """
                {"title":"\(Self.title)","fields":{"project_id":"reno"},"unmatched":[],"origin":null,
                 "chips":[{"kind":"project","text":"Reno","start":\(start),"end":\(start + 5)}]}
                """
        }
        return forms.quickAdd(
            window,
            parsing: LiveRevokedOpenFormTests.HeldAnswers(
                base: LocalFirstQuickAddParser(
                    local: LocalQuickAddParser(repository: window.lists.repository, calendar: calendar, now: { now }),
                    server: ServerQuickAddParser(repository: h.repository, calendar: calendar, now: { now }),
                    timeout: .seconds(60), mode: { .automatic }),
                hold: answers))
    }

    @Test(
        "A name that only the server reads isn't the next owner's when the answer is late",
        arguments: [false, true], Start.allCases)
    func lateAnswer(_ typesOn: Bool, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let answers = Hold()
        let add = asking(h, window, answers)
        Self.type(Self.title + " #flat", in: add)
        await answers.arm()
        let reading = Task { await add.parseNow() }
        try await answers.reached()
        try await takeOver(start, h, window, add)
        let before = try await Written(h)

        if typesOn { Self.type(" today", in: add) }
        await answers.release()
        await reading.value

        // Nothing tells which project the server meant by the name before the restore, not even that it was this one.
        let untold = QuickAddModel.untoldProject
        #expect(add.projectID == (typesOn ? nil : untold), "The answer is about the line it was asked for")
        if typesOn { await add.parseNow() }
        let asked = h.server.state.withLock { $0.quickAddParses.count }
        #expect(asked == (typesOn ? 2 : 1))
        try await forms.expectKept(h, since: before, add, naming: untold)
        #expect(h.server.state.withLock { $0.quickAddParses.count } == asked, "A save asks nobody")
    }

    @Test("A save before the server's answer keeps the text in the form, and so does the answer")
    func savedBeforeAnswer() async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let answers = Hold()
        let add = asking(h, window, answers)
        Self.type(Self.title + " #Reno", in: add)
        await answers.arm()
        let reading = Task { await add.parseNow() }
        try await answers.reached()
        try await takeOver(.memberFirstAnswer, h, window, add)
        let before = try await Written(h)

        Self.type(" today", in: add)
        try await forms.expectKept(h, since: before, add)
        await answers.release()
        await reading.value

        try await forms.expectKept(h, since: before, add)
        #expect(h.server.state.withLock { $0.quickAddParses.count } == 1)
    }

    @Test("What was typed on during a save isn't the next owner's", arguments: Start.allCases)
    func typedDuringSave(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let held = HeldStore(h.store)
        let window = try await Window(Lists.session(h, held))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type("Buy stamps", in: add)
        await held.hold.arm()
        let saving = Task { await add.save() }
        try await held.hold.reached()
        Self.type(" " + Self.title + " #Reno ", in: add)
        try await takeOver(start, h, window, add)
        await held.hold.release()
        #expect(await saving.value)
        #expect(add.title == Self.title + " #Reno")
        try await Account.settle(h)
        add.present(in: .inbox)
        let before = try await Written(h)

        try await forms.expectKept(h, since: before, add)
    }

    @Test("A line pasted after a save has nothing of the saved line", arguments: Start.allCases)
    func pastedAfterSave(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type("Buy stamps #Reno", in: add)
        #expect(await add.save())
        try await Account.settle(h)
        try await takeOver(start, h, window, add)
        add.present(in: .inbox)

        add.title = Self.title + " #Reno"

        try await forms.expectSaved(h, add)
    }

    @Test("A stored line that was never read isn't the next owner's after a relaunch", arguments: Start.allCases)
    func relaunched(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let earlier = forms.quickAdd(window)
        Self.type(Self.title + " #Reno", in: earlier)
        let draft = try JSONDecoder().decode(QuickAddDraft.self, from: JSONEncoder().encode(earlier.draft))
        earlier.invalidate()
        let add = forms.quickAdd(window, draft: draft)
        try await takeOver(start, h, window, add)
        let before = try await Written(h)

        Self.type(" today", in: add)

        try await forms.expectKept(h, since: before, add)
    }

    // MARK: - What still works

    @Test(
        "The same owner's project takes the text of a line typed on after the restore",
        arguments: Account.Course.allCases)
    func sameOwner(_ course: Account.Course) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type(Self.title + " #Reno", in: add)
        await window.cover()
        try await Account.takeOver(h, course, owner: "u-first")
        try await window.uncover()
        try await forms.hears(add, h)
        Self.type(" today", in: add)
        try await forms.expectSaved(h, add)
    }

    @Test("The account's own project takes the text when it is back")
    func ownIsBack() async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: "u-me")
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type(Self.title + " #Reno", in: add)
        try await takeOver(.ownAfterGap, h, window, add)
        Self.type(" to", in: add)
        try await Account.bringBack(h)
        try await window.showsStored()
        try await forms.hears(add, h)
        Self.type("day", in: add)
        try await forms.expectSaved(h, add)
    }

    @Test("Another project takes the text of a line typed on after the restore", arguments: Start.allCases)
    func otherProject(_ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let add = forms.quickAdd(window)
        Self.type(Self.title + " #Garden", in: add)
        try await takeOver(start, h, window, add)
        Self.type(" today", in: add)
        try await forms.expectSaved(h, add, into: "garden")
    }
}
