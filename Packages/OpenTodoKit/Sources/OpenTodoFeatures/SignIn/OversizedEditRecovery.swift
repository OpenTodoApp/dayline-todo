#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoSync
import Synchronization

/// A transient preview for the unlocked account. The task title never enters sync status.
public struct OversizedEditReview: Identifiable, Sendable, CustomReflectable, CustomStringConvertible {
    public let id: UUID
    public let title: String
    public let isTitle: Bool
    public var description: String { "OversizedEditReview(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The local store's write closure must be able to check for lock, account change or
/// a concurrent retry synchronously. Keep only the opaque proposal between attempts.
final class OversizedEditRecovery: Sendable {
    struct Offer: Sendable {
        let id: UUID
        let proposal: OversizedTextDiscard
        let version: Int
    }

    private struct State {
        var attempt = UUID()
        var offer: Offer?
    }

    private let state = Mutex(State())

    var current: Offer? { state.withLock { $0.offer } }

    @discardableResult
    func invalidate() -> UUID {
        state.withLock {
            $0 = State()
            return $0.attempt
        }
    }

    func offer(_ proposal: OversizedTextDiscard, attempt: UUID, version: Int) {
        state.withLock {
            guard $0.attempt == attempt else { return }
            $0.offer = Offer(id: attempt, proposal: proposal, version: version)
        }
    }

    func finish(_ id: UUID) {
        state.withLock {
            if $0.attempt == id { $0 = State() }
        }
    }
}

extension EncryptedSessionTransport {
    nonisolated var reviewableEdit: OversizedEditRecovery.Offer? {
        guard currentStatus == .transferPaused(.valueTooLarge) else { return nil }
        return unlocking?.recovery.current
    }
}
#endif
