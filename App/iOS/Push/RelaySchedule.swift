#if os(iOS)
import OpenTodoFeatures

/// One writer per enrollment. A failed PUT may already have overwritten the server's
/// previous schedule, so always send the newest plan, even when it moves backwards.
/// After relaunch the coordinator reads back the current pending notifications afresh.
@MainActor
final class RelaySchedule {
    private var latest: ReminderCoverage?
    private var sender: Task<Void, Never>?
    private let send: @MainActor (ReminderCoverage) async throws -> Void
    private let failed: @MainActor (any Error) -> Void
    private let pause: @MainActor (Duration) async throws -> Void
    private var stopped = false

    init(
        send: @escaping @MainActor (ReminderCoverage) async throws -> Void,
        failed: @escaping @MainActor (any Error) -> Void,
        pause: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.send = send
        self.failed = failed
        self.pause = pause
    }

    func submit(_ value: ReminderCoverage) {
        guard !stopped else { return }
        latest = value
        retry()
    }

    func retry() {
        guard !stopped, latest != nil, sender == nil else { return }
        sender = Task {
            defer { sender = nil }
            var backoff = [2, 10, 60].makeIterator()
            while !Task.isCancelled, let report = latest {
                do {
                    try await send(report)
                    if latest == report { latest = nil }
                } catch {
                    guard !stopped else { return }
                    failed(error)
                    guard !stopped, let seconds = backoff.next() else { return }
                    switch error as? RelayClientError {
                    case .network, .http(500...599): break
                    default: return
                    }
                    do { try await pause(.seconds(seconds)) } catch { return }
                }
            }
        }
    }

    func waitUntilIdle() async {
        await sender?.value
    }

    func stop() {
        stopped = true
        sender?.cancel()
        latest = nil
    }
}
#endif
