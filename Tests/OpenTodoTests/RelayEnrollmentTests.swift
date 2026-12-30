#if os(iOS)
import Foundation
import Security
import Testing
@testable import OpenTodo

/// The iPhone's push enrollment against a server and a Keychain in memory. Invented
/// accounts, sessions and tokens only.
@Suite("Push relay enrollment")
@MainActor
struct RelayEnrollmentTests {
    private let server = FakeServer()
    private let keychain = FakeKeychain()
    private let clock = FakeClock()
    private let token = Data(repeating: 0xA1, count: 32)

    /// What the app has after a launch: nothing in memory, the same Keychain.
    private func launch() -> RelayEnrollment {
        RelayEnrollment(storage: keychain, network: server.network, now: { [clock] in clock.now })
    }

    private func owner(_ name: String = "anna", server: String = "https://todo.example.test") -> RelayOwner {
        RelayOwner(
            accountID: "account-\(name)", server: server, relay: "https://relay.example.test", userID: name,
            environment: "production", deviceID: "device-\(name)")
    }

    private func enabled() async throws -> RelayEnrollment {
        let enrollment = launch()
        try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        return enrollment
    }

    /// Waits until the server holds a request back.
    private func waitForHeldRequest() async throws {
        for _ in 0..<10_000 where server.held == nil { await Task.yield() }
        try #require(server.held != nil)
    }

    // MARK: - Opting in

