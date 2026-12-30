import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization

/// Whether the last request of a sync run ended because its connection was dropped: reset, or
/// closed before the whole answer had arrived (`URLError.networkConnectionLost`).
///
/// The client reports that as `AppError.offline`, like a device without a network, and every
/// screen shows it so. For the sync engine they differ: after a real loss of the network the path
/// becomes satisfied again and says so, but a connection can also drop while the path stays
/// satisfied, and then nothing would start the next run before the poll. The engine sets
/// ``observer`` around a run; ``OpenTodoClient`` reports each of its requests to it, also those
/// that a wrapping transport (an encrypted account, the profile check) sends for the run.
///
/// Every other failure to connect (no network, an unknown host, a refused connection) is not one,
/// and neither is an error a paused transport throws itself.
package final class DroppedConnection: Sendable {
    /// Set for the requests made by the current task and the tasks it starts.
    @TaskLocal package static var observer: DroppedConnection?

    private let dropped = Mutex(false)

    package init() {}

    /// `true` while no request ended in another way since.
    package var endedLastRequest: Bool { dropped.withLock { $0 } }

    /// A request got its answer (`nil`) or failed with the transport's `error`.
    func requestEnded(with error: (any Error)?) {
        dropped.withLock { $0 = (error as? URLError)?.code == .networkConnectionLost }
    }
}
