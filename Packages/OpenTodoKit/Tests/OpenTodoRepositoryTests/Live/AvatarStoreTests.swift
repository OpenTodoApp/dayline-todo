import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing

@testable import OpenTodoRepository

/// A server of profile pictures: answers from a script and records what was asked.
private final class PictureServer: AvatarTransport {
    enum Answer {
        case picture(Data)
        case none
        case failure
    }

    private struct State {
        var pictures: [String: Answer] = [:]
        var profile: Result<Int?, AppError> = .success(nil)
        var asked: [String] = []
        var profileRequests = 0
    }

    private let state = Mutex(State())
    /// Held open until ``release()``, to let two callers wait on one download.
    private let gate: AsyncStream<Void>?
    private let open: AsyncStream<Void>.Continuation?

    init(gated: Bool = false) {
        if gated {
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            (gate, open) = (stream, continuation)
        } else {
            (gate, open) = (nil, nil)
        }
    }

    /// What was asked, as `"<user>@<version>"`, in order.
    var asked: [String] { state.withLock { $0.asked } }
    var profileRequests: Int { state.withLock { $0.profileRequests } }

    func set(_ answer: Answer, for user: UserID, version: Int) {
        state.withLock { $0.pictures["\(user.rawValue)@\(version)"] = answer }
    }

    func setProfile(_ profile: Result<Int?, AppError>) {
        state.withLock { $0.profile = profile }
    }

    func release() { open?.finish() }

    func avatar(of user: UserID, version: Int) async throws -> Data? {
        let key = "\(user.rawValue)@\(version)"
        let answer = state.withLock { state -> Answer in
            state.asked.append(key)
            return state.pictures[key] ?? .none
        }
        if let gate { for await _ in gate {} }
        switch answer {
        case let .picture(data): return data
        case .none: return nil
        case .failure: throw AppError.offline
        }
    }

    func profile() async throws -> ProfileResponse {
        let profile = state.withLock { state -> Result<Int?, AppError> in
            state.profileRequests += 1
            return state.profile
        }
        return ProfileResponse(avatarVersion: try profile.get())
    }
}

/// A server whose answers the test sends one by one, so they can arrive late and in another
/// order than they were asked for.
private final class SlowPictureServer: AvatarTransport {
    private struct State {
        var requests: [String: CheckedContinuation<Data?, Never>] = [:]
        var holdsProfile = true
        var profileRequests = 0
    }

    private let state = Mutex(State())

    var profileRequests: Int { state.withLock { $0.profileRequests } }

    /// Whether the picture was asked for and waits for ``answer(_:for:version:)``.
    func isWaiting(for user: UserID, version: Int) -> Bool {
        state.withLock { $0.requests["\(user.rawValue)@\(version)"] != nil }
    }

    func answer(_ picture: Data?, for user: UserID, version: Int) {
        state.withLock { $0.requests.removeValue(forKey: "\(user.rawValue)@\(version)") }?.resume(returning: picture)
    }

    func releaseProfile() { state.withLock { $0.holdsProfile = false } }

    func avatar(of user: UserID, version: Int) async throws -> Data? {
        await withCheckedContinuation { request in
            state.withLock { $0.requests["\(user.rawValue)@\(version)"] = request }
        }
    }

    /// Never answers while it is held: only cancelling the caller ends it, as with the client.
    func profile() async throws -> ProfileResponse {
        let isHeld = state.withLock { state in
            state.profileRequests += 1
            return state.holdsProfile
        }
        if isHeld { try await Task.sleep(for: .seconds(600)) }
        return ProfileResponse(avatarVersion: 3)
    }
}