    @Test func offByDefault() async throws {
        let enrollment = launch()
        #expect(try enrollment.restore() == nil)
        #expect(!enrollment.pendingRevocation)
        await #expect(throws: RelayEnrollmentError.notEnabled) { try await enrollment.refresh(token: token) }
        await #expect(throws: RelayEnrollmentError.notEnabled) {
            _ = try await enrollment.report(cursor: 1, untilMilliseconds: 2)
        }
        try await enrollment.disable()
        #expect(server.requests.isEmpty)
        #expect(keychain.data == nil)
    }

    @Test func enrollmentSurvivesARelaunch() async throws {
        let enrollment = try await enabled()
        #expect(try enrollment.restore() == owner())
        let relaunched = launch()
        #expect(try relaunched.restore() == owner())
        #expect(!relaunched.pendingRevocation)
        #expect(try await relaunched.report(cursor: 7, untilMilliseconds: 8) == false)
        let first = try #require(server.registrations.first)
        #expect(first.deviceID == "device-anna")
        #expect(first.environment == "production")
        #expect(server.requests.last == .report(session: "session-1", id: "registration-1", cursor: 7, until: 8))
    }

    /// The app may die at any point after the first request left.
    @Test func revocationIsSavedBeforeTheFirstRequest() async throws {
        var savedDuringRequest: RelayEnrollmentRecord?
        server.onRegister = { [keychain] _ in savedDuringRequest = try keychain.record() }
        _ = try await enabled()
        let sent = try #require(server.registrations.first?.dueToken)
        #expect(savedDuringRequest == RelayEnrollmentRecord(server: owner().server, dueToken: sent, active: nil))
        #expect(try keychain.record()?.dueToken == sent)
    }

    @Test func appThatDiedWhileRegisteringRevokesAfterTheRelaunch() async throws {
        server.holdsNext = true
        let dying = launch()
        let enabling = Task { try await dying.enable(owner: owner(), sessionCookie: "session-1", token: token) }
        try await waitForHeldRequest()
        #expect(!dying.pendingRevocation)

        let relaunched = launch()
        #expect(try relaunched.restore() == nil)
        #expect(relaunched.pendingRevocation)
        try await relaunched.disable()
        #expect(server.revokedTokens == [try #require(server.registrations.first?.dueToken)])
        #expect(keychain.data == nil)

        server.release(throwing: URLError(.cancelled))
        await #expect(throws: URLError.self) { try await enabling.value }
    }

    @Test func dueTokenIsThirtyTwoRandomBytesInBase64URL() async throws {
        let enrollment = try await enabled()
        try await enrollment.disable()
        try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        let tokens = server.registrations.compactMap(\.dueToken)
        #expect(Set(tokens).count == 2)
        for token in tokens {
            #expect(token.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil)
        }
    }

    @Test func nothingIsSentWhenTheRevocationCannotBeSaved() async throws {
        keychain.writeFails = true
        let enrollment = launch()
        await #expect(throws: RelayEnrollmentError.keychain(errSecInteractionNotAllowed)) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        #expect(server.requests.isEmpty)
        #expect(try enrollment.restore() == nil)
        #expect(!enrollment.pendingRevocation)
    }

    /// An address the client refuses could never be revoked and would block push for good.
    @Test func nothingIsSavedForAnOwnerTheClientRefuses() async throws {
        let enrollment = launch()
        server.refusesSession = true
        await #expect(throws: URLError.self) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        await #expect(throws: RelayEnrollmentError.invalidOwner) {
            try await enrollment.enable(owner: owner(""), sessionCookie: "session-1", token: token)
        }
        #expect(keychain.data == nil)
        #expect(server.requests.isEmpty)
    }

    @Test func failedFirstRegistrationIsRevoked() async throws {
        server.registerErrors = [URLError(.timedOut)]
        let enrollment = launch()
        await #expect(throws: URLError.self) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        #expect(server.revokedTokens == [try #require(server.registrations.first?.dueToken)])
        #expect(try enrollment.restore() == nil)
        #expect(!enrollment.pendingRevocation)
        #expect(keychain.data == nil)
    }

    @Test func registrationThatCannotBeSavedIsRevoked() async throws {
        server.onRegister = { [keychain] _ in keychain.writeFails = true }
        let enrollment = launch()
        await #expect(throws: RelayEnrollmentError.keychain(errSecInteractionNotAllowed)) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        #expect(server.active.isEmpty)
        #expect(try enrollment.restore() == nil)
    }

    @Test(arguments: [
        RelayRegistration(id: "registration-1", deviceId: "device-other", expiresAt: .max, includeContent: false),
        RelayRegistration(id: "registration-1", deviceId: "device-anna", expiresAt: .max, includeContent: true),
    ])
    func unexpectedRegistrationIsRevoked(_ answer: RelayRegistration) async throws {
        server.answer = answer
        let enrollment = launch()
        await #expect(throws: RelayEnrollmentError.unexpectedRegistration) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        #expect(try enrollment.restore() == nil)
        #expect(server.active.isEmpty)
    }

    @Test func sameOwnerKeepsItsDueTokenWithANewSession() async throws {
        let enrollment = try await enabled()
        try await enrollment.enable(owner: owner(), sessionCookie: "session-2", token: token)
        let sent = server.registrations
        #expect(sent.map(\.session) == ["session-1", "session-2"])
        #expect(sent[0].dueToken != nil)
        #expect(sent[0].dueToken == sent[1].dueToken)
        #expect(server.revokedTokens.isEmpty)
        _ = try await enrollment.report(cursor: 1, untilMilliseconds: 2)
        #expect(
            server.requests.last == .report(session: "session-2", id: "registration-1", cursor: 1, until: 2))
    }

    // MARK: - One account

    @Test func anotherAccountRevokesTheFirstOne() async throws {
        let enrollment = try await enabled()
        let first = try #require(server.registrations.first?.dueToken)
        try await enrollment.enable(owner: owner("ben"), sessionCookie: "session-b", token: token)
        #expect(server.requests.map(\.name) == ["register", "revoke", "register"])
        #expect(server.revokedTokens == [first])
        #expect(server.registrations[1].dueToken != first)
        #expect(try enrollment.restore() == owner("ben"))
    }

    @Test func anotherAccountWaitsForTheRevocation() async throws {
        let enrollment = try await enabled()
        server.revokeErrors = [URLError(.notConnectedToInternet)]
        await #expect(throws: URLError.self) {
            try await enrollment.enable(owner: owner("ben"), sessionCookie: "session-b", token: token)
        }
        #expect(server.registrations.count == 1)
        #expect(try enrollment.restore() == nil)
        #expect(enrollment.pendingRevocation)

        try await enrollment.enable(owner: owner("ben"), sessionCookie: "session-b", token: token)
        #expect(Set(server.revokedTokens).count == 1)
        #expect(server.active.count == 1)
        #expect(try enrollment.restore() == owner("ben"))
    }

    // MARK: - Renewal

    @Test func unchangedTokenIsNotRegisteredAgain() async throws {
        _ = try await enabled()
        let relaunched = launch()
        try await relaunched.refresh(token: token)
        try await relaunched.refresh(token: token)
        #expect(server.registrations.count == 1)
    }

    @Test func changedTokenIsRegisteredOnceWithoutTheDueToken() async throws {
        let enrollment = try await enabled()
        let changed = Data(repeating: 0xB2, count: 32)
        try await enrollment.refresh(token: changed)
        try await enrollment.refresh(token: changed)
        #expect(server.registrations.map(\.token) == [token, changed])
        #expect(server.registrations[1].dueToken == nil)
        #expect(server.registrations[1].session == "session-1")
    }

    @Test func registrationIsRenewedInItsLastWeek() async throws {
        let enrollment = try await enabled()
        clock.now += FakeServer.lifetime - RelayEnrollment.renewsBeforeExpiry - 1
        try await enrollment.refresh(token: token)
        #expect(server.registrations.count == 1)
        clock.now += 1
        try await enrollment.refresh(token: token)
        #expect(server.registrations.count == 2)
    }

    /// The server's request forces the next refresh, also after a relaunch and a failure.
    @Test func requestedRenewalIsSavedUntilItSucceeds() async throws {
        let enrollment = try await enabled()
        server.renews = true
        #expect(try await enrollment.report(cursor: 1, untilMilliseconds: 2))
        server.registerErrors = [URLError(.timedOut)]
        await #expect(throws: URLError.self) { try await enrollment.refresh(token: token) }
        #expect(try enrollment.restore() == owner())

        let relaunched = launch()
        try await relaunched.refresh(token: token)
        try await relaunched.refresh(token: token)
        #expect(server.registrations.count == 3)
    }

    /// The server deletes a registration whose token Apple refused.
    @Test func lostRegistrationIsMadeAgainWithTheSavedDueToken() async throws {
        let enrollment = try await enabled()
        server.active.removeAll()
        #expect(try await enrollment.report(cursor: 1, untilMilliseconds: 2))
        try await enrollment.refresh(token: token)
        let dueTokens = server.registrations.map(\.dueToken)
        #expect(dueTokens == [dueTokens[0], nil, dueTokens[0]])
        #expect(server.active.count == 1)
        #expect(try await enrollment.report(cursor: 1, untilMilliseconds: 2) == false)
    }

    @Test(arguments: [
        RelayClientError.wrongAccount, .relayDisabled, .wrongRelay, .sessionRequired,
    ])
    func refusedRenewalSwitchesPushOff(_ refusal: RelayClientError) async throws {
        let enrollment = try await enabled()
        server.registerErrors = [refusal]
        await #expect(throws: RelayClientError.self) {
            try await enrollment.refresh(token: Data(repeating: 0xB2, count: 32))
        }
        #expect(try enrollment.restore() == nil)
        #expect(server.active.isEmpty)
        #expect(keychain.data == nil)
    }

    @Test func expiredSessionInAReportSwitchesPushOff() async throws {
        let enrollment = try await enabled()
        server.reportErrors = [RelayClientError.sessionRequired]
        server.revokeErrors = [URLError(.timedOut)]
        await #expect(throws: RelayClientError.self) {
            _ = try await enrollment.report(cursor: 1, untilMilliseconds: 2)
        }
        #expect(try enrollment.restore() == nil)
        #expect(enrollment.pendingRevocation)
    }

    // MARK: - Opting out

    @Test func failedRevocationIsKeptAloneAndTriedAgain() async throws {
        let enrollment = try await enabled()
        let sent = try #require(server.registrations.first?.dueToken)
        server.revokeErrors = [URLError(.notConnectedToInternet), URLError(.timedOut)]
        await #expect(throws: URLError.self) { try await enrollment.disable() }
        #expect(try enrollment.restore() == nil)
        #expect(enrollment.pendingRevocation)
        #expect(try keychain.record() == RelayEnrollmentRecord(server: owner().server, dueToken: sent, active: nil))
        let saved = try #require(keychain.text)
        for forgotten in ["session-1", "anna", "relay.example.test", "registration-1"] {
            #expect(!saved.contains(forgotten))
        }

        let relaunched = launch()
        #expect(relaunched.pendingRevocation)
        await #expect(throws: URLError.self) { try await relaunched.disable() }
        try await relaunched.disable()
        #expect(server.revokedTokens == [sent, sent, sent])
        #expect(!relaunched.pendingRevocation)
        #expect(keychain.data == nil)
        try await relaunched.disable()
        #expect(server.revokedTokens.count == 3)
    }

    @Test func signingOutWhileRegisteringRevokesTheLateRegistration() async throws {
        server.holdsNext = true
        let enrollment = launch()
        let enabling = Task { try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token) }
        try await waitForHeldRequest()
        let disabling = Task { try await enrollment.disable() }
        for _ in 0..<100 { await Task.yield() }
        #expect(enrollment.pendingRevocation)
        #expect(server.revokedTokens.isEmpty)

        server.release()
        await #expect(throws: RelayEnrollmentError.stopped) { try await enabling.value }
        try await disabling.value
        #expect(server.requests.map(\.name) == ["register", "revoke"])
        #expect(server.active.isEmpty)
        #expect(try enrollment.restore() == nil)
        #expect(keychain.data == nil)
    }

    @Test func signingOutWhileRenewingErasesTheSessionAtOnce() async throws {
        let enrollment = try await enabled()
        server.holdsNext = true
        let renewing = Task { try await enrollment.refresh(token: Data(repeating: 0xB2, count: 32)) }
        try await waitForHeldRequest()
        let queued = Task { try await enrollment.report(cursor: 1, untilMilliseconds: 2) }
        for _ in 0..<100 { await Task.yield() }
        let disabling = Task { try await enrollment.disable() }
        for _ in 0..<100 { await Task.yield() }
        // Read from the Keychain first: `restore()` would apply a stop that is still waiting.
        let left = try #require(try keychain.record())
        #expect(left.active == nil)
        #expect(try enrollment.restore() == nil)

        server.release()
        await #expect(throws: RelayEnrollmentError.stopped) { try await renewing.value }
        await #expect(throws: RelayEnrollmentError.stopped) { _ = try await queued.value }
        try await disabling.value
        #expect(server.requests.map(\.name) == ["register", "register", "revoke"])
        #expect(server.active.isEmpty)
        #expect(keychain.data == nil)
    }

    @Test func enablingRightAfterSigningOutStartsAfterTheRevocation() async throws {
        let enrollment = try await enabled()
        let disabling = Task { try await enrollment.disable() }
        let enabling = Task {
            try await enrollment.enable(owner: owner("ben"), sessionCookie: "session-b", token: token)
        }
        try await disabling.value
        try await enabling.value
        #expect(server.requests.map(\.name) == ["register", "revoke", "register"])
        #expect(server.mostAtOnce == 1)
        #expect(try enrollment.restore() == owner("ben"))
    }

    @Test func callsRunOneAtATime() async throws {
        let enrollment = try await enabled()
        let calls = (1...5).map { number in
            Task { try await enrollment.refresh(token: Data(repeating: UInt8(number), count: 32)) }
        }
        for call in calls { try await call.value }
        #expect(server.registrations.count == 6)
        #expect(server.mostAtOnce == 1)
    }

    // MARK: - The Keychain fails

    @Test func unreadableKeychainIsNotOff() async throws {
        _ = try await enabled()
        keychain.readFails = true
        let relaunched = launch()
        let locked = RelayEnrollmentError.keychain(errSecInteractionNotAllowed)
        #expect(throws: locked) { try relaunched.restore() }
        #expect(!relaunched.pendingRevocation)
        await #expect(throws: locked) { try await relaunched.refresh(token: token) }
        #expect(server.requests.count == 1)
        keychain.readFails = false
        #expect(try relaunched.restore() == owner())
    }

    /// Signing out before the first unlock: the enrollment must not come back afterwards.
    @Test func stopBeforeTheKeychainIsReadableIsNotForgotten() async throws {
        _ = try await enabled()
        keychain.readFails = true
        let relaunched = launch()
        await #expect(throws: RelayEnrollmentError.self) { try await relaunched.disable() }
        keychain.readFails = false
        #expect(try relaunched.restore() == nil)
        #expect(relaunched.pendingRevocation)
        let left = try #require(try keychain.record())
        #expect(left.active == nil)
        try await relaunched.disable()
        #expect(server.active.isEmpty)
    }

    @Test func stopThatCannotBeSavedStillRevokes() async throws {
        let enrollment = try await enabled()
        keychain.writeFails = true
        server.revokeErrors = [URLError(.timedOut)]
        await #expect(throws: RelayEnrollmentError.keychain(errSecInteractionNotAllowed)) {
            try await enrollment.disable()
        }
        #expect(try enrollment.restore() == nil)
        #expect(enrollment.pendingRevocation)
        try await enrollment.disable()
        #expect(server.active.isEmpty)
        #expect(keychain.data == nil)
    }

    @Test func revocationStaysUntilTheItemIsRemoved() async throws {
        let enrollment = try await enabled()
        keychain.removeFails = true
        await #expect(throws: RelayEnrollmentError.self) { try await enrollment.disable() }
        #expect(enrollment.pendingRevocation)
        keychain.removeFails = false
        try await enrollment.disable()
        #expect(keychain.data == nil)
    }

    @Test func damagedEnrollmentIsOnlyRevoked() async throws {
        keychain.data = Data(#"{"server":"https://todo.example.test","dueToken":"due","active":{"owner":1}}"#.utf8)
        let enrollment = launch()
        #expect(try enrollment.restore() == nil)
        #expect(enrollment.pendingRevocation)
        try await enrollment.disable()
        #expect(server.revokedTokens == ["due"])
    }

    @Test func undecodableItemIsRemovedByDisabling() async throws {
        keychain.data = Data("no record".utf8)
        let enrollment = launch()
        #expect(throws: RelayEnrollmentError.unreadable) { try enrollment.restore() }
        await #expect(throws: RelayEnrollmentError.unreadable) {
            try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        }
        #expect(server.requests.isEmpty)
        await #expect(throws: RelayEnrollmentError.unreadable) { try await enrollment.disable() }
        #expect(keychain.data == nil)
        try await enrollment.enable(owner: owner(), sessionCookie: "session-1", token: token)
        #expect(try enrollment.restore() == owner())
    }

    // MARK: - What is saved

    @Test func apnsTokenIsNeverSaved() async throws {
        _ = try await enabled()
        let saved = try #require(keychain.text)
        let hex = token.map { String(format: "%02x", $0) }.joined()
        #expect(!saved.contains(hex))
        #expect(!saved.contains(token.base64EncodedString().replacingOccurrences(of: "/", with: "\\/")))
        #expect(!saved.contains(token.base64EncodedString()))
    }

    /// Reads the item's attributes only; no test touches the Keychain.
    @Test func itemStaysOnThisDeviceAndInThisApp() {
        let item = RelayEnrollmentKeychain(accessGroup: nil)
        #expect(item.query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(item.query[kSecAttrAccessGroup as String] == nil)
        #expect(
            item.attributes(for: Data())[kSecAttrAccessible as String] as? String
                == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        #expect(
            RelayEnrollmentKeychain.privateAccessGroup(
                shared: "TEAM123456.com.example", bundleIdentifier: "com.example.app") == "TEAM123456.com.example.app")
        #expect(RelayEnrollmentKeychain.privateAccessGroup(shared: "", bundleIdentifier: "com.example.app") == nil)
        #expect(RelayEnrollmentKeychain.privateAccessGroup(shared: nil, bundleIdentifier: "com.example.app") == nil)
    }
}

