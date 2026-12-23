#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoSync
import Testing
@testable import OpenTodoFeatures

/// What the review of blocked changes shows (issue #81): everything in the group, each value
/// in full and in words, and none of it in a description. Synthetic data only.
@Suite("Blocked group review")
struct BlockedGroupReviewTests {
    private func change(
        _ field: String, _ value: JSONValue, kind: String = "task", item: String = "t", name: String? = "Dentist",
        names: [String] = [], restored: JSONValue? = nil, restoredNames: [String] = [], removes: Bool = false
    ) -> BlockedUploadContent.Change {
        BlockedUploadContent.Change(
            id: kind + "." + item + "." + field, kind: kind, itemID: item, itemName: name, field: field, value: value,
            names: names, restored: restored, restoredNames: restoredNames, removesItem: removes)
    }

    private func edits(_ steps: [BlockedUploadContent.Change]...) -> [BlockedGroupReview.Edit] {
        let content = BlockedUploadContent(
            edits: steps.enumerated().map { index, changes in
                BlockedUploadContent.Edit(createdAt: Date(timeIntervalSince1970: Double(index)), changes: changes)
            })
        return BlockedGroupReview.edits(of: content)
    }

    private func shown(_ change: BlockedUploadContent.Change) throws -> BlockedGroupReview.Change {
        try #require(edits([change]).first?.items.first?.changes.first)
    }

    @Test("Each step lists its items once, with every change in order")
    func grouping() throws {
        let edits = edits(
            [
                change("due", .object(["date": .string("2032-03-15")])),
                change("fire_at", .number(1_000), kind: "reminder", item: "r"),
                change("title", .string("Dentist")),
            ], [change("title", .string("Dentist, 2nd floor"))])
        #expect(edits.map(\.id) == [1, 2])
        #expect(edits.map(\.madeAt) == [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1)])
        #expect(edits[0].items.map(\.kind) == [.task, .reminder])
        #expect(edits[0].items[0].changes.map(\.field) == [.date, .title])
        #expect(edits[0].items[1].changes.map(\.field) == [.reminderTime])
        #expect(edits[1].items[0].changes.map(\.value) == [.text("Dentist, 2nd floor")])
    }

    @Test("Values read as text, and the parts of a value this app doesn't know are named, not dropped")
    func values() throws {
        let due = JSONValue.object([
            "date": .string("2032-03-15"), "time": .string("14:30"), "tz": .string("Europe/Berlin"),
            "future": .bool(true),
        ])
        #expect(try shown(change("due", due)).value == .text("2032-03-15 14:30 Europe/Berlin\nfuture: true"))
        let place = JSONValue.object(["name": .string("Practice"), "address": .null, "lat": .number(52.5)])
        #expect(try shown(change("location", place)).value == .text("Practice\nlat: 52.5"))
        #expect(try shown(change("completed_at", .number(5_000))).value == .moment(Date(timeIntervalSince1970: 5)))
        #expect(try shown(change("priority", .number(2))).value == .priority(2))
        #expect(try shown(change("priority", .number(9))).value == .text("9"))
        #expect(try shown(change("evening", .bool(false))).value == .flag(false))
        #expect(try shown(change("description", .string(""))).value == .none)
        let literal = try shown(change("title", .string("enc: call Bob"), restored: .string("enc:v1:abc")))
        #expect(literal.value == .text("enc: call Bob"))
        #expect(literal.restored == .encrypted)
        #expect(try shown(change("description", .string("enc:v1:abc"))).value == .text("enc:v1:abc"))
        let labels = change(
            "labels", .array([.string("l1"), .string("l2")]), names: ["Home", "Health"], restored: .array([]))
        #expect(try shown(labels).value == .text("Home, Health"))
        #expect(try shown(labels).restored == .none)
        let project = change(
            "project_id", .string("p2"), names: ["Private"], restored: .string("p1"), restoredNames: ["Work"])
        #expect(try shown(project).value == .text("Private"))
        #expect(try shown(project).restored == .text("Work"))
    }

    @Test("A setting or field without a name here keeps the protocol's name and its value")
    func unknownFields() throws {
        let setting = change(
            "future_layout", .object(["rows": .number(3)]), kind: "user_prefs", item: "me", name: nil)
        let item = try #require(edits([setting]).first?.items.first)
        #expect(item.kind == .setting)
        #expect(item.name == nil)
        #expect(item.changes.map(\.field) == [.other("future_layout")])
        #expect(item.changes.map(\.value) == [.text(#"{"rows":3}"#)])
        let unknown = try #require(edits([change("x", .null, kind: "future")]).first?.items.first)
        #expect(unknown.kind == .other)
    }

    @Test("A new item keeps its unset and technical fields apart, but in the review")
    func createdItem() throws {
        let item = try #require(
            edits([
                change("title", .string("Dentist"), removes: true), change("due", .null, removes: true),
                change("created_at", .number(5_000), removes: true), change("position", .number(1), removes: true),
            ]).first?.items.first)
        #expect(item.isRemoved)
        #expect(item.changes.map(\.field) == [.title])
        #expect(item.details.map(\.field) == [.date, .created, .position])
        // On its own a moved position is the change.
        let moved = try #require(edits([change("position", .number(2), restored: .number(1))]).first?.items.first)
        #expect(moved.changes.map(\.field) == [.position])
        #expect(moved.details.isEmpty)
    }

    @Test("A very long text is complete, and only the item's name is shortened")
    func longText() throws {
        let long = String(repeating: "a", count: 60_000)
        let item = try #require(edits([change("title", .string(long), name: long)]).first?.items.first)
        #expect(item.changes.map(\.value) == [.text(long)])
        #expect(item.name?.count == 160)
    }

    @Test("The review doesn't describe its content")
    func redacted() {
        let review = BlockedGroupReview(
            id: UUID(), reason: .unsupported, isShared: false, edits: edits([change("title", .string("Dentist"))]))
        var dumped = ""
        dump(review, to: &dumped)
        for text in [dumped, "\(review)", String(reflecting: review)] { #expect(!text.contains("Dentist")) }
    }
}
#endif
