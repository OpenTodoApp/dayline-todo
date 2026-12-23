import Synchronization

/// One exchange of an account that is not open, for everybody who waits for it. It goes on until
/// the last of them is cancelled, so a background run whose time is over never ends the one a
/// notification's button waits for.
final class SharedExchange: Sendable {
    /// How many wait; `nil` once it ended or was given up. Nobody can join it then.
    private final class Callers: Sendable {
        private let count = Mutex<Int?>(0)

        func enter() -> Bool {
            count.withLock { count in
                guard let waiting = count else { return false }
                count = waiting + 1
                return true
            }
        }

        /// - Returns: `true` for the last one.
        func leave() -> Bool {
            count.withLock { count in
                guard let waiting = count else { return false }
                count = waiting > 1 ? waiting - 1 : nil
                return waiting <= 1
            }
        }

        func end() { count.withLock { $0 = nil } }
    }

    let task: Task<Void, Never>
    private let callers: Callers

    init(_ target: SyncTarget) {
        let callers = Callers()
        self.callers = callers
        task = Task {
            await target.refresh(false)
            callers.end()
        }
    }

    /// Counts the caller in, which then has to ``wait()``. `false` when it came too late.
    func enter() -> Bool { callers.enter() }

    func wait() async {
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            if callers.leave() { task.cancel() }
        }
    }
}