@MainActor
private final class FakeClock {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
private final class FakeKeychain: RelayEnrollmentStorage {
    var data: Data?
    var readFails = false
    var writeFails = false
    var removeFails = false

    var text: String? { data.map { String(decoding: $0, as: UTF8.self) } }

    func record() throws -> RelayEnrollmentRecord? {
        try data.map { try JSONDecoder().decode(RelayEnrollmentRecord.self, from: $0) }
    }

    func read() throws -> Data? {
        try check(readFails)
        return data
    }

    func write(_ data: Data) throws {
        try check(writeFails)
        self.data = data
    }

    func remove() throws {
        try check(removeFails)
        data = nil
    }

    private func check(_ fails: Bool) throws {
        if fails { throw RelayEnrollmentError.keychain(errSecInteractionNotAllowed) }
    }
}

/// Keeps registrations by due token, as OpenTodo does.
@MainActor
private final class FakeServer {
    static let lifetime: TimeInterval = 30 * 24 * 60 * 60

    struct Registration: Equatable {
        let session: String
        let deviceID: String
        let token: Data
        let environment: String
        let dueToken: String?
    }

    enum Request: Equatable {
        case register(Registration)
        case report(session: String, id: String, cursor: Int64, until: Int64)
        case revoke(server: String, dueToken: String)

