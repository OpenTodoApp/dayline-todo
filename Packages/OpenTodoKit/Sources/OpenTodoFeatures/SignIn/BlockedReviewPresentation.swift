#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import Observation

/// What went wrong with a review of blocked changes, for the banner to say.
public enum BlockedReviewFailure: Hashable, Sendable {
    case load, discard
}

/// One window's review of blocked changes (issue #81, docs/blocked-upload-recovery.md): what
/// it shows, what went wrong, and how long sync starts nothing by itself because of it. Both
/// ``BlockedEditReview`` and ``BlockedGroupReview`` are presented this way.
///
/// Sync is held from before the changes are read until the review closes or its discard is
/// through, and never longer (``SyncHold``). Nothing here decides what may be discarded: the
/// session checks the offer again and refuses a stale one.
@Observable
@MainActor
public final class BlockedReviewPresentation<Review: Sendable> {
    /// The account session's side.
    public struct Source {
        /// The changes offered now; `nil` when there are none.
        public var offered: @MainActor () -> UUID?
        /// ``AccountSession/holdAutomaticSync(reviewing:)``.
        public var hold: @MainActor (UUID) async -> SyncHold?
        public var load: @MainActor (UUID) async -> Review?
        /// Whether exactly these changes were discarded.
        public var discard: @MainActor (Review) async -> Bool

        public init(
            offered: @escaping @MainActor () -> UUID?,
            hold: @escaping @MainActor (UUID) async -> SyncHold?,
            load: @escaping @MainActor (UUID) async -> Review?,
            discard: @escaping @MainActor (Review) async -> Bool
        ) {
            self.offered = offered
            self.hold = hold
            self.load = load
            self.discard = discard
        }
    }

    /// The open review.
    public private(set) var review: Review?
    /// `true` while the changes are read or discarded.
    public private(set) var isBusy = false
    public private(set) var failure: BlockedReviewFailure?
    /// The review being read. Closing forgets it, so a late answer opens nothing.
    @ObservationIgnored private var opening: UUID?
    @ObservationIgnored private var hold: SyncHold?

    public init() {}

    /// Reads the changes offered as `id` and opens their review, unless it was closed or they
    /// are no longer offered by then.
    /// - Returns: the failure to announce, if any.
    @discardableResult
    public func open(_ id: UUID, from source: Source) async -> BlockedReviewFailure? {
        guard !isBusy, review == nil else { return nil }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        let attempt = UUID()
        opening = attempt
        // First, so that no run takes the offer away while it is read.
        let hold = await source.hold(id)
        let loaded = await source.load(id)
        guard opening == attempt, source.offered() == id else {
            hold?.end()
            return nil
        }
        opening = nil
        guard let loaded else {
            hold?.end()
            failure = .load
            return .load
        }
        self.hold = hold
        review = loaded
        return nil
    }

    /// Discards `reviewed`, which the user has just confirmed, and closes its review. Sync
    /// stays held until that is through, so nothing takes the offer away in between.
    ///
    /// A refusal is always reported, also when the offer was replaced meanwhile: the user
    /// would otherwise take the changes for discarded.
    /// - Returns: the failure to announce, if any.
    @discardableResult
    public func discard(_ reviewed: Review, from source: Source) async -> BlockedReviewFailure? {
        guard !isBusy else { return nil }
        isBusy = true
        let hold = hold
        self.hold = nil
        close()
        defer {
            hold?.end()
            isBusy = false
        }
        failure = nil
        guard await !source.discard(reviewed) else { return nil }
        failure = .discard
        return .discard
    }

    /// The review closes and nothing is discarded: the user closed it, the app went to the
    /// background or the window went away.
    public func close() {
        opening = nil
        if review != nil { review = nil }
        hold?.end()
        hold = nil
    }

    /// Other changes are offered, or none. An open review is of changes that can no longer be
    /// discarded, so it closes.
    ///
    /// A failed discard stays on the screen: the next sync always makes a new offer, and the
    /// message would go before anybody could read it.
    public func offerChanged(to id: UUID?) {
        close()
        if id != nil, failure == .load { failure = nil }
    }

    /// The user went on, for example with Try Again.
    public func clearFailure() {
        if failure != nil { failure = nil }
    }
}
#endif
