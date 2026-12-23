#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoSync
import Synchronization

/// A transient preview for the unlocked account. The task title never enters sync status.
public struct BlockedEditReview: Identifiable, Sendable, CustomReflectable, CustomStringConvertible {
    public let id: UUID
    public let title: String
    public let isTitle: Bool
    public let isRevokedShared: Bool
    /// Only the open review can display or copy the unabridged value.
    public let text: String
    public var preview: String { Self.preview(of: text) }

    public static func preview(of text: String) -> String {
        let excerpt = text.prefix(512)
        return excerpt.endIndex == text.endIndex ? text : String(excerpt) + "…"
    }

    public var description: String { "BlockedEditReview(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

/// The local store's write closure must be able to check for lock, account change or
/// a concurrent retry synchronously. Keep only the opaque proposal between attempts.
final class BlockedEditRecovery: Sendable {
    struct Offer: Sendable {
        let id: UUID
        let proposal: BlockedTextDiscard
        let version: Int
    }

    /// Only when an attempt has no ``Offer``: changes that go together or not at all.
    struct GroupOffer: Sendable {
        let id: UUID
        let group: BlockedUploadGroup
        /// The status this group explains. Under any other it is not offered.
        let pause: EncryptedSessionStatus.Pause
        let version: Int
    }

    private struct State {
        var attempt = UUID()
        var offer: Offer?
        var group: GroupOffer?
    }

    private let state = Mutex(State())

    var current: Offer? { state.withLock { $0.offer } }
    var currentGroup: GroupOffer? { state.withLock { $0.group } }

    @discardableResult
    func invalidate() -> UUID {
        state.withLock {
            $0 = State()
            return $0.attempt
        }
    }

    func offer(_ proposal: BlockedTextDiscard, attempt: UUID, version: Int) {
        state.withLock {
            guard $0.attempt == attempt else { return }
            $0.offer = Offer(id: attempt, proposal: proposal, version: version)
        }
    }

    func offer(_ group: BlockedUploadGroup, pausing pause: EncryptedSessionStatus.Pause, attempt: UUID, version: Int) {
        state.withLock {
            guard $0.attempt == attempt, $0.offer == nil else { return }
            $0.group = GroupOffer(id: attempt, group: group, pause: pause, version: version)
        }
    }

    func finish(_ id: UUID) {
        state.withLock {
            if $0.attempt == id { $0 = State() }
        }
    }
}

extension EncryptedSessionTransport {
    nonisolated var reviewableEdit: BlockedEditRecovery.Offer? {
        guard let offer = unlocking?.recovery.current else { return nil }
        let reason: EncryptedSessionStatus.Pause = offer.proposal.isRevokedShared ? .unconfirmedScope : .valueTooLarge
        return currentStatus == .transferPaused(reason) ? offer : nil
    }

    nonisolated var reviewableGroup: BlockedEditRecovery.GroupOffer? {
        guard let offer = unlocking?.recovery.currentGroup else { return nil }
        return currentStatus == .transferPaused(offer.pause) ? offer : nil
    }
}
#endif
