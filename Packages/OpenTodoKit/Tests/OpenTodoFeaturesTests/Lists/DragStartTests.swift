import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

/// Issue #81: a drag remembers when it began, and tells nobody outside the app what a server restore had
/// kept aside then. Synthetic data only.
@Suite("The start of a drag")
@MainActor
struct DragStartTests {
    /// What a server restore had kept aside in `generation`: the account's own project "reno".
    private static func mark(_ generation: String) throws -> RestoreMark {
        let json = #"{"value": {"generation": "\#(generation)", "guarded": [], "withheld": {"reno": ["kept-reno"]}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    private static func makeLists() -> TaskLists {
        TaskLists(
            repository: FixtureRepository(
                projects: [], tasks: [], calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate }))
    }

    @Test("The dragged data has a random ID, and nothing of the restore")
    func data() throws {
        let lists = Self.makeLists()
        lists.projects.apply([Project(id: "reno", name: "Renovation")], at: try Self.mark("later"))
        let start = lists.dragStart
        let data = try JSONEncoder().encode(start)
        let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(Array(fields.keys) == ["id"])
        #expect(fields["id"].flatMap(UUID.init(uuidString:)) != nil)
        #expect(try JSONDecoder().decode(DragStart.self, from: data).mark == lists.projects.mark)
    }

    @Test("Every window of the app knows what a drag from another one began with")
    func windows() throws {
        let (first, second) = (Self.makeLists(), Self.makeLists())
        first.projects.apply([], at: try Self.mark("first"))
        second.projects.apply([], at: try Self.mark("second"))
        let (earlier, later) = (first.dragStart, second.dragStart)
        #expect(earlier != later)
        #expect(earlier.mark == first.projects.mark && later.mark == second.projects.mark)
        // Still that of the moment, whatever the window hears meanwhile.
        first.projects.apply([], at: try Self.mark("third"))
        let (before, now) = (try Self.mark("first"), try Self.mark("third"))
        #expect(earlier.mark == before)
        #expect(first.dragStart.mark == now)
    }

    @Test("Only the latest starts are kept, and one that is gone counts as older than every restore")
    func latest() throws {
        var known = DragStarts()
        let starts = try (0...DragStarts.limit).map { known.now(knowing: try Self.mark("generation-\($0)")) }
        #expect(Set(starts).count == starts.count)
        #expect(known.mark(of: starts[0]) == RestoreMark())
        let second = try Self.mark("generation-1")
        #expect(known.mark(of: starts[1]) == second)
        #expect(known.mark(of: DragStart()) == RestoreMark())
        // Asked again with nothing new, it is the same moment.
        let again = known.now(knowing: try Self.mark("generation-\(DragStarts.limit)"))
        #expect(again == starts.last)
    }

    @Test("Outside a drop nothing is compared")
    func outside() async throws {
        let lists = Self.makeLists()
        #expect(DragStart.marks.isEmpty)
        #expect(await lists.replacedSinceDrag(["reno"]).isEmpty)
        lists.projects.apply([], at: try Self.mark("later"))
        let marks = await lists.dropping(since: [DragStart()]) { DragStart.marks }
        #expect(marks == [RestoreMark(), lists.projects.mark])
        #expect(DragStart.marks.isEmpty)
    }
}
