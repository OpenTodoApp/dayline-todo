import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Links to other apps (issue #120) on ``LiveRepository``: the account's synced
/// `user_prefs.app_link_schemes`, a string that holds a JSON array as the web app writes it
/// (upstream web/src/lib/appLinkGrammar.ts v1.15.0, `appLinkSchemesValue`), and this
/// device's choices, which never leave it.
@Suite("LiveRepository: links to other apps")
struct LiveAppLinksTests {
    private static let field = "app_link_schemes"
    private let things = AppLinkEntry("things")!
    private let open = AppLinkEntry("obsidian:open")!

    private func stored(_ h: Harness) -> JSONValue? { h.server.register("user_prefs", "me", Self.field)?.value }

    private func choices(_ h: Harness) async throws -> Data? {
        try await h.store.read { tx in try tx.syncMetadata(AppLinksPreference.trustedKey) }
    }

    @Test(
        "Empty by default; adding and removing an app sends the whole list as one string", arguments: StoreKind.allCases
    )
    func writesTheList(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        #expect(try await h.repository.currentAppLinks() == AppLinkSettings.none)

        try await h.repository.changeAppLinks(.allow(things))
        let outbox = try await h.outbox()
        #expect(outbox.count == 1, "One op")
        #expect(outbox.first?.entity == EntityRef(kind: "user_prefs", id: "me"))
        #expect(outbox.first?.field == Self.field)
        #expect(outbox.first?.commandID == nil, "Not a command: not undoable")
        await h.repository.flush()
        #expect(stored(h) == .string(#"["things"]"#))
        #expect(try await h.outbox().isEmpty)

        try await h.repository.changeAppLinks(.allow(open))
        await h.repository.flush()
        #expect(stored(h) == .string(#"["things","obsidian:open"]"#), "Added to what is there")
        #expect(try await h.repository.currentAppLinks().entries == [things, open])

        try await h.repository.changeAppLinks(.remove(things))
        try await h.repository.changeAppLinks(.remove(open))
        await h.repository.flush()
        #expect(stored(h) == .string(""), "An empty list is an empty string")
        #expect(try await h.repository.currentAppLinks() == AppLinkSettings.none)
    }

    @Test("A list from the web app applies once it is synced and is not rewritten", arguments: StoreKind.allCases)
    func readsTheList(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let lists: [(Int64, String, [String])] = [
            (1, #"["things","obsidian:open"]"#, ["things", "obsidian:open"]),
            (2, #"["things","javascript","New App"]"#, ["things"]),
            (3, "not a list", []),
            (4, "", []),
        ]
        for (ts, value, entries) in lists {
            h.server.write("user_prefs", "me", Self.field, .string(value), ts: ts)
            await h.repository.refresh()
            #expect(try await h.repository.currentAppLinks().entries.map(\.text) == entries, "\(value)")
        }
        // The server refuses any other type; one that arrives all the same allows nothing.
        h.server.write("user_prefs", "me", Self.field, .array([.string("things")]), ts: 5)
        await h.repository.refresh()
        #expect(try await h.repository.currentAppLinks().entries.isEmpty)
        #expect(try await h.outbox().isEmpty, "Reading sends nothing")
    }

    @Test(
        "A change applies at once, offline too, and replaces one that was not sent yet", arguments: StoreKind.allCases)
    func offline(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let stream = h.repository.appLinks()
        #expect(await firstValue(from: stream) == AppLinkSettings.none)
        h.server.update { $0.network = .offline }

        try await h.repository.changeAppLinks(.allow(things))
        let expected = [things]
        #expect(await firstValue(from: stream) { $0.entries == expected } != nil, "Without a sync")
        try await h.repository.changeAppLinks(.allow(open))
        #expect(try await h.repository.currentAppLinks().entries == [things, open])
        #expect(stored(h) == nil, "Nothing reached the server")

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await h.repository.flush()
        #expect(stored(h) == .string(#"["things","obsidian:open"]"#))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Two changes before anything was sent are one op with both", arguments: StoreKind.allCases)
    func replacesUnsent(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.changeAppLinks(.allow(things))
        try await h.repository.changeAppLinks(.allow(open))
        let outbox = try await h.outbox()
        #expect(outbox.count == 1)
        #expect(outbox.first.flatMap { jsonValue($0.value) } == .string(#"["things","obsidian:open"]"#))
    }

    @Test("A final refusal drops the change: the server's list stands", arguments: StoreKind.allCases)
    func refusalDropsTheChange(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", Self.field, .string(#"["things"]"#), ts: 5)
        await h.repository.refresh()
        h.server.update { state in state.refuse = { $0.field == "app_link_schemes" ? "invalid" : nil } }
        try await h.repository.changeAppLinks(.allow(open))
        try await h.repository.changeAppLinks(.stopAsking(open))
        #expect(try await h.repository.currentAppLinks().entries == [things, open])
        await h.repository.flush()
        #expect(try await h.repository.currentAppLinks().entries == [things])
        #expect(try await choices(h) == nil)
    }

    @Test("\"Don't ask again\" stays on this device and is followed at once", arguments: StoreKind.allCases)
    func choicesStayHere(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.changeAppLinks(.allow(things))
        await h.repository.flush()
        let sent = h.server.sentOps.count
        let stream = h.repository.appLinks()
        let entry = things

        try await h.repository.changeAppLinks(.stopAsking(entry))
        #expect(await firstValue(from: stream) { $0.opensWithoutAsking(entry) } != nil)
        #expect(try await h.outbox().isEmpty, "Nothing to send")
        await h.repository.flush()
        #expect(h.server.sentOps.count == sent)
        #expect(stored(h) == .string(#"["things"]"#), "The list is as it was")

        try await h.repository.changeAppLinks(.askAgain(things))
        #expect(try await !h.repository.currentAppLinks().opensWithoutAsking(things))
        #expect(try await choices(h) == nil, "Nothing is kept without a choice")
    }

    @Test("Another device's list starts by asking", arguments: StoreKind.allCases)
    func otherDevice(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", Self.field, .string(#"["things"]"#), ts: 5)
        await h.repository.refresh()
        let link = try #require(AppLink("things:///show"))
        #expect(try await h.repository.currentAppLinks().decision(for: link) == .ask(things))
    }

    @Test("An app taken off the list, here or elsewhere, is asked about again", arguments: StoreKind.allCases)
    func removalForgetsTheChoice(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.changeAppLinks(.allow(things))
        try await h.repository.changeAppLinks(.stopAsking(things))
        try await h.repository.changeAppLinks(.remove(things))
        #expect(try await choices(h) == nil)
        try await h.repository.changeAppLinks(.allow(things))
        #expect(try await !h.repository.currentAppLinks().opensWithoutAsking(things))

        try await h.repository.changeAppLinks(.stopAsking(things))
        await h.repository.flush()
        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("user_prefs", "me", Self.field, .string(""), ts: later)
        await h.repository.refresh()
        #expect(try await choices(h) == nil)
        #expect(try await h.outbox().isEmpty, "The list is not written")
        h.server.write("user_prefs", "me", Self.field, .string(#"["things"]"#), ts: later + 1)
        await h.repository.refresh()
        #expect(try await !h.repository.currentAppLinks().opensWithoutAsking(things))
    }

    @Test("A removal and return in the same pull drop only the removed choice", arguments: StoreKind.allCases)
    func samePage(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        for entry in [things, open] {
            try await h.repository.changeAppLinks(.allow(entry))
            try await h.repository.changeAppLinks(.stopAsking(entry))
        }
        await h.repository.flush()
        let later = Int64(h.clock.now.timeIntervalSince1970 * 1_000) + 60_000
        h.server.write("user_prefs", "me", Self.field, .string(#"["obsidian:open"]"#), ts: later)
        h.server.write("user_prefs", "me", Self.field, .string(#"["things","obsidian:open"]"#), ts: later + 1)
        await h.repository.refresh()
        let settings = try await h.repository.currentAppLinks()
        #expect(settings.entries == [things, open])
        #expect(settings.trusted == [open])
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A twenty-first app is refused and changes nothing", arguments: StoreKind.allCases)
    func full(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let many = "[" + (1...20).map { "\"app\($0)\"" }.joined(separator: ",") + "]"
        h.server.write("user_prefs", "me", Self.field, .string(many), ts: 5)
        await h.repository.refresh()
        await #expect(throws: AppLinkEntryProblem.full) { try await h.repository.changeAppLinks(.allow(things)) }
        #expect(try await h.outbox().isEmpty)
    }

    @Test("A list this device cannot read allows nothing and is never overwritten", arguments: StoreKind.allCases)
    func unreadableList(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.write("user_prefs", "me", Self.field, .string("enc:v1:secret"), ts: 5)
        await h.repository.refresh()
        let settings = try await h.repository.currentAppLinks()
        #expect(settings.isProtected && !settings.isEditable && settings.entries.isEmpty)
        await #expect(throws: StructureError.notAllowed) { try await h.repository.changeAppLinks(.allow(things)) }
        await #expect(throws: StructureError.notAllowed) { try await h.repository.changeAppLinks(.remove(things)) }
        #expect(try await h.outbox().isEmpty)
        #expect(stored(h) == .string("enc:v1:secret"))
    }

    #if canImport(CryptoKit)
    /// The list can be edited exactly where ``EncryptedWriteGuard`` lets the change out.
    @Test(
        "An encrypted account follows the write guard; its choices about asking stay possible",
        arguments: StoreKind.allCases)
    func encryptedAccount(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        try await h.repository.changeAppLinks(.allow(things))
        await h.repository.flush()
        try await h.store.write { tx in
            try tx.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker)
        }
        let op = try AppLinksPreference.op(AppLinkSettings(entries: [things, open]))
        let refusal = try await h.store.read { tx in try EncryptedWriteGuard.refusal(of: [op], in: tx) }

        #expect(try await h.repository.currentAppLinks().isEditable == (refusal == nil))
        if refusal != nil {
            await #expect(throws: StructureError.notAllowed) { try await h.repository.changeAppLinks(.allow(open)) }
            #expect(try await h.outbox().isEmpty)
        }
        #expect(try await h.repository.currentAppLinks().entries.first == things, "The list still applies")
        try await h.repository.changeAppLinks(.stopAsking(things))
        #expect(try await h.repository.currentAppLinks().opensWithoutAsking(things))
    }
    #endif
}
