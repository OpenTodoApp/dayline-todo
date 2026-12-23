import Foundation
import Observation
import OpenTodoWatchBridge

/// The Watch's connection to the iPhone, as the Today model sees it.
///
/// The app uses ``WatchConnectivityLink`` (Watch/Connectivity); the Debug-only prototype
/// and the previews use ``SimulatedPhoneLink``. The model's ``WatchTodayStore`` decides
/// what to send and what a message means; a link only carries messages.
@MainActor
protocol WatchPhoneLink: AnyObject {
    /// Whether the iPhone can be reached right now. Changes are queued either way.
    var isPhoneReachable: Bool { get }
    /// Called on the main actor for every message from the iPhone (snapshots, acks, and
    /// messages of another schema version), including the last application context
    /// received before this launch.
    var inboundHandler: (@MainActor (WatchInbound) -> Void)? { get set }
    /// Called on the main actor when the link becomes ready to send, and whenever the
    /// iPhone becomes reachable or unreachable. The model then sends its whole queue.
    var reachabilityHandler: (@MainActor (Bool) -> Void)? { get set }
    /// Sends a batch of commands, oldest first: as an immediate message when the iPhone
    /// is reachable, and through the queued channel when ``WatchDelivery/needsGuaranteedDelivery``.
    func send(_ delivery: WatchDelivery)
    /// Asks the iPhone for the latest snapshot, as an immediate message only: a queued
    /// request would be answered long after the next snapshot came anyway.
    func requestSnapshot(_ request: WatchSnapshotRequest)

    // The tasks of an encrypted account (issue #81), ``WatchProtectedModel``.

    /// Called on the main actor when the iPhone says that the account locked or unlocked.
    var noticeHandler: (@MainActor (ProtectedWatchNotice) -> Void)? { get set }
    /// Asks the iPhone, as an immediate message, and waits for the reply to it; `nil` when none
    /// comes in time or the iPhone is not reachable. Neither the question nor the reply may take
    /// a channel the system keeps on disk.
    func ask(_ request: ProtectedWatchRequest) async -> ProtectedWatchReply?
    /// Takes back every batch of ``send(_:)`` the system still holds for later: its words must
    /// not stay there once the account is encrypted. The Watch's own queue has the changes.
    func cancelQueuedCommands()
}

#if DEBUG
/// A pretend iPhone for the prototype and previews (Debug builds only): acks each
/// command with "received", then "synced", after the configured delays. While
/// unreachable, it holds commands and acks back and delivers them once reachable again,
/// the way transferUserInfo does.
@Observable
@MainActor
final class SimulatedPhoneLink: WatchPhoneLink {
    private(set) var isPhoneReachable: Bool

    @ObservationIgnored var inboundHandler: (@MainActor (WatchInbound) -> Void)?
    @ObservationIgnored var reachabilityHandler: (@MainActor (Bool) -> Void)?
    @ObservationIgnored var noticeHandler: (@MainActor (ProtectedWatchNotice) -> Void)?
    @ObservationIgnored private let timing: SimulatedSyncTiming
    @ObservationIgnored private var heldCommands: [WatchCommand] = []
    @ObservationIgnored private var heldAcks: [Ack] = []

    init(isPhoneReachable: Bool = true, timing: SimulatedSyncTiming = .prototype) {
        self.isPhoneReachable = isPhoneReachable
        self.timing = timing
    }

    func setPhoneReachable(_ reachable: Bool) {
        guard reachable != isPhoneReachable else { return }
        isPhoneReachable = reachable
        guard reachable else { return }
        let acks = heldAcks
        let commands = heldCommands
        heldAcks = []
        heldCommands = []
        for ack in acks { inboundHandler?(.ack(ack)) }
        for command in commands { deliver(command) }
        reachabilityHandler?(reachable)
    }

    func send(_ delivery: WatchDelivery) {
        for command in delivery.commands {
            if isPhoneReachable {
                deliver(command)
            } else if !heldCommands.contains(where: { $0.id == command.id }) {
                heldCommands.append(command)
            }
        }
    }

    /// The pretend iPhone's Today never changes.
    func requestSnapshot(_ request: WatchSnapshotRequest) {}

    /// The pretend iPhone has no encrypted account.
    func ask(_ request: ProtectedWatchRequest) async -> ProtectedWatchReply? { nil }

    func cancelQueuedCommands() {
        heldCommands = []
    }

    private func deliver(_ command: WatchCommand) {
        let timing = timing
        Task { [weak self] in
            try? await Task.sleep(for: timing.receive)
            guard let self else { return }
            guard isPhoneReachable else {
                heldCommands.append(command)
                return
            }
            inboundHandler?(.ack(.received(command.id)))

            try? await Task.sleep(for: timing.sync)
            guard isPhoneReachable else {
                heldAcks.append(.synced(command.id))
                return
            }
            inboundHandler?(.ack(.synced(command.id)))
        }
    }
}
#endif