/// A clock the test moves.
private final class Hands: Sendable {
    private let time = Mutex(Fixtures.referenceDate)
    var now: Date { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
}

/// `Avatars` in an account's folder that is there, as beside its open database; `Avatars`
/// itself is not made yet.
private func temporaryFolder() throws -> URL {
    let account = FileManager.default.temporaryDirectory
        .appendingPathComponent("opentodo-avatars-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
    return account.appendingPathComponent("Avatars", isDirectory: true)
}

private func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
}

private func waitUntil(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

private let picture = Fixtures.sampleAvatarJPEG
/// Another acceptable picture: the same image with bytes after its end.
private let newPicture = Fixtures.sampleAvatarJPEG + Data([0, 0, 0, 0])
private let alex: UserID = "0190aaaa-bbbb-7ccc-8ddd-000000000001"
private let sam: UserID = "0190aaaa-bbbb-7ccc-8ddd-000000000002"

@Suite("Profile pictures: the account's cache (issue #397)")
struct AvatarStoreTests {
    @Test("The fixture picture is an acceptable image")
    func fixture() {
        #expect(AvatarImageCheck.accepts(picture, contentType: "image/jpeg"))
        #expect(AvatarImageCheck.pixelSize(of: picture) == .init(width: 64, height: 64))
        #expect(AvatarImageCheck.accepts(newPicture))
    }

    @Test("A miss downloads once and writes the file; a hit reads it without a request, also after a relaunch")
    func hitAndMiss() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 2)
        let store = AvatarStore(transport: server, folder: folder)

        #expect(await store.picture(of: alex, version: 2) == picture)
        #expect(server.asked == ["\(alex.rawValue)@2"])
        #expect(names(in: folder) == ["\(alex.rawValue).2.avatar"])

        #expect(await store.picture(of: alex, version: 2) == picture)
        #expect(server.asked.count == 1, "An unchanged picture is not downloaded again")

        let relaunched = AvatarStore(transport: server, folder: folder)
        #expect(await relaunched.picture(of: alex, version: 2) == picture)
        #expect(await relaunched.picture(of: alex, version: nil) == picture, "An unknown version shows what is cached")
        #expect(server.asked.count == 1, "Nor after a relaunch")
    }

