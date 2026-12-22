import Foundation
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

// Profile pictures (issue #397): the account's own and those of the people it shares
// projects with. The server's side is in docs/server-contract.md, "Profile pictures".

extension LiveRepository {
    /// The picture from the account's ``AvatarStore``: the cached file of that version,
    /// else one request to the account's server (`GET /api/v1/users/{id}/avatar`).
    public nonisolated func avatar(of user: UserID, version: Int?) async -> Data? {
        await avatars.picture(of: user, version: version)
    }

    /// The version of the account's own picture, read again after every sync activity and
    /// once the account's ID becomes known, without repeats.
    ///
    /// - The account is a member of a shared project: the version its memberships list
    ///   (`0` when they list none), which every sync exchange brings.
    /// - Otherwise `GET /api/v1/me/profile`, asked once per launch after its first
    ///   successful sync and then at most every six hours
    ///   (``AvatarStore/ownPictureVersion(lastSyncedAt:)``); `GET /api/v1/me` does not say.
    /// - `nil` while the account's ID or the answer is not known.
    ///
    /// Each pass also drops the cached pictures of accounts the memberships no longer list.
    public nonisolated func ownAvatarVersion() -> AsyncStream<Int?> {
        let (store, identity, avatars, directory) = (store, identity, avatars, teamDirectory)
        let activity = syncEngine.activity()
        let identities = identity.changes()
        let (stream, continuation) = AsyncStream.makeStream(of: Int?.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let (changes, change) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            let feeders = Task {
                await withDiscardingTaskGroup { group in
                    group.addTask { for await _ in activity { change.yield() } }
                    group.addTask { for await _ in identities { change.yield() } }
                }
                change.finish()
            }
            var last: Int?
            var hasYielded = false
            for await _ in changes {
                var value: Int?
                if let me = identity.current {
                    let (memberships, succeeded) = await directory.reading(store)
                    let team = Team(me: me, memberships: memberships)
                    if succeeded {
                        var listed: Set<UserID> = [me]
                        for membership in memberships { listed.formUnion(membership.members.map(\.id)) }
                        await avatars.prune(keeping: listed)
                    }
                    if let version = team.avatarVersion(of: me) {
                        value = version
                    } else {
                        let lastSyncedAt = try? await store.syncCheckpoint().lastSyncedAt
                        value = await avatars.ownPictureVersion(lastSyncedAt: lastSyncedAt)
                    }
                }
                guard !hasYielded || last != value else { continue }
                (last, hasYielded) = (value, true)
                continuation.yield(value)
            }
            feeders.cancel()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The own picture's version, asked now when the memberships do not list the account
    /// (``AvatarStore/refreshedOwnPictureVersion()``): for Settings. `nil` while the
    /// account's ID or the answer is not known.
    public nonisolated func refreshedOwnAvatarVersion() async -> Int? {
        guard let me = identity.current else { return nil }
        let memberships = await teamDirectory(store)
        if let version = Team(me: me, memberships: memberships).avatarVersion(of: me) { return version }
        return await avatars.refreshedOwnPictureVersion()
    }
}
