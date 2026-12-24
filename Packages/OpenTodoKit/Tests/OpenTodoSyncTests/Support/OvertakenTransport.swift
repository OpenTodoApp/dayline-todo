import OpenTodoAPI
import Synchronization

@testable import OpenTodoSync

/// Lets something else happen on the same store while a request is out, for example a run of a second
/// engine (``SyncEngine``, "An overtaken answer").
final class OvertakenTransport: SyncTransport {
    enum Answer: Sendable {
        /// The server answered before that, and the answer arrives late.
        case before
        /// The request reaches the server only after that.
        case after
    }

    private let server: any SyncTransport
    private let answer: Answer
    private let overtaken: Range<Int>
    private let meanwhile: @Sendable () async throws -> Void
    private let count = Mutex(0)

    /// - Parameter overtaken: which requests, counted from 0.
    init(
        _ server: any SyncTransport, answers answer: Answer, overtaken: Range<Int> = 0..<1,
        meanwhile: @escaping @Sendable () async throws -> Void
    ) {
        self.server = server
        self.answer = answer
        self.overtaken = overtaken
        self.meanwhile = meanwhile
    }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        let index = count.withLock { count in
            defer { count += 1 }
            return count
        }
        guard overtaken.contains(index) else { return try await server.exchange(request) }
        if answer == .after { try await meanwhile() }
        let response = try await server.exchange(request)
        if answer == .before { try await meanwhile() }
        return response
    }
}

/// Two runs on one store that both have a request out all the time. Each gets two answers in a row: the
/// first arrives after the other run stored one, the second before the other's next. The server always
/// has more without moving on, and every other answer lists no shared projects.
final class Crossing: Sendable {
    private struct State {
        var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
        var ended: Set<Int> = []
        var turns = [0, 1, 1, 0]
        var answers = 0

        /// The run to answer next, once the other one waits too or has ended.
        mutating func next() -> CheckedContinuation<Void, Never>? {
            guard !waiting.isEmpty, waiting.count + ended.count == 2 else { return nil }
            let turn = turns.removeFirst()
            turns.append(turn)
            answers += 1
            return waiting.removeValue(forKey: turn) ?? waiting.popFirst()?.value
        }
    }

    private struct Line: SyncTransport {
        let run: Int
        let crossing: Crossing

        func exchange(_ request: SyncRequest) async throws -> SyncResponse {
            await crossing.turn(of: run)
            var answer = try await crossing.server.exchange(request)
            if crossing.answers.isMultiple(of: 2) { answer.memberships = [] }
            answer.hasMore = true
            return answer
        }
    }

    private let server: FakeSyncServer
    private let state = Mutex(State())

    init(_ server: FakeSyncServer) { self.server = server }

    var answers: Int { state.withLock { $0.answers } }

    /// The server as run 0 or 1 sees it.
    func line(_ run: Int) -> any SyncTransport { Line(run: run, crossing: self) }

    /// Call it when a run is over. The other one goes on alone.
    func end(_ run: Int) {
        let next = state.withLock { state in
            state.ended.insert(run)
            return state.next()
        }
        next?.resume()
    }

    private func turn(of run: Int) async {
        await withCheckedContinuation { continuation in
            let next = state.withLock { state in
                state.waiting[run] = continuation
                return state.next()
            }
            next?.resume()
        }
    }
}
