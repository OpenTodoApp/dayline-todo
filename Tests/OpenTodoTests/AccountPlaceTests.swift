#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// What the account control, the lists and VoiceOver say about the open server and workspace.
@MainActor
@Suite("Account place")
struct AccountPlaceTests {
    private let team = Workspace(id: "team", name: "Team")

    @Test("One server and one workspace: no name, and the control opens Settings")
    func single() {
        let place = AccountPlace(address: "tasks.example.test")
        #expect(!place.offersMenu)
        #expect(place.name == nil)
        #expect(place.title == nil)
        #expect(place.leavesRoom(for: "Wednesday, September 30", at: .xxxLarge))
    }

    @Test("Several workspaces on one server: the workspace, with the address below it")
    func workspaces() {
        let place = AccountPlace(workspace: team, address: "tasks.example.test")
        #expect(place.offersMenu)
        #expect(place.name == "Team")
        #expect(place.title == "Team")
        #expect(place.detail == "tasks.example.test")
    }

    @Test("Several servers with one workspace each: the server, with its address below it")
    func servers() {
        let place = AccountPlace(server: "Home", address: "home.example.test")
        #expect(place.offersMenu)
        #expect(place.name == "Home")
        #expect(place.detail == "home.example.test")
        // Without a name of its own the server is called by its address, which isn't repeated.
        #expect(AccountPlace(server: "home.example.test", address: "home.example.test").detail == nil)
    }

    @Test("Several servers and workspaces: both, the server first")
    func both() {
        let place = AccountPlace(server: "Home", workspace: team, address: "home.example.test")
        #expect(place.name == "Home · Team")
        #expect(place.title == "Home")
        #expect(place.detail == "Team")
    }

    @Test("The date is shortened before a name is cut off")
    func room() {
        let place = AccountPlace(server: "Home", workspace: team)
        #expect(place.leavesRoom(for: "Friday, May 1", at: .large))
        #expect(!place.leavesRoom(for: "Wednesday, September 30, 2026", at: .large))
        #expect(!place.leavesRoom(for: "Friday, May 1", at: .xLarge))
    }

    @Test("A sync problem or another server's sign-in puts the dot on the account")
    func attention() {
        let place = AccountPlace(server: "Home")
        #expect(!place.needsAttention(hasSyncProblem: false))
        #expect(place.needsAttention(hasSyncProblem: true))
        #expect(AccountPlace(server: "Home", needSignIn: ["Club"]).needsAttention(hasSyncProblem: false))
    }

    @Test("Without a session there is no server to name, only the workspace")
    func withoutSession() async throws {
        let workspaces = [Workspace(id: "default", name: "Personal", isDefault: true), team]
        let selection = WorkspaceSelection(account: "test", store: InMemoryWorkspaceChoiceStore())
        let lists = TaskLists(
            repository: WorkspaceScopedRepository(
                base: FixtureRepository(projects: [], tasks: [], workspaces: workspaces), selection: selection))
        let running = Task { await lists.workspaces.run() }
        defer { running.cancel() }
        for _ in 0..<200 where !lists.workspaces.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        let place = AccountPlace(account: nil, accounts: nil, workspaces: lists.workspaces)
        #expect(place.server == nil)
        #expect(place.workspace?.id == "default")
        #expect(place.offersMenu)
        #expect(place.needSignIn.isEmpty)
    }
}

/// Which window says that another server or workspace is open, and how (`SwitchNotice`).
@MainActor
@Suite("Switch notice")
struct SwitchNoticeTests {
    /// Records what a notice announces.
    @MainActor
    private final class Window {
        let notice = SwitchNotice(settling: .milliseconds(20), duration: .milliseconds(150))
        private(set) var announced: [String] = []

        init(isInUse: Bool) {
            notice.isInUse = { isInUse }
            notice.announce = { [weak self] in self?.announced.append($0) }
        }

        func settle(until condition: () -> Bool) async throws {
            for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    @Test("The window in use announces the switch and shows nothing")
    func windowInUse() async throws {
        let window = Window(isInUse: true)
        window.notice.serverChanged(to: "Home")
        try await window.settle { !window.announced.isEmpty }
        #expect(window.announced.count == 1)
        #expect(window.announced.first?.contains("Home") == true)
        #expect(window.notice.shown == nil)
    }

    @Test("Another window shows it for a moment and announces nothing")
    func otherWindow() async throws {
        let window = Window(isInUse: false)
        window.notice.serverChanged(to: "Home")
        try await window.settle { window.notice.shown != nil }
        #expect(window.notice.shown == "Home")
        #expect(window.announced.isEmpty)
        try await window.settle { window.notice.shown == nil }
        #expect(window.notice.shown == nil)
    }

    @Test("A window in the background keeps it until it is on screen")
    func windowInTheBackground() async throws {
        let window = Window(isInUse: false)
        window.notice.isOnScreen = false
        window.notice.serverChanged(to: "Home")
        try await window.settle { window.notice.shown != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(window.notice.shown == "Home")
        window.notice.isOnScreen = true
        try await window.settle { window.notice.shown == nil }
        #expect(window.notice.shown == nil)
    }

    @Test("A server that opens in another of its workspaces is one switch")
    func serverThenWorkspace() async throws {
        let window = Window(isInUse: true)
        window.notice.workspaceChanged(to: "Old")
        window.notice.serverChanged(to: "Home")
        window.notice.workspaceChanged(to: "Team")
        try await window.settle { !window.announced.isEmpty }
        try await Task.sleep(for: .milliseconds(60))
        #expect(window.announced.count == 1)
        #expect(window.announced.first?.contains("Home · Team") == true)
        #expect(window.announced.first?.contains("Old") == false)
    }

    @Test("A tap puts the notice away")
    func dismissed() async throws {
        let window = Window(isInUse: false)
        window.notice.workspaceChanged(to: "Team")
        try await window.settle { window.notice.shown != nil }
        window.notice.dismiss()
        #expect(window.notice.shown == nil)
    }
}

/// What covers the shell's lists from the account menu, the sidebar and the menu bar.
@MainActor
@Suite("Shell sheets")
struct ShellSheetsTests {
    @Test("Every sheet covers the lists, and a request from outside closes all of them")
    func presenting() {
        let sheets = ShellSheets()
        #expect(!sheets.isPresenting)
        sheets.showSettings(.account)
        #expect(sheets.settings?.page == .account)
        #expect(sheets.isPresenting)
        sheets.dismissAll()
        #expect(!sheets.isPresenting)
        sheets.showsCombinedLists = true
        #expect(sheets.isPresenting)
        sheets.dismissAll()
        sheets.editsSidebar = true
        #expect(sheets.isPresenting)
        sheets.dismissAll()
        #expect(!sheets.isPresenting)
    }

    @Test("Settings opens anew for each request, from its first page or from one page")
    func settings() {
        let sheets = ShellSheets()
        sheets.showSettings()
        let first = sheets.settings?.id
        #expect(sheets.settings?.page == nil)
        sheets.showSettings(.appearance)
        #expect(sheets.settings?.id != first)
        #expect(sheets.settings?.page == .appearance)
    }

    @Test("Without an account no row of the lists offers Combined Lists")
    func combinedListsRow() {
        #expect(!SidebarPreferences.shared.hasCombinedListsRow(in: nil))
    }
}
#endif
