import Foundation
import OpenTodoCredentials
@testable import OpenTodoFeatures
import OpenTodoModel
import Testing

/// The saved view editor (issue #58): what blocks a swipe, what can be saved, and that a
/// refused save is reported instead of closing the editor over the text.
@Suite("Combined view draft")
@MainActor
final class CombinedViewDraftTests {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    private let home: StoredAccount
    private let work: StoredAccount
    /// The same workspace ID on both servers.
    private let homeOne = WorkspaceRef("one", owner: .account(AccountID(rawValue: "home")))
    private let homeTwo = WorkspaceRef("two", owner: .account(AccountID(rawValue: "home")))
    private let workOne = WorkspaceRef("one", owner: .account(AccountID(rawValue: "work")))

    init() throws {
        home = try Self.account("home")
        work = try Self.account("work")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func account(_ id: String) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: "Alex", userID: "user-of-\(id)", encryptionEnabled: false),
            signedInAt: Date(timeIntervalSince1970: 0))
    }

    private func makeStore() -> ServerViewStore {
        let store = ServerViewStore(fileURL: nil)
        store.reconcile(accounts: [home, work])
        return store
    }

    /// A stored view with one workspace on each server, selected.
    private func savedView(in store: ServerViewStore) throws -> WorkspaceViews.Saved {
        store.save(name: "Both", sources: [homeOne, workOne])
        return try #require(store.views.selectedView)
    }

    @Test("A new draft blocks the swipe from the first letter or workspace")
    func newDraftIsEdited() {
        var draft = CombinedViewDraft(nil)
        #expect(!draft.isEdited)
        draft.name = "W"
        #expect(draft.isEdited)
        draft.name = ""
        #expect(!draft.isEdited)
        draft.sources.insert(homeOne)
        #expect(draft.isEdited)
        draft.sources.remove(homeOne)
        #expect(!draft.isEdited)
    }

    @Test("An existing view blocks the swipe while its name or workspaces differ")
    func existingDraftIsEdited() throws {
        var draft = CombinedViewDraft(try savedView(in: makeStore()))
        #expect(!draft.isEdited)
        draft.name = "Both of them"
        #expect(draft.isEdited)
        draft.name = "Both"
        #expect(!draft.isEdited)
        draft.sources.remove(workOne)
        #expect(draft.isEdited)
        draft.sources.insert(workOne)
        #expect(!draft.isEdited)
    }

    @Test("Save needs a name and a workspace on a server that is still there")
    func canSave() {
        var draft = CombinedViewDraft(nil)
        draft.name = "  "
        draft.sources = [workOne]
        #expect(!draft.canSave(on: [home, work]))
        draft.name = "Work"
        #expect(draft.canSave(on: [home, work]))
        #expect(!draft.canSave(on: [home]))
        draft.sources = [homeOne, workOne]
        #expect(draft.canSave(on: [home]))
        draft.sources = []
        #expect(!draft.canSave(on: [home, work]))
    }

    @Test("A new view and a changed one are saved, selected and reported")
    func saves() throws {
        let store = makeStore()
        var draft = CombinedViewDraft(nil)
        draft.name = " Weekend "
        draft.sources = [homeOne]
        #expect(draft.save(in: store))
        let saved = try #require(store.views.selectedView)
        #expect(saved.name == "Weekend")

        store.select(.all)
        var change = CombinedViewDraft(saved)
        change.sources = [workOne]
        #expect(change.save(in: store))
        #expect(store.views.saved.count == 1)
        #expect(store.views.selectedView?.id == saved.id)
        #expect(store.views.selectedView?.sources == [workOne])

        // Saving without a change is no failure.
        #expect(CombinedViewDraft(store.views.selectedView).save(in: store))
    }

    @Test("Only the workspaces of a server that is gone are left out")
    func savesWhatIsLeft() {
        let store = makeStore()
        store.reconcile(accounts: [home])
        var draft = CombinedViewDraft(nil)
        draft.name = "Both"
        draft.sources = [homeOne, workOne]
        #expect(draft.save(in: store))
        #expect(store.views.selectedView?.sources == [homeOne])
    }

    @Test("A view removed in another window is not recreated, and the editor learns of it")
    func removedView() throws {
        let store = makeStore()
        var draft = CombinedViewDraft(try savedView(in: store))
        draft.name = "Renamed"
        store.remove(try #require(draft.original?.id))
        #expect(!draft.save(in: store))
        #expect(store.views.saved.isEmpty)

        // Another selected view of the same name is not this one.
        store.save(name: "Renamed", sources: [homeOne])
        #expect(!draft.save(in: store))
    }

    @Test("A new view without any server left is refused, also next to one of the same name")
    func refusedSources() {
        let store = makeStore()
        store.save(name: "Work", sources: [workOne])
        store.reconcile(accounts: [home])
        var draft = CombinedViewDraft(nil)
        draft.name = "Work"
        draft.sources = [workOne]
        #expect(!draft.save(in: store))
        #expect(store.views.saved.count == 1)
    }

    @Test("A damaged file refuses the save and stays as it is")
    func unreadableStore() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("server-views.json")
        try Data("damaged".utf8).write(to: file)
        let store = ServerViewStore(fileURL: file)
        store.reconcile(accounts: [home, work])
        var draft = CombinedViewDraft(nil)
        draft.name = "Weekend"
        draft.sources = [homeOne]
        #expect(!draft.save(in: store))
        #expect(try Data(contentsOf: file) == Data("damaged".utf8))
    }

    @Test("A chosen workspace that its server no longer lists stays visible, new choices included")
    func missingSources() throws {
        var draft = CombinedViewDraft(try savedView(in: makeStore()))
        draft.sources.insert(homeTwo)
        let owner = RouteOwner.account(home.id)
        let workspace = Workspace(id: "one", name: "One", isDefault: true, role: "owner")
        let current = CombinedServer(owner: owner, groups: [WorkspaceGroup(workspace: workspace, tasks: [])])
        #expect(draft.missing(from: current, of: owner) == [homeTwo])
        // A failed read lists nothing. The other server's choice is not mentioned here.
        #expect(draft.missing(from: CombinedServer(owner: owner), of: owner) == [homeOne, homeTwo])
        // Switched off: a new choice goes, one of the stored view can be switched on again.
        draft.sources = []
        #expect(draft.missing(from: CombinedServer(owner: owner), of: owner) == [homeOne])
    }
}
