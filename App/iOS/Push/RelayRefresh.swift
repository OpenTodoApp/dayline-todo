#if os(iOS)
import UIKit

/// A slow database open or a hung server must not hold the system completion callback.
/// Finish once even if the underlying work ignores cancellation.
@MainActor
final class RelayRefresh {
    private var completion: CheckedContinuation<UIBackgroundFetchResult, Never>?

    static func run(
        limit: Duration = .seconds(24),
        work: @escaping @MainActor () async -> UIBackgroundFetchResult
    ) async -> UIBackgroundFetchResult {
        let run = RelayRefresh()
        return await withCheckedContinuation { continuation in
            run.completion = continuation
            let timer = Task {
                try await Task.sleep(for: limit)
                run.finish(.failed)
            }
            let operation = Task {
                let value = await work()
                timer.cancel()
                run.finish(value)
            }
            run.operation = operation
        }
    }

    private var operation: Task<Void, Never>?

    private func finish(_ result: UIBackgroundFetchResult) {
        operation?.cancel()
        operation = nil
        completion?.resume(returning: result)
        completion = nil
    }
}
#endif
