import Testing
@testable import OpenTodoModel

@Suite("Integration privacy: what Apple integrations may show and change (issue #81)")
struct IntegrationPrivacyTests {
    @Test("Legacy keeps the 1.0 behavior for any account")
    func legacy() {
        let policy = IntegrationPrivacy.legacy
        #expect(policy.isLegacy)
        for account in ["a", "b", nil] as [String?] {
            #expect(policy.disclosure(for: account) == .full)
            #expect(policy.allowsWrites(for: account))
            #expect(policy.showsLists(for: account))
            #expect(policy.showsTitles(for: account))
        }
    }

    @Test("An account without encryption shows everything, for itself only")
    func unencrypted() {
        let policy = IntegrationPrivacy.unencrypted("a")
        #expect(!policy.isLegacy)
        #expect(policy.disclosure(for: "a") == .full)
        #expect(policy.allowsWrites(for: "a"))
        #expect(policy.disclosure(for: "b") == .none)
        #expect(!policy.allowsWrites(for: "b"))
        #expect(policy.disclosure(for: nil) == .none)
        #expect(!policy.allowsWrites(for: nil))
    }

    @Test("Locked and unknown disclose nothing and accept no writes")
    func lockedAndUnknown() {
        for policy in [
            IntegrationPrivacy.locked("a"), IntegrationPrivacy(accountID: "a", encryption: .unknown), .unknown,
        ] {
            #expect(policy.disclosure(for: "a") == .none)
            #expect(!policy.allowsWrites(for: "a"))
            #expect(!policy.showsLists(for: "a"))
            #expect(!policy.showsTitles(for: "a"))
        }
        // An export grant changes nothing while locked.
        let granted = IntegrationPrivacy(accountID: "a", encryption: .locked, allowsDecryptedExport: true)
        #expect(granted.disclosure(for: "a") == .none)
        #expect(!granted.allowsWrites(for: "a"))
    }

    @Test("Reported as encrypted: nothing is disclosed, and only its own account still takes writes")
    func reported() {
        let granted = IntegrationPrivacy(accountID: "a", encryption: .reported, allowsDecryptedExport: true)
        for policy in [IntegrationPrivacy.reported("a"), granted] {
            #expect(!policy.isLegacy)
            #expect(policy.disclosure(for: "a") == .none)
            #expect(!policy.showsLists(for: "a"))
            #expect(!policy.showsTitles(for: "a"))
            #expect(policy.allowsWrites(for: "a"))
            for other in ["b", nil] as [String?] {
                #expect(policy.disclosure(for: other) == .none)
                #expect(!policy.allowsWrites(for: other))
            }
        }
    }

    @Test("Where the report does not count, only that policy becomes the ordinary one")
    func ignoringReport() {
        #expect(IntegrationPrivacy.reported("a").ignoringReport == .legacy)
        for policy in [
            IntegrationPrivacy.legacy, .unencrypted("a"), .unknown, .locked("a"), .unlocked("a"),
            .unlocked("a", allowsDecryptedExport: true),
        ] {
            #expect(policy.ignoringReport == policy)
        }
    }

    @Test("Unlocked accepts writes but exports no decrypted content by default")
    func unlockedDefault() {
        let policy = IntegrationPrivacy.unlocked("a")
        #expect(!policy.allowsDecryptedExport)
        #expect(policy.disclosure(for: "a") == .redacted)
        #expect(policy.allowsWrites(for: "a"))
        #expect(!policy.showsLists(for: "a"))
        #expect(!policy.showsTitles(for: "a"))
    }

    @Test("Unlocked with an explicit grant shows everything, for its own account only")
    func unlockedGranted() {
        let policy = IntegrationPrivacy.unlocked("a", allowsDecryptedExport: true)
        #expect(policy.disclosure(for: "a") == .full)
        #expect(policy.showsLists(for: "a"))
        #expect(policy.disclosure(for: "b") == .none)
        #expect(!policy.allowsWrites(for: "b"))
    }

    @Test("A blank account ID binds to no account")
    func blankAccount() {
        let policy = IntegrationPrivacy(accountID: "", encryption: .off)
        #expect(policy.accountID == nil)
        // Unbound and off is the legacy policy: the 1.0 behavior.
        #expect(policy.isLegacy)
        let locked = IntegrationPrivacy(accountID: "", encryption: .unlocked)
        #expect(locked.disclosure(for: "") == .none)
        #expect(!locked.allowsWrites(for: ""))
    }

    @Test("Disclosure levels are ordered")
    func ordering() {
        #expect(IntegrationPrivacy.Disclosure.none < .redacted)
        #expect(IntegrationPrivacy.Disclosure.redacted < .full)
    }
}
