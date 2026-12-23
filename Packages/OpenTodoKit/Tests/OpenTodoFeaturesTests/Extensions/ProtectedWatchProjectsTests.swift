import Foundation
import OpenTodoFeatures
import OpenTodoModel
import Synchronization
import Testing

/// The projects an encrypted account shows on the Watch (issue #81): their IDs and nothing else,
/// in the account's own folder.
@Suite("Encrypted account: projects for the Watch")
struct ProtectedWatchProjectsTests {
    private final class MemoryStore: ServerFavoritesStore {
        struct Failure: Error {}

        private let state: Mutex<(data: Data?, fails: Bool)>

        init(_ text: String? = nil) {
            state = Mutex((text.map { Data($0.utf8) }, false))
        }

        var text: String? { state.withLock { $0.data.map { String(decoding: $0, as: UTF8.self) } } }

        func setFails(_ fails: Bool) { state.withLock { $0.fails = fails } }

        func load() throws -> Data? {
            try state.withLock { state in
                if state.fails { throw Failure() }
                return state.data
            }
        }

        func save(_ data: Data) throws {
            try state.withLock { state in
                if state.fails { throw Failure() }
                state.data = data
            }
        }
    }

    @Test("In the order they were turned on; only their IDs are stored")
    func order() {
        let store = MemoryStore()
        let projects = ProtectedWatchProjects(store: store)
        #expect(projects.chosen.isEmpty)
        #expect(projects.set("p2", isOn: true) == ["p2"])
        #expect(projects.set("p1", isOn: true) == ["p2", "p1"])
        #expect(store.text == #"["p2","p1"]"#)
        #expect(projects.set("p2", isOn: false) == ["p1"])
        #expect(projects.set("p2", isOn: false) == ["p1"], "Off already")
        #expect(ProtectedWatchProjects(store: store).chosen == ["p1"])
    }

    @Test("Damaged data reads as no project, and a new choice replaces it")
    func damaged() {
        let store = MemoryStore("{")
        let projects = ProtectedWatchProjects(store: store)
        #expect(projects.chosen.isEmpty)
        #expect(projects.set("p1", isOn: true) == ["p1"])
        #expect(projects.chosen == ["p1"])
    }

    @Test("While the choice cannot be read, none is shown and it is not overwritten")
    func unreadable() {
        let store = MemoryStore(#"["p1"]"#)
        let projects = ProtectedWatchProjects(store: store)
        store.setFails(true)
        #expect(projects.chosen.isEmpty)
        #expect(projects.set("p2", isOn: true).isEmpty)
        store.setFails(false)
        #expect(projects.chosen == ["p1"])
    }

    @Test("One file in the account's folder; another account and a signed-out session have none")
    func folder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let home = AccountDataFolder(url: root.appendingPathComponent("home", isDirectory: true))
        let work = AccountDataFolder(url: root.appendingPathComponent("work", isDirectory: true))
        ProtectedWatchProjects(folder: home).set("p1", isOn: true)
        #expect(ProtectedWatchProjects(folder: home).chosen == ["p1"])
        #expect(ProtectedWatchProjects(folder: work).chosen.isEmpty)
        #expect(home.watchProjects.path.hasPrefix(home.url.path + "/"))
        #expect(try String(contentsOf: home.watchProjects, encoding: .utf8) == #"["p1"]"#)

        // Sign-out deletes the folder.
        try FileManager.default.removeItem(at: home.url)
        #expect(ProtectedWatchProjects(folder: home).chosen.isEmpty)
        let none = ProtectedWatchProjects(folder: nil)
        #expect(none.set("p1", isOn: true).isEmpty)
        #expect(none.chosen.isEmpty)
    }
}
