import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

private let deep: Set<TaskID> = ["child", "grandchild", "leaf"]
/// Those of them in the Inbox: `leaf` is due today.
private let undated: Set<TaskID> = ["child", "grandchild"]

/// Issue #136 end to end: an import left open tasks without a project below a completed one. The
/// server holds `parent` (completed) › `child` › `grandchild` › `leaf`, all open but the first, and
/// an ordinary Inbox task. `leaf` is due today. Invented data only; the shape is what OpenTodo 1.25.1 stores after an
/// import of a list with completed tasks.
@Suite("LiveRepository: open subtasks of a completed task after an import")
struct LiveKeptSubtasksTests {
    private static func millis(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1_000) }

    private static func imported() -> FakeServer {
        let server = FakeServer()
        let created = JSONValue.number(Double(millis(Fixtures.referenceDate) - 86_400_000))
        func add(_ id: String, parent: String? = nil, position: Double) {
            server.write("task", id, "title", .string("Imported \(id)"), ts: 10)
            server.write("task", id, "created_at", created, ts: 10)
            server.write("task", id, "position", .number(position), ts: 10)
            if let parent { server.write("task", id, "parent_id", .string(parent), ts: 10) }
        }
        add("parent", position: 1)
        server.write("task", "parent", "completed_at", created, ts: 10)
        add("child", parent: "parent", position: 2)
        add("grandchild", parent: "child", position: 3)
        add("leaf", parent: "grandchild", position: 4)
        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        server.write("task", "leaf", "due", .object(["date": .string(today.description)]), ts: 10)
        add("plain", position: 5)
        return server
    }

    /// Everything about the tasks that a sync could have changed on the server.
    private static func rows(_ server: FakeServer) -> [String: JSONValue?] {
        var rows: [String: JSONValue?] = [:]
        for id in ["parent", "child", "grandchild", "leaf", "plain"] {
            for field in ["title", "completed_at", "parent_id", "deleted_at", "position"] {
                rows["\(id).\(field)"] = server.register("task", id, field)?.value
            }
        }
        return rows
    }

    @Test(
        "No list, count or search has them, whatever the account set; their parent always",
        arguments: StoreKind.allCases, [nil, "", "keep"] as [String?])
    func afterImport(kind: StoreKind, setting: String?) async throws {
        let server = Self.imported()
        if let setting { server.write("user_prefs", "me", "complete_subtasks", .string(setting), ts: 11) }
        let before = Self.rows(server)
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()

        #expect(await firstValue(from: h.repository.inbox()) { $0.map(\.id) == ["plain"] } != nil)
        let counts = try #require(await firstValue(from: h.repository.openTaskCounts()))
        #expect(counts.inbox == 1)
        #expect(counts.today == 0, "The badge")
        #expect(try #require(await firstValue(from: h.repository.today())).all.isEmpty)
        let found = try #require(await firstValue(from: h.repository.search("imported")))
        #expect(Set(found.map(\.id)) == ["parent", "plain"])

        // The way to them: the completed task, and each level below it.
        let completed = await firstValue(from: h.repository.completed(.all, limit: 50))
        #expect(completed?.tasks.map(\.id) == ["parent"])
        #expect(await firstValue(from: h.repository.subtasks(of: "parent"))?.map(\.id) == ["child"])
        #expect(await firstValue(from: h.repository.subtasks(of: "grandchild"))?.map(\.id) == ["leaf"])
        #expect(await firstValue(from: h.repository.task("leaf")) { $0?.isCompleted == false } != nil)

        // Showing or hiding them is no change to the tasks.
        await h.repository.flush()
        #expect(server.sentOps.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(Self.rows(server) == before)
    }

    @Test(
        "Reopened anywhere, the parent brings all of them back; none of them is written",
        arguments: StoreKind.allCases)
    func reopened(kind: StoreKind) async throws {
        let server = Self.imported()
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        let inbox = h.repository.inbox()
        #expect(await firstValue(from: inbox) { $0.map(\.id) == ["plain"] } != nil)

        // Here.
        let parent = try #require(try await h.task("parent"))
        let reopening = try await h.repository.perform(try #require(Command.uncomplete(parent)))
        #expect(await firstValue(from: inbox) { Set($0.map(\.id)) == undated.union(["parent", "plain"]) } != nil)
        try await h.repository.undo(reopening)
        #expect(await firstValue(from: inbox) { $0.map(\.id) == ["plain"] } != nil)
        await h.repository.flush()

        // On another device.
        let later = Self.millis(h.clock.now) + 60_000
        server.write("task", "parent", "completed_at", .null, ts: later)
        await h.repository.refresh()
        #expect(await firstValue(from: inbox) { Set($0.map(\.id)) == undated.union(["parent", "plain"]) } != nil)
        #expect(Set(server.sentOps.map(\.entityId)).isSubset(of: ["parent"]))
        #expect(await firstValue(from: h.repository.today()) { $0.all.map(\.id) == ["leaf"] } != nil)
        for id in deep { #expect(try await h.task(id)?.isCompleted == false) }
    }

    @Test(
        "Two completed tasks above: they come back only once both are open",
        arguments: StoreKind.allCases)
    func nested(kind: StoreKind) async throws {
        let server = Self.imported()
        let ts = Self.millis(Fixtures.referenceDate) - 3_600_000
        server.write("task", "grandchild", "completed_at", .number(Double(ts)), ts: ts)
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        let inbox = h.repository.inbox()
        #expect(await firstValue(from: inbox) { $0.map(\.id) == ["plain"] } != nil)

        let parent = try #require(try await h.task("parent"))
        _ = try await h.repository.perform(try #require(Command.uncomplete(parent)))
        #expect(await firstValue(from: inbox) { Set($0.map(\.id)) == ["parent", "child", "plain"] } != nil)
        #expect(await firstValue(from: h.repository.today())?.all.isEmpty == true, "leaf is due today")

        let grandchild = try #require(try await h.task("grandchild"))
        _ = try await h.repository.perform(try #require(Command.uncomplete(grandchild)))
        #expect(await firstValue(from: inbox) { Set($0.map(\.id)) == undated.union(["parent", "plain"]) } != nil)
        #expect(await firstValue(from: h.repository.today()) { $0.all.map(\.id) == ["leaf"] } != nil)
    }

    @Test(
        "Completed here or elsewhere, the parent takes its open subtasks along and changes none",
        arguments: StoreKind.allCases, [false, true])
    func parentCompleted(kind: StoreKind, elsewhere: Bool) async throws {
        let server = Self.imported()
        server.write("task", "parent", "completed_at", .null, ts: 12)
        server.write("user_prefs", "me", "complete_subtasks", .string("keep"), ts: 11)
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        let (inbox, counts) = (h.repository.inbox(), h.repository.openTaskCounts())
        #expect(await firstValue(from: inbox) { $0.count == 4 } != nil)
        #expect(await firstValue(from: counts) { $0.today == 1 } != nil)

        if elsewhere {
            let ts = Self.millis(h.clock.now) + 60_000
            server.write("task", "parent", "completed_at", .number(Double(ts)), ts: ts)
            await h.repository.refresh()
        } else {
            let parent = try #require(try await h.task("parent"))
            _ = try await h.repository.perform(.complete(parent, at: h.clock.now))
        }
        #expect(await firstValue(from: inbox) { $0.map(\.id) == ["plain"] } != nil)
        #expect(await firstValue(from: counts) { $0.today == 0 && $0.inbox == 1 } != nil)
        await h.repository.flush()
        #expect(Set(server.sentOps.map(\.entityId)).isSubset(of: ["parent"]))
        for id in deep { #expect(server.register("task", id.rawValue, "completed_at")?.value == nil) }
    }

    @Test(
        "With their parent deleted they are listed on their own, as in the web app",
        arguments: StoreKind.allCases)
    func parentDeleted(kind: StoreKind) async throws {
        let server = Self.imported()
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        let inbox = h.repository.inbox()
        #expect(await firstValue(from: inbox) { $0.map(\.id) == ["plain"] } != nil)

        let ts = Self.millis(h.clock.now) + 60_000
        server.write("task", "parent", "deleted_at", .number(Double(ts)), ts: ts)
        await h.repository.refresh()
        #expect(await firstValue(from: inbox) { Set($0.map(\.id)) == undated.union(["plain"]) } != nil)
        #expect(await firstValue(from: h.repository.today()) { $0.all.map(\.id) == ["leaf"] } != nil)
        #expect(server.sentOps.isEmpty)
    }

    @Test(
        "Changing the setting, here or in the web app, shows and changes none of them",
        arguments: StoreKind.allCases)
    func settingChanged(kind: StoreKind) async throws {
        let server = Self.imported()
        let before = Self.rows(server)
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        func isHidden() async throws -> Bool {
            let inbox = try #require(await firstValue(from: h.repository.inbox()))
            let counts = try #require(await firstValue(from: h.repository.openTaskCounts()))
            return inbox.map(\.id) == ["plain"] && counts.inbox == 1 && counts.today == 0
        }

        try await h.repository.setKeepsOpenSubtasks(true)
        #expect(await firstValue(from: h.repository.keepsOpenSubtasks()) { $0 } != nil)
        #expect(try await isHidden())
        await h.repository.flush()
        #expect(try await isHidden(), "Accepted by the server")

        let later = Self.millis(h.clock.now) + 60_000
        server.write("user_prefs", "me", "complete_subtasks", .string(""), ts: later)
        await h.repository.refresh()
        #expect(await firstValue(from: h.repository.keepsOpenSubtasks()) { !$0 } != nil)
        #expect(try await isHidden())
        #expect(server.sentOps.allSatisfy { $0.entity == "user_prefs" })
        #expect(Self.rows(server) == before)
    }

    // MARK: - Subtasks in other projects

    /// `trip` (Home) › `pack` (Work) › `buy` (no project) › `pay` (Home), and one other task in each of
    /// the three places. What is in a project is due today. Only `trip` is completed.
    private static func acrossProjects() -> FakeServer {
        let server = FakeServer()
        for (index, id) in ["home", "work"].enumerated() {
            server.write("project", id, "name", .string("Synthetic \(id)"), ts: 10)
            server.write("project", id, "position", .number(Double(index)), ts: 10)
        }
        let today = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        func add(_ id: TaskID, _ project: ProjectID?, below parent: TaskID? = nil) {
            server.seed(
                TaskItem(
                    id: id, title: "Synthetic \(id)", due: project == nil ? nil : .allDay(today), projectID: project,
                    parentID: parent, createdAt: Fixtures.referenceDate), ts: 10)
        }
        add("trip", "home")
        add("pack", "work", below: "trip")
        add("buy", nil, below: "pack")
        add("pay", "home", below: "buy")
        add("home-other", "home")
        add("work-other", "work")
        add("inbox-other", nil)
        server.write("trip", "completed_at", .number(Double(millis(Fixtures.referenceDate))), ts: 11)
        return server
    }

    /// What each list shows of the trip, beside the count that belongs to it.
    private static func shown(_ h: Harness) async throws -> [String: Set<TaskID>] {
        let trip: Set<TaskID> = ["trip", "pack", "buy", "pay"]
        let repository = h.repository
        let counts = try #require(await firstValue(from: repository.openTaskCounts()))
        var shown: [String: Set<TaskID>] = [:]
        func add(_ name: String, _ tasks: [TaskItem]?, others: Int, count: Int?) throws {
            let ids = Set(try #require(tasks).map(\.id))
            #expect(ids.subtracting(trip).count == others, "\(name)")
            if let count { #expect(count == ids.count, "The count of \(name)") }
            shown[name] = ids.intersection(trip)
        }
        try add("home", await firstValue(from: repository.project("home")), others: 1, count: counts.projects["home"])
        try add("work", await firstValue(from: repository.project("work")), others: 1, count: counts.projects["work"])
        try add("inbox", await firstValue(from: repository.inbox()), others: 1, count: counts.inbox)
        try add("today", await firstValue(from: repository.today())?.all, others: 2, count: counts.today)
        let found = await firstValue(from: repository.search("synthetic"))?.filter { !$0.isCompleted }
        try add("search", found, others: 3, count: nil)
        return shown
    }

    private static func places(_ ids: Set<TaskID>) -> [String: Set<TaskID>] {
        [
            "home": ids.intersection(["trip", "pay"]), "work": ids.intersection(["pack"]),
            "inbox": ids.intersection(["buy"]), "today": ids.subtracting(["buy"]), "search": ids,
        ]
    }

    @Test(
        "A completed task keeps its subtasks of other projects out as well, at any depth",
        arguments: StoreKind.allCases, [nil, "keep"] as [String?])
    func otherProjects(kind: StoreKind, setting: String?) async throws {
        let server = Self.acrossProjects()
        if let setting { server.write("user_prefs", "me", "complete_subtasks", .string(setting), ts: 11) }
        let h = try await Harness(kind, server: server)
        var ts = Self.millis(h.clock.now) + 60_000
        func change(_ id: TaskID, _ field: String, _ value: JSONValue) async {
            ts += 1
            server.write(id, field, value, ts: ts)
            await h.repository.refresh()
        }
        await h.repository.refresh()
        #expect(try await Self.shown(h) == Self.places([]))

        await change("trip", "completed_at", .null)
        #expect(try await Self.shown(h) == Self.places(["trip", "pack", "buy", "pay"]), "Reopened")
        await change("pack", "completed_at", .number(Double(ts)))
        #expect(try await Self.shown(h) == Self.places(["trip"]), "One in between completed")
        await change("trip", "completed_at", .number(Double(ts)))
        await change("pack", "completed_at", .null)
        #expect(try await Self.shown(h) == Self.places([]), "The first is still completed")
        await change("trip", "project_id", .null)
        #expect(try await Self.shown(h) == Self.places([]), "Moved, and nothing with it")
        await change("trip", "deleted_at", .number(Double(ts)))
        #expect(try await Self.shown(h) == Self.places(["pack", "buy", "pay"]), "In the trash: listed on their own")

        // Nobody's project, parent or state was changed for it.
        await h.repository.flush()
        #expect(server.sentOps.isEmpty)
        #expect(try await h.outbox().isEmpty)
        #expect(server.task("pack")?["project_id"] == .string("work"))
        #expect(server.task("pay")?["project_id"] == .string("home"))
        #expect(server.task("pack")?["parent_id"] == .string("trip"))
    }

    /// `trip` is in a project that somebody else shares with the account.
    @Test(
        "Once the account loses access to the completed task, its own subtasks are listed again",
        arguments: StoreKind.allCases)
    func accessLost(kind: StoreKind) async throws {
        let server = Self.acrossProjects()
        let h = try await Harness(kind, server: server, userID: "u-me")
        let membership = JSONValue.object([
            "projectId": .string("reno"), "role": .string("editor"), "ownerId": .string("u-alex"),
            "members": .array([
                .object(["userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner")]),
                .object(["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]),
            ]),
        ])
        func share(ts: Int64) async {
            server.update { $0.memberships = [membership] }
            server.write("project", "reno", "name", .string("Synthetic reno"), ts: ts)
            server.write("trip", "title", .string("Synthetic trip"), ts: ts)
            server.write("trip", "completed_at", .number(Double(ts)), ts: ts)
            server.write("trip", "project_id", .string("reno"), ts: ts)
            await h.repository.refresh()
        }
        await share(ts: Self.millis(h.clock.now) + 1_000)
        #expect(try await h.task("trip")?.projectID == "reno")
        #expect(try await Self.shown(h) == Self.places([]))

        server.update { $0.memberships = [] }
        await h.repository.refresh()
        #expect(try await h.task("trip") == nil, "No copy of it is left")
        #expect(try await Self.shown(h) == Self.places(["pack", "buy", "pay"]))
        #expect(try await h.task("pack")?.parentID == "trip", "Nothing is repaired")

        await share(ts: Self.millis(h.clock.now) + 2_000)
        #expect(try await Self.shown(h) == Self.places([]), "Shared again")
        #expect(server.sentOps.isEmpty)
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A ring over three places ends, completed or not", arguments: StoreKind.allCases)
    func ring(kind: StoreKind) async throws {
        let server = Self.acrossProjects()
        server.write("trip", "parent_id", .string("pay"), ts: 12)
        let h = try await Harness(kind, server: server)
        await h.repository.refresh()
        #expect(try await Self.shown(h) == Self.places([]))
        server.write("trip", "completed_at", .null, ts: Self.millis(h.clock.now) + 1_000)
        await h.repository.refresh()
        #expect(try await Self.shown(h) == Self.places(["trip", "pack", "buy", "pay"]))
        #expect(server.sentOps.isEmpty)
    }
}
