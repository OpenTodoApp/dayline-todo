import Foundation
import Testing
@testable import OpenTodoCredentials

/// Invented values only: no real token, JWT or cookie.
private let token = StoredCredential(value: "ot_test-token-not-real")
private let account = AccountID(rawValue: "account-1")

@Suite("Credential store (in memory)")
struct InMemoryCredentialStoreTests {
    @Test("A credential round-trips with its expiry and acceptance")
    func roundTrip() throws {
        let store = InMemoryCredentialStore()
        let access = StoredCredential(
            value: "header.payload.signature", expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
            acceptedAt: Date(timeIntervalSince1970: 1_700_000_000))
        try store.setCredential(token, .openTodoToken, for: account)
        try store.setCredential(access, .accessToken, for: account)
        #expect(try store.credential(.openTodoToken, for: account) == token)
        #expect(try store.credential(.accessToken, for: account) == access)
        #expect(try store.credential(.openTodoToken, for: AccountID(rawValue: "other")) == nil)
    }

    @Test("Setting replaces; removing a missing item succeeds")
    func replaceAndRemove() throws {
        let store = InMemoryCredentialStore()
        try store.setCredential(token, .openTodoToken, for: account)
        let renewed = StoredCredential(value: "ot_renewed-not-real")
        try store.setCredential(renewed, .openTodoToken, for: account)
        #expect(try store.credential(.openTodoToken, for: account) == renewed)
        try store.removeCredential(.accessToken, for: account)
        try store.removeCredential(.openTodoToken, for: account)
        #expect(try store.credential(.openTodoToken, for: account) == nil)
    }

    @Test("removeAll deletes every kind of one account and nothing of another")
    func removeAll() throws {
        let store = InMemoryCredentialStore()
        let other = AccountID(rawValue: "account-2")
        try store.setCredential(token, .openTodoToken, for: account)
        try store.setCredential(token, .accessToken, for: account)
        #if DEBUG
        try store.setCredential(token, .databaseKey, for: account)
        #endif
        try store.setCredential(token, .shareInboxKey, for: account)
        try store.setCredential(token, .openTodoToken, for: other)
        #expect(try store.accountsWithCredentials() == [account, other])
        try store.removeAll(for: account)
        #expect(try store.accountsWithCredentials() == [other])
        #expect(store.itemCount == 1)
    }

    @Test("An encrypted account's keys need the unlocked device, and a locked one is told apart from a missing key")
    func protectedKinds() {
        let protected = Set(CredentialKind.allCases.filter(\.requiresUnlockedDevice))
        #expect(protected == [.contentKey, .databaseKey, .shareInboxKey])
        #expect(CredentialStoreError.keychain(status: -25308).isDeviceLocked)
        #expect(!CredentialStoreError.keychain(status: -34018).isDeviceLocked)
        #expect(!CredentialStoreError.unreadable.isDeviceLocked)
    }

    @Test("markAccepted writes once and leaves a missing item alone")
    func markAccepted() throws {
        let store = InMemoryCredentialStore()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(try store.markAccepted(.openTodoToken, for: account, at: date) == false)
        try store.setCredential(token, .openTodoToken, for: account)
        #expect(try store.markAccepted(.openTodoToken, for: account, at: date))
        #expect(try store.markAccepted(.openTodoToken, for: account, at: date.addingTimeInterval(60)) == false)
        #expect(try store.credential(.openTodoToken, for: account)?.acceptedAt == date)
    }

    @Test("A failing store throws its error")
    func failure() {
        let store = InMemoryCredentialStore()
        store.setFailure(.keychain(status: -25308))
        #expect(throws: CredentialStoreError.keychain(status: -25308)) {
            try store.credential(.openTodoToken, for: account)
        }
    }

    @Test("Printing never shows the secret")
    func redaction() {
        let secret = StoredCredential(value: "ot_must-not-print")
        let printed = ["\(secret)", String(describing: secret), String(reflecting: secret), dumped(secret)]
        for text in printed { #expect(!text.contains("must-not-print")) }
    }

    @Test("Item names parse back; foreign names are ignored")
    func itemNames() {
        let name = CredentialItemName.account(account, .accessToken)
        #expect(name == "account-1/cf-access-token")
        #expect(CredentialItemName.parse(name)?.0 == account)
        #expect(CredentialItemName.parse(name)?.1 == .accessToken)
        #expect(CredentialItemName.parse("account-1/unknown") == nil)
        #expect(CredentialItemName.parse("/opentodo-token") == nil)
        #expect(CredentialItemName.parse("no-slash") == nil)
    }

    @Test("Expiry")
    func expiry() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(!StoredCredential(value: "x").isExpired(at: now))
        #expect(StoredCredential(value: "x", expiresAt: now).isExpired(at: now))
        #expect(!StoredCredential(value: "x", expiresAt: now.addingTimeInterval(1)).isExpired(at: now))
    }
}