        var name: String {
            switch self {
            case .register: "register"
            case .report: "report"
            case .revoke: "revoke"
            }
        }
    }

    private(set) var requests: [Request] = []
    private(set) var mostAtOnce = 0
    private(set) var held: CheckedContinuation<Void, any Error>?
    private var running = 0
    /// Device by due token.
    var active: [String: String] = [:]
    var holdsNext = false
    var refusesSession = false
    var renews = false
    var answer: RelayRegistration?
    var onRegister: ((Registration) throws -> Void)?
    var registerErrors: [any Error] = []
    var reportErrors: [any Error] = []
    var revokeErrors: [any Error] = []

    var registrations: [Registration] {
        requests.compactMap { if case .register(let registration) = $0 { registration } else { nil } }
    }

    var revokedTokens: [String] {
        requests.compactMap { if case .revoke(_, let dueToken) = $0 { dueToken } else { nil } }
    }

    var network: RelayEnrollmentNetwork {
        RelayEnrollmentNetwork(
            session: { owner, sessionCookie in
                if self.refusesSession { throw URLError(.badURL) }
                return FakeSession(server: self, cookie: sessionCookie)
            },
            revoke: { server, dueToken in
                try await self.answer(.revoke(server: server, dueToken: dueToken))
                if !self.revokeErrors.isEmpty { throw self.revokeErrors.removeFirst() }
                self.active[dueToken] = nil
            })
    }