    @Test("A small picture is read from its file once and then kept in memory; pruning forgets it")
    func memory() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 2)
        _ = await AvatarStore(transport: server, folder: folder).picture(of: alex, version: 2)

        // A new launch reads the file once; many rows then cost no file read.
        let store = AvatarStore(transport: server, folder: folder)
        #expect(await store.picture(of: alex, version: 2) == picture)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("\(alex.rawValue).2.avatar"))
        #expect(await store.picture(of: alex, version: 2) == picture)
        #expect(await store.picture(of: alex, version: nil) == picture)
        #expect(server.asked == ["\(alex.rawValue)@2"])

        await store.prune(keeping: [])
        #expect(await store.picture(of: alex, version: nil) == nil)
    }

    @Test("A new version is downloaded and replaces the old file")
    func versionChange() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 2)
        server.set(.picture(newPicture), for: alex, version: 3)
        let store = AvatarStore(transport: server, folder: folder)

        #expect(await store.picture(of: alex, version: 2) == picture)
        #expect(await store.picture(of: alex, version: 3) == newPicture)
        #expect(server.asked == ["\(alex.rawValue)@2", "\(alex.rawValue)@3"])
        #expect(names(in: folder) == ["\(alex.rawValue).3.avatar"], "One file per account")
        #expect(await store.picture(of: alex, version: nil) == newPicture)
    }

    @Test("404 falls back to the initials, is remembered, and removes a picture cached before")
    func notFound() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 2)
        let store = AvatarStore(transport: server, folder: folder)
        #expect(await store.picture(of: alex, version: 2) == picture)

        // Version 3 is listed, but the server has no picture (any more).
        #expect(await store.picture(of: alex, version: 3) == nil)
        #expect(await store.picture(of: alex, version: 3) == nil)
        #expect(server.asked == ["\(alex.rawValue)@2", "\(alex.rawValue)@3"], "Not asked twice in one launch")
        #expect(names(in: folder).isEmpty)
        #expect(await store.picture(of: alex, version: nil) == nil)
    }

    @Test("A reply that is not an image falls back to the initials and nothing is written")
    func notAnImage() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(Data("<html>Sign in</html>".utf8)), for: alex, version: 1)
        var huge = picture
        huge.append(Data(count: AvatarImageCheck.maximumBytes))
        server.set(.picture(huge), for: sam, version: 1)
        let store = AvatarStore(transport: server, folder: folder)

        #expect(await store.picture(of: alex, version: 1) == nil)
        #expect(await store.picture(of: sam, version: 1) == nil)
        #expect(names(in: folder).isEmpty)
    }

    @Test("A failure falls back to the initials and is asked again only after a minute; the old picture stays cached")
    func failure() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        let hands = Hands()
        server.set(.picture(picture), for: alex, version: 1)
        server.set(.failure, for: alex, version: 2)
        let store = AvatarStore(transport: server, folder: folder) { hands.now }
        #expect(await store.picture(of: alex, version: 1) == picture)

        #expect(await store.picture(of: alex, version: 2) == nil)
        #expect(await store.picture(of: alex, version: 2) == nil)
        #expect(server.asked.count == 2, "Not asked again right away")
        #expect(names(in: folder) == ["\(alex.rawValue).1.avatar"])

        hands.advance(AvatarStore.retryInterval + 1)
        server.set(.picture(newPicture), for: alex, version: 2)
        #expect(await store.picture(of: alex, version: 2) == newPicture)
        #expect(server.asked.count == 3)
    }

    @Test("Version 0 means no picture: nothing is asked and a cached one is deleted")
    func noPicture() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 1)
        let store = AvatarStore(transport: server, folder: folder)
        #expect(await store.picture(of: alex, version: 1) == picture)

        #expect(await store.picture(of: alex, version: 0) == nil)
        #expect(server.asked.count == 1)
        #expect(names(in: folder).isEmpty)
    }

    @Test("An unknown version asks nothing; neither does an ID that could not name a picture")
    func asksNothing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        let store = AvatarStore(transport: server, folder: folder)
        #expect(await store.picture(of: alex, version: nil) == nil)
        for id in ["", "../../store", "a/b", "a.b", "ä", String(repeating: "a", count: 65)] {
            #expect(await store.picture(of: UserID(id), version: 1) == nil)
            #expect(!AvatarStore.canNamePicture(UserID(id)))
        }
        #expect(AvatarStore.canNamePicture(alex))
        #expect(server.asked.isEmpty)
        #expect(names(in: folder).isEmpty)
    }

    @Test("A cached file that is no image any more is deleted and downloaded again")
    func brokenFile() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(alex.rawValue).2.avatar")
        try Data("broken".utf8).write(to: file)
        try Data("other".utf8).write(to: folder.appendingPathComponent("notes.txt"))
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 2)
        let store = AvatarStore(transport: server, folder: folder)

        #expect(await store.picture(of: alex, version: nil) == nil)
        #expect(await store.picture(of: alex, version: 2) == picture)
        #expect(server.asked.count == 1)
        #expect(try Data(contentsOf: file) == picture)
        #expect(names(in: folder).contains("notes.txt"), "Other files are left alone")
    }

    @Test("Two views asking for the same picture share one download")
    func oneDownload() async throws {
        let server = PictureServer(gated: true)
        server.set(.picture(picture), for: alex, version: 1)
        let store = AvatarStore(transport: server, folder: nil)
        async let first = store.picture(of: alex, version: 1)
        async let second = store.picture(of: alex, version: 1)
        #expect(await waitUntil { server.asked.count == 1 })
        try await Task.sleep(for: .milliseconds(20))
        server.release()
        #expect(await first == picture)
        #expect(await second == picture)
        #expect(server.asked.count == 1)
        // Without a folder the picture is kept in memory.
        #expect(await store.picture(of: alex, version: 1) == picture)
        #expect(server.asked.count == 1)
    }

    @Test("Pictures of people who are no longer listed are deleted")
    func prune() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 1)
        server.set(.picture(picture), for: sam, version: 1)
        let store = AvatarStore(transport: server, folder: folder)
        _ = await store.picture(of: alex, version: 1)
        _ = await store.picture(of: sam, version: 1)
        await store.prune(keeping: [alex])
        #expect(names(in: folder) == ["\(alex.rawValue).1.avatar"])
    }

    @Test("An older version's late answer never replaces or deletes the newer picture", arguments: [picture, nil])
    func lateOlderVersion(lateAnswer: Data?) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = SlowPictureServer()
        let store = AvatarStore(transport: server, folder: folder)
        let old = Task { await store.picture(of: alex, version: 2) }
        try #require(await waitUntil { server.isWaiting(for: alex, version: 2) })
        let new = Task { await store.picture(of: alex, version: 3) }
        try #require(await waitUntil { server.isWaiting(for: alex, version: 3) })

        server.answer(newPicture, for: alex, version: 3)
        #expect(await new.value == newPicture)
        server.answer(lateAnswer, for: alex, version: 2)
        #expect(await old.value == lateAnswer)

        #expect(names(in: folder) == ["\(alex.rawValue).3.avatar"])
        #expect(await store.picture(of: alex, version: nil) == newPicture)
    }

    @Test("A download that ends after its picture was removed or its user pruned is not kept")
    func lateAfterRemoval() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = SlowPictureServer()
        let store = AvatarStore(transport: server, folder: folder)
        let pruned = Task { await store.picture(of: alex, version: 1) }
        let removed = Task { await store.picture(of: sam, version: 1) }
        try #require(
            await waitUntil { server.isWaiting(for: alex, version: 1) && server.isWaiting(for: sam, version: 1) })
        await store.prune(keeping: [sam])
        #expect(await store.picture(of: sam, version: 0) == nil)

        server.answer(picture, for: alex, version: 1)
        server.answer(picture, for: sam, version: 1)
        _ = await (pruned.value, removed.value)
        #expect(names(in: folder).isEmpty)
        #expect(await store.picture(of: alex, version: nil) == nil)
        #expect(await store.picture(of: sam, version: nil) == nil)
    }

    @Test("A download that ends after sign-out does not bring the account's folder back")
    func lateAfterSignOut() async throws {
        let folder = try temporaryFolder()
        let account = folder.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: account) }
        let server = SlowPictureServer()
        let store = AvatarStore(transport: server, folder: folder)
        let loading = Task { await store.picture(of: alex, version: 1) }
        try #require(await waitUntil { server.isWaiting(for: alex, version: 1) })
        try FileManager.default.removeItem(at: account)

        server.answer(picture, for: alex, version: 1)
        #expect(await loading.value == picture)
        #expect(!FileManager.default.fileExists(atPath: account.path))
    }

    @Test("A cancelled pass deletes no picture: its memberships may have been cut off")
    func cancelledPrune() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 1)
        let store = AvatarStore(transport: server, folder: folder)
        #expect(await store.picture(of: alex, version: 1) == picture)

        await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            await store.prune(keeping: [])
        }.value
        #expect(names(in: folder) == ["\(alex.rawValue).1.avatar"])
        #expect(await store.picture(of: alex, version: nil) == picture)
    }

    @Test("Closing Settings while it asks for the own version leaves the next caller free to ask")
    func cancelledOwnVersion() async throws {
        let server = SlowPictureServer()
        let hands = Hands()
        let store = AvatarStore(transport: server, folder: nil) { hands.now }
        let settings = Task { await store.refreshedOwnPictureVersion() }
        try #require(await waitUntil { server.profileRequests == 1 })
        settings.cancel()
        #expect(await settings.value == nil)

        server.releaseProfile()
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 3)
        #expect(server.profileRequests == 2)
    }

    @Test("Without a server only the cache answers")
    func noServer() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let server = PictureServer()
        server.set(.picture(picture), for: alex, version: 1)
        _ = await AvatarStore(transport: server, folder: folder).picture(of: alex, version: 1)
        let offline = AvatarStore(transport: nil, folder: folder)
        #expect(await offline.picture(of: alex, version: 1) == picture)
        #expect(await offline.picture(of: alex, version: 2) == nil)
        #expect(await offline.ownPictureVersion(lastSyncedAt: Date()) == nil)
        #expect(await offline.refreshedOwnPictureVersion() == nil)
    }

    @Test("The own version is asked once per launch after its first successful sync, then every six hours")
    func ownVersion() async {
        let server = PictureServer()
        let hands = Hands()
        let store = AvatarStore(transport: server, folder: nil) { hands.now }
        let launch = hands.now
        server.setProfile(.success(2))
        #expect(await store.ownPictureVersion(lastSyncedAt: nil) == nil, "Never synced: not asked")
        #expect(await store.ownPictureVersion(lastSyncedAt: launch.addingTimeInterval(-60)) == nil)
        #expect(server.profileRequests == 0, "A sync of an earlier launch does not count")

        hands.advance(5)
        let synced = hands.now
        #expect(await store.ownPictureVersion(lastSyncedAt: synced) == 2)
        #expect(server.profileRequests == 1)

        // Later syncs within six hours ask nothing, whatever the server would say.
        server.setProfile(.success(3))
        hands.advance(AvatarStore.ownVersionInterval - 60)
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 2)
        #expect(server.profileRequests == 1)

        hands.advance(120)
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 3)
        #expect(server.profileRequests == 2)

        // A failure keeps the last answer and counts as asked.
        hands.advance(AvatarStore.ownVersionInterval + 1)
        server.setProfile(.failure(.offline))
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 3)
        server.setProfile(.success(0))
        hands.advance(AvatarStore.retryInterval + 1)
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 3)
        #expect(server.profileRequests == 3)

        hands.advance(AvatarStore.ownVersionInterval + 1)
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 0)
        hands.advance(AvatarStore.ownVersionInterval + 1)
        server.setProfile(.success(nil))
        #expect(
            await store.ownPictureVersion(lastSyncedAt: hands.now) == 0, "A server without the field changes nothing")
        #expect(server.profileRequests == 5)
    }

    @Test("Settings asks the own version now, also before a sync, at most once a minute")
    func ownVersionForSettings() async {
        let server = PictureServer()
        let hands = Hands()
        let store = AvatarStore(transport: server, folder: nil) { hands.now }
        server.setProfile(.success(2))
        #expect(await store.refreshedOwnPictureVersion() == 2)
        server.setProfile(.success(3))
        #expect(await store.refreshedOwnPictureVersion() == 2, "Within the minute the last answer stands")
        #expect(server.profileRequests == 1)

        hands.advance(AvatarStore.retryInterval + 1)
        #expect(await store.refreshedOwnPictureVersion() == 3)
        #expect(server.profileRequests == 2)

        // The answer for Settings also serves the syncs of the next six hours.
        server.setProfile(.success(4))
        #expect(await store.ownPictureVersion(lastSyncedAt: hands.now) == 3)
        #expect(server.profileRequests == 2)
    }

    @Test("The folder is beside the database, in the account's data folder")
    func folder() {
        let database = URL(fileURLWithPath: "/data/Accounts/a1/store.sqlite")
        #expect(LiveRepository.avatarFolder(forDatabaseAt: database).path == "/data/Accounts/a1/Avatars")
    }
}