/// Security review S10: the Mac's login keychain is a development convenience only.
@Suite("Login keychain fallback (security review S10)")
struct LoginKeychainFallbackTests {
    @Test("A Debug build may fall back; a Release build never does")
    func byBuild() {
        #expect(LoginKeychainFallback.forBuild(isDebug: true) == .development)
        #expect(LoginKeychainFallback.forBuild(isDebug: false) == .never)
        #if DEBUG
        #expect(LoginKeychainFallback.buildDefault == .development)
        #else
        #expect(LoginKeychainFallback.buildDefault == .never)
        #endif
    }

    @Test("Only a missing entitlement falls back, and only in development")
    func byStatus() {
        let missingEntitlement: Int32 = -34018
        #expect(LoginKeychainFallback.missingEntitlementStatus == missingEntitlement)
        #expect(LoginKeychainFallback.development.allowsLoginKeychain(after: missingEntitlement))
        #expect(!LoginKeychainFallback.never.allowsLoginKeychain(after: missingEntitlement))
        // Locked device, item not found, success: never a reason to look elsewhere.
        for status: Int32 in [-25308, -25300, 0] {
            #expect(!LoginKeychainFallback.development.allowsLoginKeychain(after: status))
            #expect(!LoginKeychainFallback.never.allowsLoginKeychain(after: status))
        }
    }

    @Test("A missing entitlement is told apart from a locked Keychain")
    func signingError() {
        #expect(CredentialStoreError.keychain(status: -34018).isMissingEntitlement)
        #expect(!CredentialStoreError.keychain(status: -25308).isMissingEntitlement)
        #expect(!CredentialStoreError.unreadable.isMissingEntitlement)
    }
}

#if canImport(Security)
/// The real Keychain. Opt-in (`OPENTODO_KEYCHAIN_TESTS=1`), because a command-line test run
/// on a CI Mac may have no unlocked login keychain; the owner runs it on a Mac.
@Suite(
    "Credential store (Keychain)",
    .enabled(if: ProcessInfo.processInfo.environment["OPENTODO_KEYCHAIN_TESTS"] == "1"),
    .serialized)
struct KeychainCredentialStoreTests {
    @Test("Round trip, replace and delete in an isolated service")
    func roundTrip() throws {
        let store = KeychainCredentialStore(service: "OpenTodo credentials tests \(UUID().uuidString)")
        defer { try? store.removeAll(for: account) }
        try store.setCredential(token, .openTodoToken, for: account)
        #expect(try store.credential(.openTodoToken, for: account) == token)
        let renewed = StoredCredential(value: "ot_renewed-not-real", acceptedAt: Date(timeIntervalSince1970: 1))
        try store.setCredential(renewed, .openTodoToken, for: account)
        #expect(try store.credential(.openTodoToken, for: account) == renewed)
        #expect(try store.accountsWithCredentials() == [account])
        try store.removeAll(for: account)
        #expect(try store.credential(.openTodoToken, for: account) == nil)
    }

    #if os(macOS)
    @Test("Content keys never use the Debug login keychain fallback")
    func protectedContentKey() throws {
        for kind in CredentialKind.allCases where kind.requiresUnlockedDevice {
            try checkProtectedKey(kind)
        }
    }

    private func checkProtectedKey(_ kind: CredentialKind) throws {
        let store = KeychainCredentialStore(
            service: "Dayline content key tests \(UUID().uuidString)", loginKeychainFallback: .development)
        defer { try? store.removeAll(for: account) }
        let key = StoredCredential(value: "synthetic content key")
        try store.setCredential(token, .openTodoToken, for: account)
        if store.usesDataProtectionKeychain {
            try store.setCredential(key, kind, for: account)
            #expect(try store.credential(kind, for: account) == key)
            try store.removeCredential(kind, for: account)
            #expect(try store.credential(kind, for: account) == nil)
        } else {
            let missing = CredentialStoreError.keychain(status: LoginKeychainFallback.missingEntitlementStatus)
            #expect(throws: missing) { try store.setCredential(key, kind, for: account) }
            #expect(throws: missing) { _ = try store.credential(kind, for: account) }
        }
        #expect(try store.credential(.openTodoToken, for: account) == token)
    }

    @Test("Without the fallback (a Release build) the login keychain is never used")
    func releaseNeverFallsBack() throws {
        let store = KeychainCredentialStore(
            service: "OpenTodo credentials tests \(UUID().uuidString)", loginKeychainFallback: .never)
        defer { try? store.removeAll(for: account) }
        // Signed with a profile: the data protection keychain works. Without one (this
        // test run on an unsigned build): the call throws the signing error, nothing is
        // stored anywhere.
        do {
            try store.setCredential(token, .openTodoToken, for: account)
            let read = try store.credential(.openTodoToken, for: account)
            #expect(read == token)
        } catch {
            let failure: any Error = error
            #expect((failure as? CredentialStoreError)?.isMissingEntitlement == true)
        }
        #expect(store.usesDataProtectionKeychain)
    }
    #endif
}
#endif

private func dumped(_ value: some Any) -> String {
    var text = ""
    dump(value, to: &text)
    return text
}
