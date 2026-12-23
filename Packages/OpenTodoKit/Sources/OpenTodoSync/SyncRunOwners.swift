import Foundation
import Synchronization

/// Who a queued or running sync run is for (audit R3; ``SyncEngine``, "Who a run is for").
///
/// - A **caller** of ``SyncEngine/sync(manual:)`` or
///   ``SyncEngine/syncFollowingContinuations(manual:)`` owns the run it waits for until it
///   returns or its task is cancelled. One that follows continuations also owns the rest of
///   a yielded run: the run queued after it carries it as an owner from the start.
/// - The **engine** owns the runs it starts for its own reasons (a trigger, the debounce, a
///   retry, the rest of a yielded run) until ``SyncEngine/cancelScheduledRuns()``.
///
/// A run left without an owner is abandoned: its task is cancelled, which cancels the
/// request on the wire and stops the run at its next safe point, and nobody can join it any
/// more. The owners are kept behind a lock instead of on the engine's actor, so a caller's
/// cancellation handler gives its runs up at once, on whatever thread cancels the caller.
final class SyncRunOwners: Sendable {
    /// How a run is claimed.
    enum Claim: Sendable {
        /// A caller, by its token; `follows` when it stays with the runs queued after a
        /// yielded one.
        case caller(UUID, follows: Bool)
        /// The engine itself.
        case engine
    }

    private struct Run {
        var task: Task<SyncRunReport, Never>
        var callers: Set<UUID> = []
        /// The callers that stay with the runs queued after this one.
        var followers: Set<UUID> = []
        var engine = false

        var isOwned: Bool { !callers.isEmpty || engine }

        mutating func add(_ claim: Claim) {
            switch claim {
            case let .caller(token, follows):
                callers.insert(token)
                if follows { followers.insert(token) }
            case .engine:
                engine = true
            }
        }

        /// Adds the followers of `source` as owners that follow.
        mutating func carry(_ source: Run?) {
            guard let source else { return }
            callers.formUnion(source.followers)
            followers.formUnion(source.followers)
        }
    }

    private let runs = Mutex<[UUID: Run]>([:])

    /// A new run with its first owners, and the followers of the run `followersOf`, if any,
    /// read in the same step (a follower that leaves meanwhile is never carried). A run that
    /// ends up without an owner is cancelled at once and cannot be joined.
    func register(
        _ id: UUID, task: Task<SyncRunReport, Never>, claims: [Claim], followersOf source: UUID? = nil
    ) {
        let owned = runs.withLock { runs -> Bool in
            var run = Run(task: task)
            for claim in claims { run.add(claim) }
            run.carry(source.flatMap { runs[$0] })
            guard run.isOwned else { return false }
            runs[id] = run
            return true
        }
        if !owned { task.cancel() }
    }

    /// Adds owners to a run that has not ended, with the followers of `followersOf`; `false`
    /// (and nothing added) when the run ended or was abandoned: it cannot be joined.
    func claim(_ id: UUID, _ claims: [Claim], followersOf source: UUID? = nil) -> Bool {
        runs.withLock { runs in
            guard var run = runs[id] else { return false }
            for claim in claims { run.add(claim) }
            run.carry(source.flatMap { runs[$0] })
            runs[id] = run
            return true
        }
    }

    /// Whether some caller stays with the runs queued after `id`.
    func isFollowed(_ id: UUID) -> Bool {
        runs.withLock { !($0[id]?.followers.isEmpty ?? true) }
    }

    /// The caller gives up every run it owns; those left without an owner are cancelled.
    func withdraw(_ token: UUID) {
        abandon { run in
            run.callers.remove(token)
            run.followers.remove(token)
        }
    }

    /// The engine gives up the runs it owns; those left without an owner are cancelled.
    /// - Returns: whether a run was cancelled.
    @discardableResult
    func releaseEngine() -> Bool {
        abandon { $0.engine = false }
    }

    /// The run ended.
    func finished(_ id: UUID) {
        runs.withLock { _ = $0.removeValue(forKey: id) }
    }

    /// The callers and whether the engine owns the run, while it has not ended (tests).
    func owners(of id: UUID) -> (callers: Int, engine: Bool)? {
        runs.withLock { runs in runs[id].map { ($0.callers.count, $0.engine) } }
    }

    /// Applies `change` to every run and removes those it left without an owner; their tasks
    /// are cancelled outside the lock (a cancellation handler may run synchronously).
    /// - Returns: whether there were any.
    @discardableResult
    private func abandon(_ change: (inout Run) -> Void) -> Bool {
        let abandoned = runs.withLock { runs -> [Task<SyncRunReport, Never>] in
            var abandoned: [Task<SyncRunReport, Never>] = []
            for id in Array(runs.keys) {
                guard var run = runs[id] else { continue }
                change(&run)
                if run.isOwned {
                    runs[id] = run
                } else {
                    runs[id] = nil
                    abandoned.append(run.task)
                }
            }
            return abandoned
        }
        for task in abandoned { task.cancel() }
        return !abandoned.isEmpty
    }
}
