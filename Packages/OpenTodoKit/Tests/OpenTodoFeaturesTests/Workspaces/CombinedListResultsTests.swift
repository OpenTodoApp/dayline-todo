import Foundation
import OpenTodoCredentials
@testable import OpenTodoFeatures
import OpenTodoModel
import Testing

/// What a combined list shows while its servers are read again (issue #58). Both servers use
/// the same workspace and task IDs.
@Suite("Combined list results")
struct CombinedListResultsTests {
    private static let team = Workspace(id: "team", name: "Team", role: "owner")
    private static let personal = Workspace(id: "personal", name: "Personal", isDefault: true, role: "owner")

    private let a: StoredAccount
    private let b: StoredAccount

    init() throws {
        a = try Self.account("a")
        b = try Self.account("b")
    }

    private static func account(_ id: String) throws -> StoredAccount {
        StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                accountName: "Alex", userID: "user-of-\(id)", encryptionEnabled: false),
            signedInAt: Date(timeIntervalSince1970: 0))
    }

    private func owner(_ server: StoredAccount) -> RouteOwner { .account(server.id) }

    private func request(
        _ list: CombinedTaskList = .inbox, servers: [StoredAccount]? = nil, active: StoredAccount? = nil
    ) -> CombinedListResults.Request {
        .init(list: list, servers: servers ?? [a, b], active: owner(active ?? a), refresh: UUID())
    }

    /// One task named `title` in each of `workspaces`.
    private func answer(
        _ title: String, from server: StoredAccount, in workspaces: [Workspace] = [Self.team]
    ) -> CombinedServer {
        CombinedServer(
            owner: owner(server),
            groups: workspaces.map { workspace in
                let task = TaskItem(
                    id: TaskID("task-\(workspace.id.rawValue)"), title: title, workspaceID: workspace.id,
                    createdAt: Date(timeIntervalSince1970: 0))
                return WorkspaceGroup(workspace: workspace, tasks: [task])
            })
    }

    /// Both servers have answered `request`.
    private func loaded(_ request: CombinedListResults.Request) -> CombinedListResults {
        var results = CombinedListResults()
        results.receive(answer("Old A", from: a), from: owner(a), for: request, current: request)
        results.receive(answer("Old B", from: b), from: owner(b), for: request, current: request)
        return results
    }

    private func titles(
        _ server: StoredAccount, _ results: CombinedListResults, _ request: CombinedListResults.Request
    ) -> [String]? {
        results.shown(for: server, in: request)?.sources.flatMap(\.tasks).map(\.title)
    }

    @Test("A refresh keeps the rows and their identity until each server answers")
    func refresh() {
        let first = request()
        var results = loaded(first)
        let before = results.shown(for: b, in: first)?.sources

        let second = request()
        results.prepare(for: second)
        #expect(titles(a, results, second) == ["Old A"])
        #expect(titles(b, results, second) == ["Old B"])

        results.receive(answer("New A", from: a), from: owner(a), for: second, current: second)
        #expect(titles(a, results, second) == ["New A"])
        #expect(titles(b, results, second) == ["Old B"])
        let after = results.shown(for: b, in: second)?.sources
        #expect(after?.map(\.id) == before?.map(\.id))
        #expect(after?.flatMap(\.tasks).map(\.id) == before?.flatMap(\.tasks).map(\.id))
    }

    @Test("Rows kept through a refresh are no capture destination until their server answers")
    func destinationsWaitForTheAnswer() {
        let first = request()
        var results = loaded(first)
        #expect(results.answer(of: b, to: first) != nil)

        let second = request()
        results.prepare(for: second)
        results.receive(answer("New A", from: a), from: owner(a), for: second, current: second)
        #expect(results.answer(of: a, to: second) != nil)
        #expect(results.shown(for: b, in: second) != nil)
        #expect(results.answer(of: b, to: second) == nil)
    }

    @Test("A workspace that a refresh no longer finds goes with the answer, on its server only")
    func revokedWorkspace() {
        let first = request()
        var results = CombinedListResults()
        for server in [a, b] {
            results.receive(
                answer("Task", from: server, in: [Self.personal, Self.team]), from: owner(server), for: first,
                current: first)
        }
        let second = request()
        results.prepare(for: second)
        results.receive(
            answer("Task", from: a, in: [Self.personal]), from: owner(a), for: second, current: second)
        #expect(results.shown(for: a, in: second)?.sources.map(\.id.value) == [Self.personal.id])
        #expect(results.shown(for: b, in: second)?.sources.map(\.id.value) == [Self.personal.id, Self.team.id])
    }

    @Test("A read that fails during a refresh takes the old rows away")
    func failedRead() {
        var results = loaded(request())
        let second = request()
        results.prepare(for: second)
        results.receive(CombinedServer(owner: owner(a)), from: owner(a), for: second, current: second)
        #expect(results.shown(for: a, in: second)?.isUnavailable == true)
        #expect(titles(b, results, second) == ["Old B"])
    }

    enum Loss: CaseIterable, Sendable {
        case signedOut, needsSignIn, otherUser
    }

    @Test(
        "A server that lost access is hidden before anything is read again; the other keeps its rows",
        arguments: Loss.allCases)
    func lostServer(_ loss: Loss) {
        let first = request()
        var results = loaded(first)
        var changed = a
        switch loss {
        case .signedOut: break
        case .needsSignIn: changed.status = .tokenRejected
        case .otherUser: changed.account.userID = "another"
        }
        let second = request(servers: loss == .signedOut ? [b] : [changed, b])
        // The view updates before the new read starts, so without `prepare(for:)`.
        #expect(titles(a, results, second) == nil)
        #expect(titles(changed, results, second) == nil)
        #expect(titles(b, results, second) == ["Old B"])

        // Rows from before the loss don't come back with the access.
        results.prepare(for: second)
        #expect(titles(a, results, first) == nil)
        #expect(titles(b, results, first) == ["Old B"])
    }

    @Test("Another open account hides every row: what was live is a local copy now")
    func otherActiveAccount() {
        let results = loaded(request())
        let second = request(active: b)
        #expect(titles(a, results, second) == nil)
        #expect(titles(b, results, second) == nil)
    }

    @Test(
        "Another list never starts with the rows of the one before it",
        arguments: [
            (.inbox, .today), (.today, .upcoming), (.inbox, .search("old")), (.search("old"), .inbox),
        ] as [(CombinedTaskList, CombinedTaskList)])
    func otherList(_ before: CombinedTaskList, _ after: CombinedTaskList) {
        var results = loaded(request(before))
        let second = request(after)
        #expect(titles(a, results, second) == nil)
        results.prepare(for: second)
        results.receive(answer("New A", from: a), from: owner(a), for: second, current: second)
        #expect(titles(a, results, second) == ["New A"])
        #expect(titles(b, results, second) == nil)
    }

    @Test("Typing keeps the earlier matches until the first answer, and never mixes two texts")
    func searchText() {
        let first = request(.search("old"))
        var results = loaded(first)
        #expect(results.hasAnswered(a, listOf: first))

        let second = request(.search("old b"))
        results.prepare(for: second)
        #expect(titles(a, results, second) == ["Old A"])
        // Their emptiness would say nothing about the new text.
        #expect(!results.hasAnswered(a, listOf: second))

        results.receive(answer("Match", from: b), from: owner(b), for: second, current: second)
        #expect(results.hasAnswered(b, listOf: second))
        #expect(titles(b, results, second) == ["Match"])
        #expect(titles(a, results, second) == nil)
    }

    @Test("A refreshed search still counts as answered")
    func refreshedSearch() {
        let results = loaded(request(.search("old")))
        #expect(results.hasAnswered(a, listOf: request(.search("old"))))
    }

    @Test("A late answer to an abandoned request changes nothing")
    func lateAnswers() {
        let first = request()
        var changed = a
        changed.status = .tokenRejected
        for current in [request(), request(.today), request(servers: [changed, b]), request(active: b)] {
            var results = loaded(first)
            results.prepare(for: current)
            let before = titles(b, results, current)
            results.receive(answer("Late", from: b), from: owner(b), for: first, current: current)
            #expect(titles(b, results, current) == before)
            #expect(titles(a, results, current) != ["Late"])
        }
    }

    @Test("An answer from a server that was not asked is ignored")
    func strangerAnswers() {
        let only = request(servers: [a])
        var results = CombinedListResults()
        results.receive(answer("B", from: b), from: owner(b), for: only, current: only)
        #expect(results.shown(for: b, in: only) == nil)
        #expect(results.shown(for: b, in: request()) == nil)
    }
}