    func register(_ registration: Registration) async throws -> RelayRegistration {
        try await answer(.register(registration))
        try onRegister?(registration)
        if !registerErrors.isEmpty { throw registerErrors.removeFirst() }
        if let dueToken = registration.dueToken {
            active[dueToken] = registration.deviceID
        } else if !active.values.contains(registration.deviceID) {
            throw RelayClientError.notRegistered
        }
        return answer
            ?? RelayRegistration(
                id: "registration-1", deviceId: registration.deviceID,
                expiresAt: Int64((1_800_000_000 + Self.lifetime) * 1_000), includeContent: false)
    }

    func report(session: String, id: String, cursor: Int64, until: Int64) async throws -> Bool {
        try await answer(.report(session: session, id: id, cursor: cursor, until: until))
        if !reportErrors.isEmpty { throw reportErrors.removeFirst() }
        if active.isEmpty { throw RelayClientError.notRegistered }
        return renews
    }

    func release(throwing error: (any Error)? = nil) {
        if let error { held?.resume(throwing: error) } else { held?.resume() }
        held = nil
    }

    private func answer(_ request: Request) async throws {
        requests.append(request)
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        defer { running -= 1 }
        if holdsNext {
            holdsNext = false
            try await withCheckedThrowingContinuation { held = $0 }
        } else {
            await Task.yield()
        }
    }
}

private struct FakeSession: RelayEnrollmentSession {
    let server: FakeServer
    let cookie: String

    func register(
        deviceID: String, token: Data, environment: String, dueToken: String?
    ) async throws -> RelayRegistration {
        try await server.register(
            .init(session: cookie, deviceID: deviceID, token: token, environment: environment, dueToken: dueToken))
    }

    func reportScheduled(registrationID: String, cursor: Int64, untilMilliseconds: Int64) async throws -> Bool {
        try await server.report(session: cookie, id: registrationID, cursor: cursor, until: untilMilliseconds)
    }
}
#endif
