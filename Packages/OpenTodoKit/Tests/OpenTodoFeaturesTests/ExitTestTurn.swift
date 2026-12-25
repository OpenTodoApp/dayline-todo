#if os(macOS) || os(Linux)
import Foundation
import Testing

/// Lets one exit test at a time have a process of its own.
///
/// While that process runs, Testing reads its output and its events with `fread`, each on a thread that Swift's
/// tasks share. There is one such thread per processor. Two exit tests at once hold all four of a CI runner, and
/// until one of the processes ends no other test goes on and no time limit is reported.
@MainActor
enum ExitTestTurn {
    private static var isTaken = false
    private static var waiting: [CheckedContinuation<Void, Never>] = []

    static func take(_ run: @MainActor () async throws -> ExitTest.Result) async throws -> ExitTest.Result {
        if isTaken {
            // Whoever ends its turn hands it on, so it stays taken.
            await withCheckedContinuation { waiting.append($0) }
        }
        isTaken = true
        defer {
            if waiting.isEmpty { isTaken = false } else { waiting.removeFirst().resume() }
        }
        return try await run()
    }

    /// For the body of an exit test: ends its process with `SIGALRM` if it still runs after `seconds`, the time limit
    /// of its suite. That limit cancels tasks, which ends neither the process nor a read that waits for it. The exit
    /// test then fails with the signal instead of never ending.
    nonisolated static func endProcess(after seconds: UInt32) { _ = alarm(seconds) }
}
#endif
