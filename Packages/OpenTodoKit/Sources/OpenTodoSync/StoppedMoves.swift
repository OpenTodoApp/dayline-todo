import Foundation
import OpenTodoModel
import OpenTodoPersistence

/// Moves between two shared projects of an encrypted account that Dayline stopped by itself:
/// the deletions that end the move, or its undo, were queued and then taken back unsent
/// (issue #81). The move looked finished until then, so the app says that the task may be in
/// both projects.
///
/// Also a move whose copies may have arrived when the destination was lost or got another owner:
/// they stay queued without being sent again (``RevokedMoveCopies``).
///
/// Kept in `sync_meta` of the account's own store until the user dismisses it, also over a
/// relaunch: only the notice's ID, never which tasks or projects, or how many.
package enum StoppedMoves {
    /// The `sync_meta` key.
    static let key = "stopped_move_notice"

    /// The notice to show, `nil` for none. A value that does not decode counts as none, so it
    /// never stops a sync.
    package static func notice(_ tx: any LocalStoreTransaction) throws -> StoppedMoveNotice? {
        guard let data = try tx.syncMetadata(key) else { return nil }
        return (try? JSONDecoder().decode(UUID.self, from: data)).map(StoppedMoveNotice.init(id:))
    }

    /// The user has seen notice `id`. One that came after it stays.
    package static func dismiss(_ id: StoppedMoveNotice.ID, in tx: any LocalStoreTransaction) throws {
        guard try notice(tx)?.id == id else { return }
        try tx.setSyncMetadata(nil, for: key)
    }

    /// Call it in the transaction that takes a move's queued deletions back, or first leaves its
    /// copies out of a request, once per move.
    /// Replaces a notice that is still shown with a new one, so a late dismissal of the old one
    /// does not hide this stop.
    package static func record(in tx: any LocalStoreTransaction) throws {
        try tx.setSyncMetadata(JSONCoding.encode(UUID()), for: key)
    }
}
