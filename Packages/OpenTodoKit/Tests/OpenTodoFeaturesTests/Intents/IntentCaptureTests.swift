import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// Where Add Task without a project may go while several accounts are signed in (issue #60):
/// the default, exactly, or a question. Never another account because that one is at hand.
@Suite("Add Task's destination with several accounts (issue #60)")
struct IntentCaptureTests {
    private let open = IntentInbox(
        id: Self.ref("w1", "open"), workspace: Workspace(id: "w1", name: "First", isDefault: true))
    /// The same workspace ID in the other account.
    private let other = IntentInbox(
        id: Self.ref("w1", "other"), workspace: Workspace(id: "w1", name: "First", isDefault: true))
    private let otherSecond = IntentInbox(id: Self.ref("w2", "other"), workspace: Workspace(id: "w2", name: "Second"))

    private static func ref(_ workspace: WorkspaceID?, _ account: String) -> WorkspaceRef {
        WorkspaceRef(workspace, owner: .account(AccountID(rawValue: account)))
    }

    private func options(_ destinations: [IntentDestination], partial: Bool = false) -> IntentCaptureOptions {
        IntentCaptureOptions(openOwner: open.id.owner, destinations: destinations, isPartial: partial)
    }

    @Test("The default is used in its own account and workspace, whichever account is open", arguments: [false, true])
    func exactDefault(partial: Bool) {
        let all = options([.inbox(open), .inbox(other), .inbox(otherSecond)], partial: partial)
        for inbox in [open, other, otherSecond] {
            #expect(all.route(for: .inbox(inbox.id)) == .store(.inbox(inbox)))
        }
        let locked = options([.openProtectedAccount, .inbox(other)], partial: partial)
        #expect(locked.route(for: .inbox(other.id)) == .store(.inbox(other)))
    }

    @Test("A default that is not there is asked about, also when one Inbox is left")
    func missingDefault() {
        let missing = [Self.ref("w1", "gone"), Self.ref("w3", "open"), Self.ref(nil, "open")]
        for id in missing {
            #expect(options([.inbox(open)]).route(for: .inbox(id)) == .ask([.inbox(open)]))
            #expect(options([.openProtectedAccount]).route(for: .inbox(id)) == .ask([.openProtectedAccount]))
            #expect(options([]).route(for: .inbox(id)) == .ask([]))
        }
    }

    @Test("Without a default only the open account's single Inbox needs no question")
    func noDefault() {
        #expect(options([.inbox(open)]).route(for: .ask) == .store(.inbox(open)))
        #expect(options([.openProtectedAccount]).route(for: .ask) == .store(.openProtectedAccount))
        let questions: [IntentCaptureOptions] = [
            options([.inbox(open), .inbox(other)]),
            options([.openProtectedAccount, .inbox(other)]),
            // The only one that can be read, but the user has another account open.
            options([.inbox(other)]),
            // An account is missing, so it may not be the only one.
            options([.inbox(open)], partial: true),
            options([.openProtectedAccount], partial: true),
        ]
        for options in questions {
            #expect(options.route(for: .ask) == .ask(options.destinations))
        }
    }

    @Test("A setting that can't be read never counts as no setting")
    @MainActor
    func unreadableSetting() throws {
        #expect(options([.inbox(open)]).route(for: .unreadable) == .ask([.inbox(open)]))

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("server-views.json")
        try Data("damaged".utf8).write(to: file)
        #expect(IntentCaptureDefault(ServerViewStore(fileURL: file)) == .unreadable)
    }