/// The repository's side (issue #397): the own picture's version comes from the
/// memberships when they list the account, else from `GET /api/v1/me/profile`, and every
/// request goes through the account's client.
@Suite("LiveRepository: profile pictures")
struct LiveAvatarTests {
    private static func memberships(ownVersion: Int?) -> [JSONValue] {
        var me: [String: JSONValue] = ["userId": .string("u-me"), "name": .string("Robin"), "role": .string("editor")]
        if let ownVersion { me["avatarVersion"] = .number(Double(ownVersion)) }
        return [
            .object([
                "projectId": .string("renovation"), "role": .string("editor"), "ownerId": .string("u-alex"),
                "members": .array([
                    .object([
                        "userId": .string("u-alex"), "name": .string("Alex"), "role": .string("owner"),
                        "avatarVersion": .number(4),
                    ]),
                    .object(me),
                ]),
            ])
        ]
    }

    @Test("Only a successful membership read may remove a cached teammate", arguments: [false, true])
    func unavailableDirectory(closed: Bool) async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let h = try await Harness()
        let store = try SQLiteLocalStore.inMemory()
        let repository = LiveRepository(
            store: store, client: h.client, options: .init(autoSync: false), userID: sam, avatarFolder: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let filename = "\(alex.rawValue).1.avatar"
        try picture.write(to: folder.appendingPathComponent(filename))
        if closed { try store.closeForUpgrade() }
        // Both answers have no known profile version. Only the open database confirmed
        // that nobody else is listed.
        try #require(await firstValue(from: repository.ownAvatarVersion()) == .some(nil))
        #expect(names(in: folder) == (closed ? [filename] : []))
    }

