import Testing
@testable import OpenTodoFeatures
import OpenTodoCredentials
import OpenTodoModel

// Issue #81: App Intents, Spotlight and shortcuts follow the account session's policy for
// the account an intent target holds; invented sample data is never withheld.

private let ownerA = RouteOwner.account(AccountID(rawValue: "account-a"))
private let ownerB = RouteOwner.account(AccountID(rawValue: "account-b"))

@Suite("Integration privacy for intent targets (issue #81)")
struct IntegrationPrivacyRoutingTests {
    @Test("Legacy keeps every owner as in 1.0")
    func legacy() {
        for owner in [ownerA, ownerB, .demo, .fixtures] {
            #expect(IntegrationPrivacy.legacy.showsLists(for: owner))
            #expect(IntegrationPrivacy.legacy.allowsWrites(for: owner))
        }
    }

    @Test("A locked account's target shows nothing and changes nothing")
    func locked() {
        let policy = IntegrationPrivacy.locked("account-a")
        #expect(policy.disclosure(for: ownerA) == .none)
        #expect(!policy.showsLists(for: ownerA))
        #expect(!policy.showsTitles(for: ownerA))
        #expect(!policy.allowsWrites(for: ownerA))
    }

    @Test("An account reported as encrypted accepts shortcuts and names nothing")
    func reported() {
        let policy = IntegrationPrivacy.reported("account-a")
        #expect(!policy.showsLists(for: ownerA))
        #expect(!policy.showsTitles(for: ownerA))
        #expect(policy.allowsWrites(for: ownerA))
        #expect(!policy.allowsWrites(for: ownerB))
        #expect(policy.showsLists(for: .demo), "Invented data is never withheld")
        for owner in [ownerA, ownerB, .demo, .fixtures] {
            #expect(policy.isReported(owner) == (owner == ownerA), "Complete Task is refused for this one only")
            for other in [IntegrationPrivacy.legacy, .unknown, .locked("account-a"), .unlocked("account-a")] {
                #expect(!other.isReported(owner))
            }
        }
    }

    @Test("An unlocked account accepts shortcuts but names nothing without an export grant")
    func unlocked() {
        let policy = IntegrationPrivacy.unlocked("account-a")
        #expect(policy.disclosure(for: ownerA) == .redacted)
        #expect(!policy.showsLists(for: ownerA))
        #expect(!policy.showsTitles(for: ownerA))
        #expect(policy.allowsWrites(for: ownerA))
        let granted = IntegrationPrivacy.unlocked("account-a", allowsDecryptedExport: true)
        #expect(granted.showsLists(for: ownerA))
        #expect(granted.showsTitles(for: ownerA))
    }

    @Test("A policy for one account never applies to another")
    func otherAccount() {
        for policy in [
            IntegrationPrivacy.unencrypted("account-a"), .unlocked("account-a", allowsDecryptedExport: true),
        ] {
            #expect(policy.disclosure(for: ownerB) == .none)
            #expect(!policy.allowsWrites(for: ownerB))
        }
    }

    @Test("The demo and the fixtures hold invented data and are never withheld")
    func localOwners() {
        for policy in [IntegrationPrivacy.locked("account-a"), .unknown, .unlocked("account-a")] {
            for owner in [RouteOwner.demo, .fixtures] {
                #expect(policy.showsLists(for: owner))
                #expect(policy.allowsWrites(for: owner))
            }
        }
    }
}