    @Test("Ask Every Time and a chosen Inbox are read from the Combined Lists settings")
    @MainActor
    func setting() throws {
        let account = StoredAccount(
            id: AccountID(rawValue: "other"),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://other.example.com"), connectionMode: .tunnelOnly,
                userID: "user", encryptionEnabled: false),
            signedInAt: Date(timeIntervalSince1970: 0))
        let store = ServerViewStore(fileURL: nil)
        store.reconcile(accounts: [account])
        #expect(IntentCaptureDefault(store) == .ask)
        store.setCaptureDefault(other.id)
        #expect(IntentCaptureDefault(store) == .inbox(other.id))
        // The account is gone, so its default is too. Nobody chose Ask Every Time.
        store.reconcile(accounts: [])
        #expect(IntentCaptureDefault(store) == .lost)
        store.setCaptureDefault(nil)
        #expect(IntentCaptureDefault(store) == .ask)
    }

    @Test("A lost or unreadable default is asked about, also when one Inbox is left", arguments: [false, true])
    func missingSetting(isSingle: Bool) {
        for preference in [IntentCaptureDefault.lost, .unreadable] {
            for destinations in [[.inbox(open)], [.openProtectedAccount], [.inbox(open), .inbox(other)], []]
                as [[IntentDestination]]
            {
                let options = IntentCaptureOptions(
                    openOwner: open.id.owner, destinations: destinations, isPartial: false, isSingleAccount: isSingle)
                #expect(options.route(for: preference) == .ask(destinations))
            }
        }
    }

    @Test("While no account is open only the exact default needs no question")
    func nobodyOpen() {
        let options = IntentCaptureOptions(openOwner: nil, destinations: [.inbox(other)], isPartial: false)
        #expect(options.route(for: .inbox(other.id)) == .store(.inbox(other)))
        for preference in [IntentCaptureDefault.ask, .lost, .unreadable, .inbox(open.id)] {
            #expect(options.route(for: preference) == .ask([.inbox(other)]))
        }
    }

    @Test("A setting that could not be read is read again, and an account that is gone since is lost, not no choice")
    @MainActor
    func readAgain() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("server-views.json")
        func account(_ id: String) throws -> StoredAccount {
            StoredAccount(
                id: AccountID(rawValue: id),
                account: SignedInAccount(
                    server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                    userID: "user", encryptionEnabled: false),
                signedInAt: Date(timeIntervalSince1970: 0))
        }
        let written = ServerViewStore(fileURL: file)
        written.reconcile(accounts: [try account("open"), try account("other")])
        written.setCaptureDefault(other.id)
        let readable = try Data(contentsOf: file)
        for (accounts, expected) in [
            ([try account("open"), try account("other")], IntentCaptureDefault.inbox(other.id)),
            ([try account("open")], .lost),
        ] {
            try Data("locked".utf8).write(to: file)
            let store = ServerViewStore(fileURL: file)
            store.reconcile(accounts: accounts)
            #expect(IntentCaptureDefault(store) == .unreadable)
            try readable.write(to: file)
            #expect(IntentCaptureDefault(store) == expected)
        }
    }

    @Test("The question gives every Inbox a text of its own, a page at a time")
    func question() throws {
        let inboxes = (0..<9).map { IntentInbox(id: Self.ref(WorkspaceID("w\($0)"), "other"), workspace: nil) }
        let destinations = inboxes.map(IntentDestination.inbox) + [.openProtectedAccount]
        let pages = InboxChoicePage.pages(of: destinations, avoiding: ["More", "Cancel"]) { destination in
            destination == .openProtectedAccount ? "Cancel" : "Work\nInbox"
        }
        #expect(pages.map(\.rows.count) == [8, 2])
        #expect(pages.map(\.hasMore) == [true, false])
        let rows = pages.flatMap(\.rows)
        #expect(rows.map(\.destination) == destinations)
        #expect(rows.first?.label == "Work Inbox")
        #expect(rows.last?.label == "Cancel (2)")
        #expect(Set(rows.map(\.label)).count == rows.count)
        #expect(InboxChoicePage.pages(of: [], label: { _ in "" }).isEmpty)

        let first = try #require(pages.first)
        let shown = first.rows.map(\.label) + ["More", "Cancel"]
        #expect(first.answer("Work Inbox (3)", among: shown) == .destination(destinations[2]))
        #expect(first.answer("More", among: shown) == .more)
        #expect(first.answer("Cancel", among: shown) == nil)
        #expect(first.answer("Work", among: shown) == nil)
        #expect(first.answer("Work Inbox", among: shown + ["Work Inbox"]) == nil, "Never guessed")
        let last = try #require(pages.last)
        #expect(last.answer("Cancel", among: last.rows.map(\.label) + ["Cancel"]) == nil)
    }
}