    @Test("A member of a shared project reads its own version from the memberships, without asking the profile")
    func fromMemberships() async throws {
        let h = try await Harness(.inMemory, userID: "u-me")
        h.server.update { $0.memberships = Self.memberships(ownVersion: 5) }
        let versions = h.repository.ownAvatarVersion()
        await h.repository.refresh()
        #expect(await firstValue(from: versions) { $0 == 5 } == 5)
        #expect(await firstValue(from: h.repository.team()) { $0.sharesProjects }?.avatarVersion(of: "u-alex") == 4)

        h.server.update { $0.memberships = Self.memberships(ownVersion: nil) }
        await h.repository.refresh()
        #expect(await firstValue(from: versions) { $0 == 0 } == 0, "Listed without a version: no picture")
        #expect(await h.repository.refreshedOwnAvatarVersion() == 0, "Settings reads the memberships too")
        #expect(!h.server.requests.contains("GET /api/v1/me/profile"))
    }

    @Test("An account that shares no project asks its profile; a picture is asked on the users route")
    func fromProfile() async throws {
        let h = try await Harness(.inMemory, userID: "u-me")
        let versions = h.repository.ownAvatarVersion()
        await h.repository.refresh()
        // The fake server has no profile route: the version stays unknown.
        #expect(await firstValue(from: versions) == .some(nil))
        #expect(await waitUntil { h.server.requests.contains("GET /api/v1/me/profile") })
        // Another sync of this launch does not ask again.
        await h.repository.refresh()
        #expect(await h.repository.refreshedOwnAvatarVersion() == nil)
        #expect(h.server.requests.filter { $0 == "GET /api/v1/me/profile" }.count == 1)

        #expect(await h.repository.avatar(of: "u-alex", version: 4) == nil)
        #expect(h.server.requests.contains("GET /api/v1/users/u-alex/avatar"))
        #expect(await h.repository.avatar(of: "u-alex", version: nil) == nil)
        #expect(h.server.requests.filter { $0.hasSuffix("/avatar") }.count == 1)
    }
}
