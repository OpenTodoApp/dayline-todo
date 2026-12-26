import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoFeatures
@testable import OpenTodoRepository

/// Issue #81: Move to Project is open on iPhone or iPad while a server restore puts another owner's project
/// under the ID of the user's, with the same values. The sheet follows the window's projects, so its row for
/// the project became the next owner's, and a tap put private tasks into that project. What is chosen in the
/// sheet means the project from when it was opened now. Opened again, it moves the tasks once.
/// ``LiveRestoreShownTargetTests`` has the same for a menu, which keeps what it showed. Synthetic data only.
@Suite("Move to Project that is open during a server restore", .serialized, .timeLimit(.minutes(5)))
@MainActor
struct LiveRestoreOpenMoveSheetTests {
    typealias Account = LiveRestoreOpenDetailTests
    typealias Lists = LiveRestoreListMoveTests
    typealias Namesakes = LiveRestoreNamesakeTests
    typealias Start = LiveRestoreShownTargetTests.Start
    typealias Window = LiveRestoreListMoveTests.Window
    typealias Written = LiveRestoreOpenDetailTests.Written

    private let moves = LiveRestoreListMoveTests()

    // MARK: - The sheet

    /// Where the app opens the sheet.
    enum Access: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// The swipe action of a row.
        case row
        /// Select mode.
        case selection
        /// The Task menu for the open task (⇧⌘M).
        case openTask
        var testDescription: String { rawValue }
        var way: Lists.Way { self == .selection ? .selection : .list }
    }

    /// The sheet as the app presents it: with the projects from when it was opened, and otherwise with what
    /// the window has now.
    private struct Sheet {
        let access: Access
        let window: Window
        let tasks: [TaskItem]
        let shown: ShownProjects
        let detail: TaskDetailModel?
        private let run: Task<Void, Never>?

        @MainActor
        init(_ access: Access, in window: Window) async throws {
            self.access = access
            self.window = window
            tasks = window.lists.inbox.tasks.filter { access.way.tasks.contains($0.id) }
            try #require(tasks.count == access.way.tasks.count)
            let detail = access == .openTask ? window.lists.detailModel("milk") : nil
            self.detail = detail
            run = detail.map { detail in Task { await detail.run() } }
            if let detail { try #require(await Account.eventually { detail.phase == .loaded }) }
            shown = (detail?.projects ?? window.lists.projects).shownNow
        }

        /// The rows of the sheet. Every task is in the Inbox.
        @MainActor
        var options: [TaskRowProjectOption] {
            window.lists.moveOptions(current: SharedValue(nil), in: shown)
        }

        @MainActor
        func offers(_ project: ProjectID) -> Bool { options.contains { $0.projectID == project } }

        /// A tap on the row that the sheet has for `project` now.
        @MainActor
        func choose(_ project: ProjectID = "reno") async throws {
            let option = try #require(options.first { $0.projectID == project })
            switch access {
            case .row: _ = await window.lists.move(tasks[0], to: option.target)
            case .selection: _ = await window.lists.moveAll(tasks, to: option.target)
            case .openTask: await detail?.move(to: option.target)
            }
        }

        /// The open task knows of the restore as well.
        @MainActor
        func hearsOfRestore(_ h: Harness) async throws {
            guard let detail else { return }
            let mark = try await h.repository.restoreMark()
            try #require(await Account.eventually { detail.shownTask.mark == mark })
        }

        func close() { run?.cancel() }
    }

    /// The user opens the sheet again and chooses the project where it is now.
    private func expectMovesWhenOpenedAgain(
        _ h: Harness, _ access: Access, _ window: Window, into project: ProjectID = "reno", _ note: Comment? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        try await sheet.hearsOfRestore(h)
        try await sheet.choose(project)
        try await moves.expectMoved(h, access.way, window, into: project, note, sourceLocation: sourceLocation)
    }

    // MARK: - Another owner's by the time of the tap

    @Test(
        "A tap in the open sheet doesn't move private tasks to the next owner of the project",
        arguments: Access.allCases, Start.allCases)
    func open(_ access: Access, _ start: Start) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: start.owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let sheet = try await Sheet(access, in: window)
            defer { sheet.close() }
            let rows = sheet.options
            let earlier = try #require(rows.first { $0.projectID == "reno" }?.target)
            try await start.takeOver(h)
            try await window.showsStored()
            try await sheet.hearsOfRestore(h)
            // The window has the next owner's project by now, and the sheet the same rows as before.
            #expect(window.lists.moveTargets.first { $0.id == "reno" }?.shown != earlier, note)
            #expect(sheet.options == rows, note)
            let before = try await Written(h)

            try await sheet.choose()

            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenOpenedAgain(h, access, window, note)
        }
    }

    /// The window lists the projects without it in between, so it doesn't know the next owner's from the
    /// earlier one by itself.
    @Test(
        "A project that left the open sheet and came back isn't the next owner's there",
        arguments: Access.allCases, ["u-first", "u-me"])
    func goneAndBack(_ access: Access, owner: String) async throws {
        for kind in StoreKind.allCases {
            let note: Comment = "\(kind)"
            let h = try await Lists.makeAccount(kind, owner: owner)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let sheet = try await Sheet(access, in: window)
            defer { sheet.close() }
            try await loseReno(h, owner: owner)
            try await window.showsStored()
            #expect(!sheet.offers("reno") && sheet.offers("garden"), note)
            try await Account.list(h, owner: "u-other")
            try await window.showsStored()
            try await sheet.hearsOfRestore(h)
            let before = try await Written(h)

            try await sheet.choose()

            try await moves.expectNotMoved(h, since: before, window, note)
            try await expectMovesWhenOpenedAgain(h, access, window, note)
        }
    }

    /// The user knows the project, and it isn't in the sheet. A row that comes up there looks like it.
    @Test(
        "A sheet that was opened while the project was gone doesn't offer the next owner's",
        arguments: Access.allCases, ["u-first", "u-me"])
    func openedWhileGone(_ access: Access, owner: String) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        try await loseReno(h, owner: owner)
        try await window.showsStored()
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        try await Account.list(h, owner: "u-other")
        try await window.showsStored()
        try #require(window.lists.moveTargets.contains { $0.id == "reno" })
        #expect(!sheet.offers("reno") && sheet.offers("garden"))
        try await expectMovesWhenOpenedAgain(h, access, window)
    }

    @Test(
        "The open sheet doesn't offer another owner's project that has the name of the earlier one",
        arguments: Access.allCases, Start.allCases)
    func namesake(_ access: Access, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        try await Namesakes.restore(h, start)
        try await window.showsStored()
        try #require(window.lists.moveTargets.contains { $0.id == Namesakes.namesake })
        #expect(sheet.options.map(\.projectID) == [nil, "garden"])
        try await expectMovesWhenOpenedAgain(h, access, window, into: Namesakes.namesake)
    }

    // MARK: - Between the tap and the write

    /// When the window hears of the restore.
    enum Hearing: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case never, beforeTheWrite
        var testDescription: String { rawValue }
    }

    @Test(
        "A tap in the sheet doesn't move private tasks to an owner who gets the project before the write",
        arguments: Access.allCases, Start.allCases)
    func beforeWrite(_ access: Access, _ start: Start) async throws {
        for hearing in Hearing.allCases {
            // Before the repository looks whether the move crosses sharing scopes, and before it writes.
            for decisions in 0...1 {
                let note: Comment = "\(hearing), \(decisions)"
                let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
                let held = HeldStore(h.store)
                let window = try await Window(Lists.session(h, held))
                defer { window.close() }
                let sheet = try await Sheet(access, in: window)
                defer { sheet.close() }
                if hearing == .never { await window.cover() }
                await held.hold.arm(skipping: decisions)
                let moving = Task { try await sheet.choose() }
                try await held.hold.reached()
                try await start.takeOver(h)
                if hearing == .beforeTheWrite { try await window.showsStored() }
                let before = try await Written(h)
                await held.hold.release()
                try await moving.value
                try await moves.expectNotMoved(h, since: before, window, note)
                if hearing == .never { try await window.uncover() }
                try await expectMovesWhenOpenedAgain(h, access, window, note)
            }
        }
    }

    /// The restore is on the device before the tap, and the sheet still shows the earlier projects.
    @Test(
        "A tap in a sheet whose window hasn't heard of the restore moves nothing",
        arguments: Access.allCases, Start.allCases)
    func unheard(_ access: Access, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        await window.cover()
        try await start.takeOver(h)
        let before = try await Written(h)

        try await sheet.choose()

        try await moves.expectNotMoved(h, since: before, window)
        // The same sheet once the window has caught up, and then a new one.
        try await window.uncover()
        try await sheet.hearsOfRestore(h)
        try await sheet.choose()
        try await moves.expectNotMoved(h, since: before, window)
        try await expectMovesWhenOpenedAgain(h, access, window)
    }

    // MARK: - What still works

    @Test(
        "A tap in the open sheet moves the tasks when the project has the same owner after the restore",
        arguments: Access.allCases, Account.Course.allCases)
    func sameOwner(_ access: Access, _ course: Account.Course) async throws {
        let h = try await Lists.makeAccount(.sqlite)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        try await Account.takeOver(h, course, owner: "u-first")
        try await window.showsStored()
        try await sheet.hearsOfRestore(h)
        try await sheet.choose()
        try await moves.expectMoved(h, access.way, window)
    }

    @Test(
        "Another project in the open sheet takes the tasks after a restore",
        arguments: Access.allCases, Start.allCases)
    func elsewhere(_ access: Access, _ start: Start) async throws {
        let h = try await Lists.makeAccount(.sqlite, owner: start.owner)
        let window = try await Window(Lists.session(h))
        defer { window.close() }
        let sheet = try await Sheet(access, in: window)
        defer { sheet.close() }
        try await start.takeOver(h)
        try await window.showsStored()
        try await sheet.hearsOfRestore(h)
        try await sheet.choose("garden")
        try await moves.expectMoved(h, access.way, window, into: "garden")
    }

    @Test("Without a restore the open sheet follows the projects and moves the tasks", arguments: Access.allCases)
    func withoutRestore(_ access: Access) async throws {
        for project in ["reno", "attic"] as [ProjectID] {
            let note: Comment = "\(project)"
            let h = try await Lists.makeAccount(.sqlite)
            let window = try await Window(Lists.session(h))
            defer { window.close() }
            let sheet = try await Sheet(access, in: window)
            defer { sheet.close() }
            h.server.write("project", "garden", "name", .string("Allotment"), ts: 3)
            h.server.write("project", "attic", "name", .string("Attic"), ts: 3)
            h.server.write("project", "attic", "position", .number(3), ts: 3)
            try await Account.settle(h)
            try await window.showsStored()
            #expect(Set(sheet.options.compactMap(\.name)) == ["Reno", "Allotment", "Attic"], note)
            try await sheet.choose(project)
            try await moves.expectMoved(h, access.way, window, into: project, note)
        }
    }

    /// The first answer after the restore is without the project, whoever had it.
    private func loseReno(_ h: Harness, owner: String) async throws {
        if owner == "u-me" { try await Account.restoreServer(h, .nothing) } else { try await Account.loseProject(h) }
    }
}
