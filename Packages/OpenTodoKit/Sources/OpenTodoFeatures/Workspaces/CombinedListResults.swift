import Foundation

/// What the servers of a combined list answered, and how much of it may stay on screen while
/// they are read again (issue #58).
///
/// - A refresh keeps each server's rows until that server answers, so the list keeps its
///   position and focus.
/// - The rows of a server that signed out, changed or left are hidden by the next lookup, not
///   by the next answer. The other servers keep theirs.
/// - A list never starts with the rows of another one. Only a changed search text keeps the
///   earlier matches until the first server answers.
public struct CombinedListResults: Sendable {
    /// One reading of one list on these servers.
    public struct Request: Equatable, Sendable {
        public let list: CombinedTaskList
        public let servers: [StoredAccount]
        /// The open account. Its rows are live, all others are local copies.
        public let active: RouteOwner?
        /// A new value reads the same list again.
        public let refresh: UUID

        public init(list: CombinedTaskList, servers: [StoredAccount], active: RouteOwner?, refresh: UUID) {
            self.list = list
            self.servers = servers
            self.active = active
            self.refresh = refresh
        }
    }

    private struct Answer: Sendable {
        let request: Request
        let server: StoredAccount
        let result: CombinedServer
    }

    private var answers: [RouteOwner: Answer] = [:]

    public init() {}

    /// Drops everything `request` may not show. Call it before reading.
    public mutating func prepare(for request: Request) {
        answers = answers.filter { Self.mayShow($0.value, in: request) }
    }

    /// Keeps an answer to `request`, unless `current` asks for something else by now.
    public mutating func receive(
        _ result: CombinedServer, from owner: RouteOwner, for request: Request, current: Request
    ) {
        guard request == current,
            let server = request.servers.first(where: { RouteOwner.account($0.id) == owner })
        else { return }
        // Matches for two search texts never stand side by side.
        answers = answers.filter { $0.value.request.list == request.list }
        answers[owner] = Answer(request: request, server: server, result: result)
    }

    /// What may be on screen for `server`, also while it is read again. `nil` until it has
    /// answered.
    public func shown(for server: StoredAccount, in request: Request) -> CombinedServer? {
        guard let answer = answers[.account(server.id)], answer.server == server,
            Self.mayShow(answer, in: request)
        else { return nil }
        return answer.result
    }

    /// Whether ``shown(for:in:)`` answers exactly this list, search text included. Until then
    /// an empty result says nothing about the text in the search field.
    public func hasAnswered(_ server: StoredAccount, listOf request: Request) -> Bool {
        shown(for: server, in: request) != nil && answers[.account(server.id)]?.request.list == request.list
    }

    /// The answer to this very reading, for a choice that must not rest on an earlier one.
    public func answer(of server: StoredAccount, to request: Request) -> CombinedServer? {
        guard let answer = answers[.account(server.id)], answer.server == server, answer.request == request
        else { return nil }
        return answer.result
    }

    private static func mayShow(_ answer: Answer, in request: Request) -> Bool {
        guard answer.request.active == request.active, request.servers.contains(answer.server) else { return false }
        if case .search = answer.request.list, case .search = request.list { return true }
        return answer.request.list == request.list
    }
}
