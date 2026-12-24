import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing

/// Saved lists across servers (issue #58): opaque IDs and the user's names only, and never
/// more workspaces than the user chose. Every test has its own temporary folder.
@Suite("Server view store")
@MainActor
final class ServerViewStoreTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var file: URL { folder.appendingPathComponent("server-views.json") }

    private let home: StoredAccount
    private let work: StoredAccount
    /// The same workspace ID on both servers.
    private let homeOne = WorkspaceRef("one", owner: .account(AccountID(rawValue: "home")))
    private let workOne = WorkspaceRef("one", owner: .account(AccountID(rawValue: "work")))
    /// A server without workspaces.
    private let homeNone = WorkspaceRef(nil, owner: .account(AccountID(rawValue: "home")))
    private var available: [WorkspaceRef] { [homeOne, homeNone, workOne] }

    init() throws {
        home = try Self.account("home")
        work = try Self.account("work")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func account(
        _ id: String, encrypted: Bool? = false, status: AccountStatus = .active
    ) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: "Alex", tokenName: "token-name", userID: "user-of-\(id)", encryptionEnabled: encrypted),
            status: status, signedInAt: Date(timeIntervalSince1970: 0))
    }

    private func opened(_ accounts: [StoredAccount]? = nil) -> ServerViewStore {
        let store = ServerViewStore(fileURL: file)
        store.reconcile(accounts: accounts ?? [home, work])
        return store
    }

    @Test("The Inbox default stays with its server, and never substitutes another visible account")
    func captureDefault() throws {
        let store = opened()
        store.setCaptureDefault(workOne)
        let next = opened()
        #expect(next.views.initialInbox(in: available, partial: false) == workOne)
        #expect(next.views.initialInbox(in: [homeOne], partial: true) == nil)
        #expect(next.views.initialInbox(in: [homeOne], partial: false) == homeOne)
        next.reconcile(accounts: [home, try Self.account("work", encrypted: true)])
        next.setCaptureDefault(workOne)
        #expect(opened().views.captureDefault == nil)
        next.setCaptureDefault(homeNone)
        #expect(opened().views.captureDefault == homeNone)
        next.setCaptureDefault(nil)
        #expect(opened().views.initialInbox(in: available, partial: false) == nil)
    }

    @Test("A default whose account is gone or encrypted is lost, not Ask Every Time, until the user chooses")
    func lostDefault() throws {
        let encrypted = try Self.account("work", encrypted: true)
        let unknown = try Self.account("work", encrypted: nil)
        for accounts in [[home], [home, encrypted], [home, unknown], []] {
            for choice in [nil, homeOne] {
                let store = opened()
                store.setCaptureDefault(workOne)
                #expect(!store.lostCaptureDefault)
                store.reconcile(accounts: accounts)
                #expect(store.lostCaptureDefault)
                #expect(store.views.captureDefault == nil)
                #expect(ServerViewStore(fileURL: file).lostCaptureDefault, "stored before the next reconcile")
                let text = try String(contentsOf: file, encoding: .utf8)
                #expect(!text.contains("account:work") && !text.contains("one"))

                // Nothing but the user's choice ends it, not even the account coming back.
                let next = opened()
                next.select(.all)
                next.save(name: "Home", sources: [homeOne])
                next.remove(try #require(next.views.selectedView?.id))
                next.reconcile(accounts: accounts)
                next.setCaptureDefault(workOne)
                #expect(next.lostCaptureDefault, "a refused account is no choice")
                next.reconcile(accounts: [home, work])
                #expect(opened().lostCaptureDefault)

                next.setCaptureDefault(choice)
                #expect(!next.lostCaptureDefault)
                #expect(next.views.captureDefault == choice)
                let restored = opened()
                #expect(!restored.lostCaptureDefault)
                #expect(restored.views.captureDefault == choice)
            }
        }
    }

    @Test("Without a default, or while its account stays, nothing is lost")
    func keptDefault() throws {
        let store = opened()
        store.save(name: "Both", sources: [homeOne, workOne])
        store.reconcile(accounts: [home])
        #expect(!store.lostCaptureDefault, "Ask Every Time can't be lost")

        store.reconcile(accounts: [home, work])
        store.setCaptureDefault(workOne)
        store.reconcile(accounts: [work])
        store.reconcile(accounts: [home, try Self.account("work", status: .tokenRejected)])
        #expect(!store.lostCaptureDefault)
        #expect(store.views.captureDefault == workOne)
        store.setCaptureDefault(nil)
        #expect(!store.lostCaptureDefault, "the user cleared it")
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("lostCaptureDefault"))
    }

    @Test("A removed workspace loses exactly its own default, and the lists keep the source")
    func removedWorkspace() throws {
        let store = opened()
        store.workspaceWasRemoved(workOne)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        store.save(name: "Both", sources: [homeOne, workOne])
        store.setCaptureDefault(workOne)
        for other in [homeOne, homeNone, WorkspaceRef("two", owner: workOne.owner)] {
            store.workspaceWasRemoved(other)
        }
        #expect(store.views.captureDefault == workOne)
        #expect(!store.lostCaptureDefault)

        store.workspaceWasRemoved(workOne)
        let restored = opened()
        #expect(restored.lostCaptureDefault)
        #expect(restored.views.captureDefault == nil)
        #expect(restored.views.selectedView?.sources == [homeOne, workOne])
    }

    @Test("A file of an earlier build keeps its default and has lost none")
    func earlierFile() throws {
        try write(
            #"{"version":1,"views":{"saved":[],"selection":{"all":{}},"#
                + #""captureDefault":{"owner":"account:work","value":"one"}}}"#)
        let store = opened()
        #expect(store.isAvailable)
        #expect(store.views.captureDefault == workOne)
        #expect(!store.lostCaptureDefault)
        store.reconcile(accounts: [home])
        #expect(ServerViewStore(fileURL: file).lostCaptureDefault)
    }

    @Test("The default and its loss are stored together or not at all")
    func lossIsStoredWithTheDefault() throws {
        opened().setCaptureDefault(workOne)
        let data = try Data(contentsOf: file)
        let store = opened()
        // A folder in the file's place can neither be read nor replaced.
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(
            at: file.appendingPathComponent("blocker"), withIntermediateDirectories: true)
        store.reconcile(accounts: [home])
        #expect(store.lostCaptureDefault)
        #expect(!ServerViewStore(fileURL: file).isAvailable)

        // The write never happened: the next launch finds the old default and loses it again.
        try FileManager.default.removeItem(at: file)
        try data.write(to: file)
        #expect(ServerViewStore(fileURL: file).views.captureDefault == workOne)
        #expect(opened([home]).lostCaptureDefault)

        // Or the same store writes it with its next change.
        try FileManager.default.removeItem(at: file)
        store.reconcile(accounts: [home])
        #expect(ServerViewStore(fileURL: file).lostCaptureDefault)
    }

    private func resolved(_ store: ServerViewStore) -> [WorkspaceRef] {
        store.views.resolve(available: available, current: Set(available))
    }

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    @Test("A new store shows all and writes nothing until there is a choice")
    func fresh() {
        let store = opened()
        #expect(store.isAvailable)
        #expect(store.views.selection == .all)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        store.select(.current)
        #expect(store.views.selection == .all)
    }

    @Test("Lists and the selection survive a relaunch, and colliding workspace IDs stay apart")
    func roundTrip() throws {
        let store = opened()
        store.save(name: " Both ", sources: [homeNone, workOne])
        store.save(name: "Work", sources: [workOne])
        let first = try #require(store.views.saved.first)
        let restored = ServerViewStore(fileURL: file)
        #expect(restored.views == store.views)
        #expect(restored.views.selectedView?.name == "Work")
        #expect(resolved(restored) == [workOne])

        restored.select(.saved(first.id))
        restored.reconcile(accounts: [home, work])
        restored.save(id: first.id, name: "Home", sources: [homeOne])
        #expect(ServerViewStore(fileURL: file).views.saved.map(\.name) == ["Home", "Work"])
        #expect(resolved(ServerViewStore(fileURL: file)) == [homeOne])
        restored.select(.all)
        #expect(ServerViewStore(fileURL: file).views.selection == .all)
    }

    @Test("The file has no server, user or token, and is kept out of backups")
    func fileContent() throws {
        opened().save(name: "Both", sources: [homeOne, workOne])
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("Both") && text.contains("account:home"))
        for secret in ["example.com", "Alex", "token-name", "user-of"] { #expect(!text.contains(secret)) }
        #if canImport(Darwin)
        #expect(try file.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #endif
    }

    @Test("Without a file everything stays in memory")
    func inMemory() {
        let store = ServerViewStore(fileURL: nil)
        store.reconcile(accounts: [home])
        store.save(name: "Home", sources: [homeOne])
        #expect(store.isAvailable)
        #expect(resolved(store) == [homeOne])
        #expect(ServerViewStore(fileURL: nil).views.saved.isEmpty)
    }

    @Test("Encrypted, unknown and not enrolled accounts are never saved", arguments: [true, nil] as [Bool?])
    func refusedAccounts(encrypted: Bool?) throws {
        let refused = try Self.account("work", encrypted: encrypted)
        let early = ServerViewStore(fileURL: file)
        early.save(name: "Early", sources: [homeOne])
        #expect(early.views.saved.isEmpty, "no account is known before the first reconcile")

        for accounts in [[home, refused], [home, work, refused], [home]] {
            let store = ServerViewStore(fileURL: nil)
            store.reconcile(accounts: accounts)
            store.save(name: "Work", sources: [workOne])
            store.save(name: "Demo", sources: [WorkspaceRef("one", owner: .demo)])
            #expect(store.views.saved.isEmpty)
            #expect(store.views.selection == .all)
            store.save(name: "Both", sources: [homeOne, workOne])
            #expect(store.views.selectedView?.sources == [homeOne])
        }

        opened().save(name: "Both", sources: [homeOne, workOne])
        _ = opened([home, refused])
        #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("account:work"))
    }

    @Test("An account that has to sign in again keeps its sources and can be edited")
    func tokenRejected() throws {
        opened().save(name: "Both", sources: [homeOne, workOne])
        let store = opened([home, try Self.account("work", status: .tokenRejected)])
        let view = try #require(store.views.selectedView)
        #expect(view.sources == [homeOne, workOne])
        #expect(store.views.resolve(available: [homeOne], current: []) == [homeOne])
        store.save(id: view.id, name: "Team", sources: view.sources)
        #expect(ServerViewStore(fileURL: file).views.selectedView?.sources == [homeOne, workOne])
    }

    @Test("Removing the last source leaves the selected list empty, also after a relaunch")
    func lastSource() {
        opened().save(name: "Work", sources: [workOne])
        for store in [opened([home]), opened([home, work]), opened([])] {
            #expect(store.views.selectedView?.name == "Work")
            #expect(store.views.selectedView?.sources.isEmpty == true)
            #expect(resolved(store).isEmpty)
        }
    }

    @Test("Deleting the selected list shows all, and a stale editor cannot bring it back")
    func deletion() throws {
        let store = opened()
        store.save(name: "Home", sources: [homeOne])
        let first = try #require(store.views.selectedView?.id)
        store.save(name: "Work", sources: [workOne])
        let second = try #require(store.views.selectedView?.id)
        store.remove(first)
        #expect(store.views.selection == .saved(second))
        store.save(id: first, name: "Stale", sources: [homeOne])
        store.select(.saved(first))
        #expect(store.views.selection == .saved(second))
        store.remove(second)
        #expect(store.views.selection == .all)
        let restored = ServerViewStore(fileURL: file)
        #expect(restored.views.saved.isEmpty)
        #expect(restored.views.selection == .all)
    }

    @Test(
        "A damaged or later file shows nothing and is not overwritten",
        arguments: [
            "", "{", #"{"version":1}"#, #"{"version":2,"future":true}"#,
            #"{"version":2,"views":{"saved":[],"selection":{"all":{}}}}"#,
            #"{"version":1,"views":{"saved":[{"id":"11111111-1111-1111-1111-111111111111","name":"A","sources":[]},"#
                + #"{"id":"11111111-1111-1111-1111-111111111111","name":"B","sources":[]}],"selection":{"all":{}}}}"#,
        ])
    func unreadable(text: String) throws {
        try write(text)
        let store = opened()
        store.save(name: "Home", sources: [homeOne])
        store.select(.all)
        #expect(!store.isAvailable)
        #expect(store.views.saved.isEmpty)
        #expect(resolved(store).isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
    }

    @Test("A stored selection without its list resolves to nothing until another is chosen")
    func danglingSelection() throws {
        try write(
            #"{"version":1,"views":{"saved":[],"selection":{"saved":{"_0":"11111111-1111-1111-1111-111111111111"}}}}"#)
        let store = opened()
        #expect(store.isAvailable)
        #expect(resolved(store).isEmpty)
        store.select(.all)
        #expect(resolved(store) == available)
    }

    @Test("A file that cannot be read yet is read later, and a failed write is repeated")
    func storeFailures() throws {
        opened().save(name: "Both", sources: [homeOne, workOne])
        let data = try Data(contentsOf: file)
        // A folder in the file's place can neither be read nor replaced.
        try FileManager.default.removeItem(at: file)
        let blocker = file.appendingPathComponent("blocker")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        let store = opened()
        #expect(!store.isAvailable)
        #expect(resolved(store).isEmpty)

        try FileManager.default.removeItem(at: file)
        try data.write(to: file)
        store.reconcile(accounts: [home, work])
        #expect(store.isAvailable)
        #expect(resolved(store) == [homeOne, workOne])

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        store.reconcile(accounts: [home])
        #expect(resolved(store) == [homeOne])
        try FileManager.default.removeItem(at: file)
        store.reconcile(accounts: [home])
        #expect(ServerViewStore(fileURL: file).views.selectedView?.sources == [homeOne])
    }
}
