#if DEBUG && canImport(CryptoKit) && canImport(CommonCrypto)
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

/// Issue #81: what an open session tells the notifications (``NotificationPrivacy``) when it
/// opens, is unlocked, loses its key and closes. With the two invented servers, the scripted
/// network and the real encrypted sessions of ``EncryptedAccountPrivacyTests``.
@MainActor
@Suite("Notifications of an encrypted account's session (issue #81)")
struct EncryptedAccountSessionNotificationTests {
    private let app = EncryptedAccountPrivacyTests()

    /// The server has a new key, so the one on this device stops working.
    private func replaceKeyOnServer() {
        app.fixture.transport.on(
            "/api/v1/me", Answer.json(200, #"{"user":{"id":"u"},"encryption":{"enabled":true,"keyVersion":3}}"#))
    }

    @Test("Locked at the start, content-free after the unlock, nothing once the key stops working")
    func lifecycle() async throws {
        defer { app.cleanUp() }
        let (sealed, ordinary) = try app.enrol()
        let session = await app.launch()
        var reported: [NotificationPrivacy.Access] = []
        session.onEncryptedSessionStatusChange = { [weak session] in
            guard let session else { return }
            reported.append(session.notificationPrivacy.access(for: sealed))
        }
        // The launch's first exchange may already have found it locked.
        let first = session.notificationPrivacy.access(for: sealed)
        #expect([.waiting, .locked].contains(first))
        await session.sync.refresh()
        session.updateEncryptedSessionStatus()
        #expect(session.notificationPrivacy.access(for: sealed) == .locked)

        try await app.unlock(session)
        #expect(session.notificationPrivacy.access(for: sealed) == .contentFree)
        #expect(session.notificationPrivacy.access(for: ordinary) == .withheld)
        #expect(reported.last == .contentFree)

        replaceKeyOnServer()
        await session.sync.refresh()
        // As a background refresh does, before it writes the notifications and the count.
        session.updateEncryptedSessionStatus()
        #expect(session.encryptedSessionStatus == .locked)
        #expect(session.notificationPrivacy.access(for: sealed) == .withheld)
        #expect(reported.last == .withheld)
        // Told once, although the session's own observation sees the change as well.
        let count = reported.count
        #expect(await staysTrue { reported.count == count })
    }

    @Test("Another account and the way back start over, and a sign-out leaves nothing behind")
    func switchAndSignOut() async throws {
        defer { app.cleanUp() }
        let (sealed, ordinary) = try app.enrol()
        let session = await app.launch()
        try await app.unlock(session)
        #expect(session.encryptedSessionWasUnlocked)

        try await app.open(ordinary, in: session)
        #expect(session.notificationPrivacy == .unencrypted)
        #expect(!session.encryptedSessionWasUnlocked)

        // The unlock counted for the session that closed.
        try await app.open(sealed, in: session)
        await session.sync.refresh()
        session.updateEncryptedSessionStatus()
        #expect(session.notificationPrivacy.access(for: sealed) == .locked)

        try await app.signOut(session)
        #expect(!session.encryptedSessionWasUnlocked)
        #expect(session.encryptedSessionStatus == nil)
    }
}
#endif
