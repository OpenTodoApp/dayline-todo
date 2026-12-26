import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// Issue #81: Siri and Shortcuts follow the account session's ``IntegrationPrivacy``. While
/// an encrypted account is locked or its state unknown, intents change nothing; without an
/// export grant they name nothing and pick nothing, also when unlocked. The project name is
/// an invented marker. Every bridge is the test's own, never the app's.
@Suite("Siri and Shortcuts follow the account's privacy policy (issue #81)")
@MainActor
struct SiriPrivacyTests {
    private static let marker = "P81-MARKER project"
    private static let accountID = "account-a"

    private func make(_ privacy: IntegrationPrivacy) throws -> (QuickAddIntentBridge, IntentTarget) {
        let owner = try #require(RouteOwner(storageValue: "account:\(Self.accountID)"))
        let bridge = QuickAddIntentBridge()
        bridge.follow(FixtureRepository(projects: [Project(id: "p", name: Self.marker)], tasks: []), owner: owner)
        bridge.isDeviceLocked = { false }
        bridge.isScreenLocked = { false }
        bridge.applyPrivacy(privacy)
        return (bridge, try #require(bridge.intentTarget))
    }

    private func savedProjectID(_ target: IntentTarget) -> String {
        ProjectRef("p", owner: target.owner).intentIdentifier
    }

    @Test("Legacy and an account without encryption: as in 1.0")
    func unencrypted() async throws {
        for privacy in [IntegrationPrivacy.legacy, .unencrypted(Self.accountID)] {
            let (bridge, target) = try make(privacy)
            #expect(bridge.showsContent(of: target))
            try bridge.requireWrites(in: target)
            #expect(await ProjectEntityQuery.suggestions(from: bridge).map(\.name) == [Self.marker])
            #expect(await ProjectEntityQuery.saved([savedProjectID(target)], from: bridge).map(\.name) == [Self.marker])
        }
    }

    @Test("Locked or unknown: nothing is written, listed or named")
    func locked() async throws {
        for privacy in [
            IntegrationPrivacy.locked(Self.accountID), .unknown,
            IntegrationPrivacy(accountID: Self.accountID, encryption: .unknown),
        ] {
            let (bridge, target) = try make(privacy)
            #expect(throws: TaskIntentError.accountUnavailable) { try bridge.requireWrites(in: target) }
            #expect(!bridge.showsContent(of: target))
            #expect(!bridge.mayNameProject(in: target))
            #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
            let saved = await ProjectEntityQuery.saved([savedProjectID(target)], from: bridge)
            #expect(saved.map(\.id) == [savedProjectID(target)], "A saved shortcut keeps its project")
            #expect(saved.allSatisfy { !$0.name.contains(Self.marker) })
        }
    }

    @Test("Unlocked without an export grant: shortcuts may write, but name and list nothing")
    func unlockedRedacted() async throws {
        let (bridge, target) = try make(.unlocked(Self.accountID))
        try bridge.requireWrites(in: target)
        #expect(!bridge.showsContent(of: target))
        #expect(!bridge.mayNameProject(in: target))
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
        let saved = await ProjectEntityQuery.saved([savedProjectID(target)], from: bridge)
        #expect(saved.allSatisfy { !$0.name.contains(Self.marker) })
    }

    @Test("Reported as encrypted: it takes a task on a locked device as an ordinary one, and names and lists nothing")
    func reported() async throws {
        let (bridge, target) = try make(.reported(Self.accountID))
        bridge.accountNames = { _ in
            Issue.record("Its name was asked for")
            return nil
        }
        #expect(!bridge.isEncrypted(target))
        #expect(bridge.withholdsContent(of: target))
        #expect(!bridge.showsContent(of: target))
        #expect(!bridge.mayNameProject(in: target))
        #expect(bridge.accountName(of: target) == nil)
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
        let saved = await ProjectEntityQuery.saved([savedProjectID(target)], from: bridge)
        #expect(saved.map(\.id) == [savedProjectID(target)], "A saved shortcut keeps its project")
        #expect(saved.allSatisfy { !$0.name.contains(Self.marker) })
        #expect(throws: TaskIntentError.accountUnavailable) { try bridge.requireQuestions(in: target) }

        bridge.isDeviceLocked = { true }
        bridge.isScreenLocked = { true }
        try bridge.requireWrites(in: target)
        #if os(macOS)
        #expect(QuickEntryController.showsForm(for: target, in: bridge), "Dayline's own panel keeps its draft in reach")
        #endif
    }

    @Test("A policy for another account withholds everything")
    func otherAccount() async throws {
        let (bridge, target) = try make(.unencrypted("account-b"))
        #expect(throws: TaskIntentError.accountUnavailable) { try bridge.requireWrites(in: target) }
        #expect(!bridge.showsContent(of: target))
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
    }

    @Test("A lock while a picker reads the local copy suppresses its result")
    func lockDuringLookup() async throws {
        let (bridge, _) = try make(.unlocked(Self.accountID, allowsDecryptedExport: true))
        let result = await bridge.visibleEntities { _ in
            bridge.applyPrivacy(.locked(Self.accountID))
            return [Self.marker]
        }
        #expect(result.isEmpty)
    }

    @Test("A target that is no longer the open one is never written to")
    func replacedTarget() throws {
        let (bridge, original) = try make(.legacy)
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: original.owner)
        #expect(throws: TaskIntentError.accountUnavailable) { try bridge.requireWrites(in: original) }
    }
}
