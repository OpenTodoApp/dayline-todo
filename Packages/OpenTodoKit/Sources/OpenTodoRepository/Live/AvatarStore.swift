import Foundation
import OpenTodoAPI
import OpenTodoModel

/// Asks the server for profile pictures (issue #397): ``OpenTodoClient``, so every request
/// goes to the account's server with its credentials and nowhere else.
protocol AvatarTransport: Sendable {
    /// The picture's bytes, already checked (``AvatarImageCheck``); `nil` for no picture.
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func avatar(of user: UserID, version: Int) async throws -> Data?
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`.
    func profile() async throws -> ProfileResponse
}

extension OpenTodoClient: AvatarTransport {}

/// The account's profile pictures (issue #397): its own and those of the people it shares
/// projects with, loaded through the account's client and kept on disk in the account's
/// data folder.
///
/// - **Key:** the account ID and the picture's version (`avatarVersion` of the sync
///   exchange's members, or of `GET /api/v1/me/profile` for the account itself). One file
///   per account, `<account ID>.<version>.avatar`: a new version replaces the old file, an
///   unchanged one is read from disk and never asked for again.
/// - **Where:** `Avatars/` beside the account's database, so it shares the folder's
///   exclusion from backups and is deleted with it at sign-out. Without a folder (tests)
///   the pictures are kept in memory. With one, a picture of up to ``memoryLimit`` is
///   kept in memory as well once it was read or stored, for lists that show the same
///   people in many rows.
/// - **What is kept:** only bytes that pass ``AvatarImageCheck``, on the way in and again
///   when a file is read.
/// - **No picture:** version `0`, a `404`, an account ID that could not name a picture
///   (upstream's own shape, `^[A-Za-z0-9-]{1,64}$`) and every failure answer `nil`: the
///   app shows the initials. A `404` is remembered for this launch; a failure is not asked
///   again for ``retryInterval``.
/// - **Off the main thread:** an actor; requests for the same picture share one download.
///   It goes on when a view that asked goes away, for the others. What ends late is kept
///   only while it is still the version last asked for of someone who was not pruned.
actor AvatarStore {
    /// How long a failed download stands before the server is asked again; also the
    /// shortest time between two requests for the own picture's version from Settings.
    static let retryInterval: TimeInterval = 60
    /// How long an answer about the own picture's version stands while the app runs: the
    /// profile is asked once per launch and then at most this often (six hours).
    static let ownVersionInterval: TimeInterval = 6 * 60 * 60
    /// The largest picture that is also kept in memory beside its file, so a list of
    /// task rows that shows the same few people reads no file per row. The server's
    /// pictures (256 × 256 JPEG) are well below it; a larger one is read from its file.
    static let memoryLimit = 64 * 1024

    private struct Key: Hashable {
        var user: UserID
        var version: Int
    }

    private let transport: (any AvatarTransport)?
    private let folder: URL?
    private let now: @Sendable () -> Date
    /// When this launch's store was made: a sync that ended at or after it is one of this
    /// launch.
    private let startedAt: Date
    private var memory: [UserID: (version: Int, data: Data)] = [:]
    private var missing: Set<Key> = []
    private var failures: [Key: Date] = [:]
    private var downloads: [Key: Task<Data?, Never>] = [:]
    /// The version last asked for of each user; none once the picture was removed or the
    /// user pruned. A download that ends for another version changes no cached picture.
    private var wanted: [UserID: Int] = [:]
    private var ownVersion: Int?
    private var ownVersionAskedAt: Date?

    /// - Parameters:
    ///   - transport: asks the server; `nil` never asks (only what is cached shows).
    ///   - folder: where the pictures are kept; `nil` keeps them in memory.
    ///   - now: the clock, for ``retryInterval``.
    init(transport: (any AvatarTransport)?, folder: URL?, now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.folder = folder
        self.now = now
        self.startedAt = now()
    }

    /// The folder of the pictures of the account whose database is at `database`.
    static func folder(forDatabaseAt database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent("Avatars", isDirectory: true)
    }

    /// The picture of `user` at `version`, from the cache or else from the server.
    ///
    /// - `version` `nil` (not known yet): whatever is cached for `user`, without a request.
    /// - `version` `0` or less (no picture): `nil`, and a cached picture is deleted.
    /// - Otherwise the cached file of exactly that version, else one download.
    func picture(of user: UserID, version: Int?) async -> Data? {
        guard Self.canNamePicture(user) else { return nil }
        guard let version else { return cached(user)?.data }
        guard version > 0 else {
            wanted[user] = nil
            remove(user)
            return nil
        }
        wanted[user] = version
        if let cached = cached(user), cached.version == version { return cached.data }
        let key = Key(user: user, version: version)
        if missing.contains(key) { return nil }
        if let failedAt = failures[key], now().timeIntervalSince(failedAt) < Self.retryInterval { return nil }
        if let running = downloads[key] { return await running.value }
        guard let transport else { return nil }
        let download = Task { [weak self] () -> Data? in
            let answer: Result<Data?, any Error>
            do {
                answer = .success(try await transport.avatar(of: user, version: version))
            } catch {
                answer = .failure(error)
            }
            return await self?.finish(key, answer)
        }
        downloads[key] = download
        return await download.value
    }

    /// The version of the signed-in account's own picture as `GET /api/v1/me/profile`
    /// gives it (`0` for none); `nil` while no answer is known.
    ///
    /// The profile is asked rarely (lead decision for issue #397): once per launch, after
    /// the first sync of this launch that succeeded (`lastSyncedAt`, the end of the
    /// account's last successful exchange), and from then on at most once per
    /// ``ownVersionInterval``. In between, before that sync and after a failed request the
    /// last answer stands; a failed request counts as asked, a cancelled one does not.
    func ownPictureVersion(lastSyncedAt: Date?) async -> Int? {
        guard let lastSyncedAt, lastSyncedAt >= startedAt else { return ownVersion }
        if let askedAt = ownVersionAskedAt, now().timeIntervalSince(askedAt) < Self.ownVersionInterval {
            return ownVersion
        }
        return await askOwnVersion()
    }

    /// The own picture's version, asked now: for Settings, where the user looks at their
    /// account. Two requests are at least ``retryInterval`` apart; in between the last
    /// answer stands.
    func refreshedOwnPictureVersion() async -> Int? {
        if let askedAt = ownVersionAskedAt, now().timeIntervalSince(askedAt) < Self.retryInterval {
            return ownVersion
        }
        return await askOwnVersion()
    }

    private func askOwnVersion() async -> Int? {
        guard let transport else { return ownVersion }
        let (previous, askedAt) = (ownVersionAskedAt, now())
        ownVersionAskedAt = askedAt
        do {
            if let version = try await transport.profile().avatarVersion { ownVersion = max(0, version) }
        } catch is CancellationError {
            // Settings or the window was closed: the server gave no answer, so the next
            // caller may ask instead of waiting out the interval.
            if ownVersionAskedAt == askedAt { ownVersionAskedAt = previous }
        } catch {
            // A failure counts as asked.
        }
        return ownVersion
    }

    /// Deletes the cached pictures of everyone but `users`: someone who left the account's
    /// shared projects leaves no picture behind, nor does a download of theirs that still
    /// runs.
    ///
    /// A cancelled caller deletes nothing: its read of the memberships may have been cut
    /// off, which reads as sharing with nobody.
    func prune(keeping users: Set<UserID>) {
        guard !Task.isCancelled else { return }
        for user in wanted.keys where !users.contains(user) { wanted[user] = nil }
        for user in memory.keys where !users.contains(user) { memory[user] = nil }
        for file in files() where !users.contains(file.user) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    // MARK: - Download

    private func finish(_ key: Key, _ answer: Result<Data?, any Error>) -> Data? {
        downloads[key] = nil
        let isWanted = wanted[key.user] == key.version
        switch answer {
        case let .success(data?):
            // The client has checked the bytes; a transport of a test may not have.
            guard AvatarImageCheck.accepts(data) else {
                failures[key] = now()
                return nil
            }
            failures[key] = nil
            if isWanted { store(data, for: key) }
            return data
        case .success(nil):
            missing.insert(key)
            if isWanted { remove(key.user) }
            return nil
        case .failure:
            failures[key] = now()
            return nil
        }
    }

    // MARK: - Cache

    /// `true` for an ID the server could have a picture for, which is also safe as a file
    /// name: 1 to 64 ASCII letters, digits and hyphens (upstream
    /// internal/httpapi/avatars.go v1.15.0, `avatarID`).
    static func canNamePicture(_ user: UserID) -> Bool {
        let bytes = user.rawValue.utf8
        return (1...64).contains(bytes.count)
            && bytes.allSatisfy { byte in
                (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
                    || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                    || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
            }
    }

    private struct CachedFile {
        var user: UserID
        var version: Int
        var url: URL
    }

    /// The picture files in the folder; anything else in it is ignored.
    private func files() -> [CachedFile] {
        guard let folder,
            let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path)
        else { return [] }
        return names.compactMap { name in
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[2] == "avatar", let version = Int(parts[1]), version > 0 else { return nil }
            let user = UserID(String(parts[0]))
            guard Self.canNamePicture(user) else { return nil }
            return CachedFile(user: user, version: version, url: folder.appendingPathComponent(name, isDirectory: false))
        }
    }

    private func fileURL(_ key: Key) -> URL? {
        folder?.appendingPathComponent("\(key.user.rawValue).\(key.version).avatar", isDirectory: false)
    }

    /// The newest cached picture of `user`; a file that does not hold an acceptable image
    /// (cut off, replaced) is deleted and reads as not cached.
    private func cached(_ user: UserID) -> (version: Int, data: Data)? {
        if let known = memory[user] { return known }
        guard folder != nil else { return nil }
        let newest = files().filter { $0.user == user }.max { $0.version < $1.version }
        guard let newest else { return nil }
        guard let data = try? Data(contentsOf: newest.url), AvatarImageCheck.accepts(data) else {
            try? FileManager.default.removeItem(at: newest.url)
            return nil
        }
        if data.count <= Self.memoryLimit { memory[user] = (newest.version, data) }
        return (newest.version, data)
    }

    private func store(_ data: Data, for key: Key) {
        guard let folder, let url = fileURL(key) else {
            memory[key.user] = (key.version, data)
            return
        }
        let fileManager = FileManager.default
        do {
            // Only the pictures' own folder is made, never the account's: sign-out may have
            // deleted it while this picture loaded, and it must not come back.
            let isNew = !fileManager.fileExists(atPath: folder.path)
            #if os(iOS) || os(watchOS)
            // As the database beside it (``LiveRepository/openStore(at:)``): readable after
            // the first unlock, so a picture shows when the app wakes in the background.
            if isNew {
                try fileManager.createDirectory(
                    at: folder, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            if isNew { try fileManager.createDirectory(at: folder, withIntermediateDirectories: false) }
            try data.write(to: url, options: .atomic)
            #endif
        } catch {
            // The disk is full or the folder is gone (sign-out): the picture shows now and
            // is asked for again at the next launch.
            return
        }
        if data.count <= Self.memoryLimit { memory[key.user] = (key.version, data) } else { memory[key.user] = nil }
        for file in files() where file.user == key.user && file.version != key.version {
            try? fileManager.removeItem(at: file.url)
        }
    }

    private func remove(_ user: UserID) {
        memory[user] = nil
        for file in files() where file.user == user {
            try? FileManager.default.removeItem(at: file.url)
        }
    }
}
