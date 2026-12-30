import Foundation
import Observation

/// What is wrong with the stored Quick Add draft (issue #39). Quick Add shows it below the
/// title and never stops the user from typing or saving the task.
public enum QuickAddDraftProblem: Hashable, Sendable {
    /// There is an earlier draft, but it can't be read. It is kept until the user discards it.
    case unreadable
    /// The earlier draft can be read again while another task is being typed. It opens once
    /// that task is saved or discarded.
    case earlierWaiting
    /// The current text could not be written. It is only in memory; the file still holds the
    /// last draft that could be written.
    case notStored
    /// A restricted account deliberately keeps this draft only until the session ends.
    case sessionOnly
    /// The draft of a saved or discarded task could not be removed from the device.
    case notRemoved
}

/// Keeps the Quick Add draft across app termination, so text the user typed is never
/// lost (docs/design.md principle 3). Quick Add writes every change: an edited draft
/// is stored, an unedited, saved or discarded one is removed (`nil`).
@MainActor
public protocol QuickAddDraftStore: AnyObject {
    /// The stored draft, or `nil` if there is none or it can't be read (``problem`` tells
    /// the two apart).
    func load() -> QuickAddDraft?
    /// Stores `draft`, or removes the stored draft for `nil`.
    func save(_ draft: QuickAddDraft?)
    /// Writes a draft that ``save(_:)`` only scheduled, now. Stores that write at once
    /// (the default) have nothing to do.
    func flush()
    /// What is wrong with the stored draft; `nil` when nothing is. Observable.
    var problem: QuickAddDraftProblem? { get }
    /// Tries again what failed: writing or removing the draft, or reading the earlier one,
    /// which ``load()`` then answers with unless another draft is in its place.
    func retry()
    /// Deletes the earlier draft that could not be read. The current draft stays.
    func discardEarlier()
}

extension QuickAddDraftStore {
    public func flush() {}
    public var problem: QuickAddDraftProblem? { nil }
    public func retry() { flush() }
    public func discardEarlier() {}
}

/// A draft store in memory, for tests and previews.
@MainActor
public final class InMemoryQuickAddDraftStore: QuickAddDraftStore {
    public private(set) var draft: QuickAddDraft?
    /// How many times ``save(_:)`` was called.
    public private(set) var saveCount = 0

    public init(draft: QuickAddDraft? = nil) {
        self.draft = draft
    }

    public func load() -> QuickAddDraft? { draft }

    public func save(_ draft: QuickAddDraft?) {
        self.draft = draft
        saveCount += 1
    }
}

/// The file operations of ``FileQuickAddDraftStore``. Tests replace single ones to make them fail.
public struct QuickAddDraftFiles: Sendable {
    /// Reads a file; throws `CocoaError.fileReadNoSuchFile` when there is none.
    public var read: @MainActor (URL) throws -> Data = { try Data(contentsOf: $0) }
    /// Replaces a file in one step: a failure leaves the old content.
    public var write: @MainActor (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    /// Writes into the existing file, which works in a folder that takes no new files.
    public var overwrite: @MainActor (Data, URL) throws -> Void = { try $0.write(to: $1) }
    /// Moves a file; throws when there is one at the destination.
    public var move: @MainActor (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    public var remove: @MainActor (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }

    public init() {}
}

/// A draft store in one small JSON file, written atomically on every change, so a
/// draft survives the app being terminated at any moment.
///
/// Failures never block Quick Add; ``problem`` reports them (issue #39):
///
/// - **A write fails:** the file keeps the last draft that could be written, and the store
///   keeps the current one in memory, where ``load()`` finds it. The next change,
///   ``flush()`` and ``retry()`` write it again.
/// - **The file can't be read** (damaged, from a newer version, not accessible right now):
///   that is not "no draft". The file stays, and moves aside to ``earlierURL`` before
///   another draft is written. It comes back by itself once it can be read and no other
///   draft is in its place; ``discardEarlier()`` deletes it.
/// - **The file can't be removed** after its task was saved or discarded: it is marked as
///   empty instead. If that fails too, ``load()`` ignores it, and it is removed later.
@Observable
@MainActor
public final class FileQuickAddDraftStore: QuickAddDraftStore {
    public let url: URL
    /// Where a draft that can't be read waits while another one is being typed.
    public let earlierURL: URL
    public private(set) var problem: QuickAddDraftProblem?

    @ObservationIgnored private let files: QuickAddDraftFiles
    /// The current draft while it could not be written.
    @ObservationIgnored private var unwritten: QuickAddDraft?
    /// The file belongs to a finished task but could not be removed.
    @ObservationIgnored private var isRemovalPending = false
    /// The file at ``url`` could not be read, so nothing may replace it.
    @ObservationIgnored private var isFileUnreadable = false
    /// The state of the file at ``earlierURL``; `nil` when there is none.
    @ObservationIgnored private var earlier: QuickAddDraftProblem?

    /// - Parameters:
    ///   - url: The file. Its folder is created when needed.
    ///   - files: The file operations (tests make them fail).
    public init(url: URL, files: QuickAddDraftFiles = QuickAddDraftFiles()) {
        self.url = url
        self.files = files
        earlierURL = url.deletingPathExtension().appendingPathExtension("earlier.json")
    }

    public func load() -> QuickAddDraft? {
        if let unwritten { return unwritten }
        if isRemovalPending { return nil }
        defer { refreshProblem() }
        isFileUnreadable = false
        switch read(url) {
        case let .draft(draft):
            earlier = earlierState()
            return draft
        case .unreadable:
            isFileUnreadable = true
            return nil
        case .missing:
            earlier = earlierState()
            // Only a draft that is back in its place is handed out, so that saving it
            // removes it.
            guard earlier == .earlierWaiting, (try? files.move(earlierURL, url)) != nil else { return nil }
            earlier = nil
            guard case let .draft(draft) = read(url) else {
                isFileUnreadable = true
                return nil
            }
            return draft
        }
    }

    public func save(_ draft: QuickAddDraft?) {
        defer { refreshProblem() }
        unwritten = draft
        guard let draft else {
            remove()
            return
        }
        isRemovalPending = false
        do {
            if isFileUnreadable {
                try files.move(url, earlierURL)
                isFileUnreadable = false
                earlier = earlierState()
            }
            try write(JSONEncoder().encode(Stored(version: Self.version, draft: draft.forFile)))
            unwritten = nil
        } catch {
            // The draft stays in `unwritten`.
        }
    }

    public func flush() {
        if let unwritten {
            save(unwritten)
        } else if isRemovalPending {
            save(nil)
        }
    }

    public func retry() {
        flush()
        // Looks at both files again.
        _ = load()
    }

    public func discardEarlier() {
        if isFileUnreadable, delete(url) { isFileUnreadable = false }
        if delete(earlierURL) { earlier = nil }
        flush()
        refreshProblem()
    }

    // MARK: - Private

    private func refreshProblem() {
        let current: QuickAddDraftProblem? =
            if isFileUnreadable {
                .unreadable
            } else if unwritten != nil {
                .notStored
            } else if isRemovalPending {
                .notRemoved
            } else {
                earlier
            }
        if problem != current { problem = current }
    }

    private enum Reading {
        case missing
        case unreadable
        case draft(QuickAddDraft)
    }

    private func read(_ file: URL) -> Reading {
        do {
            let stored = try JSONDecoder().decode(Stored.self, from: files.read(file))
            guard stored.version == Self.version else { return .unreadable }
            // Without a draft: a finished one whose file could not be removed.
            return stored.draft.map(Reading.draft) ?? .missing
        } catch {
            return Self.isNoSuchFile(error) ? .missing : .unreadable
        }
    }

    private func earlierState() -> QuickAddDraftProblem? {
        switch read(earlierURL) {
        case .missing: nil
        case .unreadable: .unreadable
        case .draft: .earlierWaiting
        }
    }

    private func write(_ data: Data) throws {
        do {
            try files.write(data, url)
        } catch {
            // The folder may not exist yet.
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.write(data, url)
        }
    }

    /// Removes the finished draft. A file that could not be read is another draft and stays.
    private func remove() {
        isRemovalPending = false
        guard !isFileUnreadable, !delete(url) else { return }
        do {
            try files.overwrite(JSONEncoder().encode(Stored(version: Self.version, draft: nil)), url)
        } catch {
            isRemovalPending = true
        }
    }

    /// Whether there is no file at `file` any more.
    private func delete(_ file: URL) -> Bool {
        do {
            try files.remove(file)
            return true
        } catch {
            return Self.isNoSuchFile(error)
        }
    }

    private static func isNoSuchFile(_ error: any Error) -> Bool {
        guard let error = error as? CocoaError else { return false }
        return error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
    }

    private static let version = 1

    private struct Stored: Codable {
        var version: Int
        var draft: QuickAddDraft?
    }
}

/// The Quick Add draft of one account (issue #123): the live app keeps it in the account's
/// data folder (``AccountDataFolder/quickAddDraft``), so sign-out deletes it with the
/// account's other local data and another account never sees it.
///
/// ``AccountSession`` makes one when the account's repository opens and closes it when the
/// repository closes (sign-out, or another account signing in). A closed store reads no
/// draft and writes none, so a Quick Add still open on the old account can't write its
/// draft back after the folder was deleted, or into another account. It reports no problem
/// either: what is wrong with one account's draft is never shown in another.
@Observable
@MainActor
public final class AccountQuickAddDraftStore: QuickAddDraftStore {
    private var store: (any QuickAddDraftStore)?

    /// - Parameter store: Where the draft is kept while the account is open.
    public init(_ store: any QuickAddDraftStore) {
        self.store = store
    }

    /// Whether ``close()`` was called.
    public var isClosed: Bool { store == nil }

    public func load() -> QuickAddDraft? {
        store?.load()
    }

    public func save(_ draft: QuickAddDraft?) {
        store?.save(draft)
    }

    public func flush() {
        store?.flush()
    }

    public var problem: QuickAddDraftProblem? { store?.problem }

    public func retry() {
        store?.retry()
    }

    public func discardEarlier() {
        store?.discardEarlier()
    }

    /// Ends the store: from now on it reads no draft and writes none. The stored draft
    /// itself is left to the account's owner (sign-out deletes it with the folder).
    public func close() {
        store = nil
    }
}

/// Writes the Quick Add draft at most once per ``delay`` instead of on every keystroke
/// (WP-61, issue #32). ``FileQuickAddDraftStore`` encodes the draft and replaces its file
/// atomically on the main actor; on every keystroke that is a file write per character,
/// which a slow disk or a long draft turns into typing lag.
///
/// - **Edits** are kept in memory and written ``delay`` after the first unwritten one,
///   whatever comes after it: continuous typing is written every ``delay``, never
///   starved, and the last edit is written ``delay`` after it was made. So at most
///   ``delay`` of typing is ever only in memory.
/// - **Removal** (`nil`: saved, discarded, unedited) is written at once and drops a
///   scheduled write, so a relaunch never restores a task that was already added.
/// - ``load()`` answers with the unwritten draft, so another window on the same store
///   sees the latest text.
/// - ``flush()`` writes now. The app calls it when it leaves the foreground and before it
///   terminates, so a draft survives being quit, the app switcher and the system ending
///   a suspended app.
@MainActor
public final class CoalescingQuickAddDraftStore: QuickAddDraftStore {
    /// Where the draft is written.
    public let base: any QuickAddDraftStore
    /// How long an edit may stay only in memory.
    public let delay: Duration

    private let sleep: @Sendable (Duration) async throws -> Void
    private var pending: QuickAddDraft?
    private var scheduledWrite: Task<Void, Never>?

    /// - Parameters:
    ///   - base: Where the draft is written.
    ///   - delay: How long an edit may stay only in memory (half a second by default:
    ///     shorter than it takes to leave the app, longer than the pause between keys).
    ///   - sleep: Waits for `delay` (tests pass one they control).
    public init(
        _ base: any QuickAddDraftStore,
        delay: Duration = .milliseconds(500),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.base = base
        self.delay = delay
        self.sleep = sleep
    }

    /// `true` while an edit is only in memory.
    public var hasUnwrittenDraft: Bool { pending != nil }

    public func load() -> QuickAddDraft? {
        pending ?? base.load()
    }

    public func save(_ draft: QuickAddDraft?) {
        guard let draft else {
            cancelScheduledWrite()
            pending = nil
            base.save(nil)
            return
        }
        pending = draft
        guard scheduledWrite == nil else { return }
        scheduledWrite = Task { [weak self, delay, sleep] in
            try? await sleep(delay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    public func flush() {
        cancelScheduledWrite()
        guard let draft = pending else {
            // What the base could not write or remove earlier.
            base.flush()
            return
        }
        pending = nil
        base.save(draft)
    }

    public var problem: QuickAddDraftProblem? { base.problem }

    public func retry() {
        // The unwritten draft first, so the earlier one can't take its place.
        flush()
        base.retry()
    }

    public func discardEarlier() {
        base.discardEarlier()
    }

    private func cancelScheduledWrite() {
        scheduledWrite?.cancel()
        scheduledWrite = nil
    }
}

/// One Quick Add draft of the app that follows the account: the windows' one, or the Mac's
/// Quick Entry panel's (issue #253). It hands out a ``CoalescingQuickAddDraftStore`` around
/// the account's store, so typing writes the file at most once per delay, and builds a new
/// one when the app points it at another account's store (``use(_:)``).
///
/// A Quick Add model keeps the ``store`` it was built with. So a window or panel still open
/// on the previous account keeps writing into that account's store, which drops the draft
/// once the account is closed (``AccountQuickAddDraftStore``), and never into the new one.
@MainActor
public final class QuickAddDraftSlot {
    /// The store Quick Add models are built on now.
    public private(set) var store: CoalescingQuickAddDraftStore

    private let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    /// - Parameters:
    ///   - base: Where the draft is written until ``use(_:)`` names another store (in memory
    ///     by default, until the app knows the account).
    ///   - delay: How long an edit may stay only in memory (``CoalescingQuickAddDraftStore``).
    ///   - sleep: Waits for `delay` (tests pass one they control).
    public init(
        _ base: any QuickAddDraftStore = InMemoryQuickAddDraftStore(),
        delay: Duration = .milliseconds(500),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.delay = delay
        self.sleep = sleep
        store = CoalescingQuickAddDraftStore(base, delay: delay, sleep: sleep)
    }

    /// The draft goes to `base` from now on. What the previous store has not written yet is
    /// written first, into its own store: the previous account's file, or nowhere when that
    /// account is already closed (signed out, or replaced by another account). The same
    /// `base` again keeps the current store, so models built on it stay current.
    public func use(_ base: any QuickAddDraftStore) {
        guard store.base !== base else { return }
        store.flush()
        store = CoalescingQuickAddDraftStore(base, delay: delay, sleep: sleep)
    }

    /// Writes the draft that is only in memory, now.
    public func flush() {
        store.flush()
    }
}
