#if DEBUG
import Foundation
import OpenTodoCredentials
import OpenTodoModel
import Testing
@testable import OpenTodoFeatures

@MainActor
struct LabCaptureDraftTests {
    private let alpha = RouteOwner.account(AccountID(rawValue: "labs-sample-Alpha"))
    private let beta = RouteOwner.account(AccountID(rawValue: "labs-sample-Beta"))

    /// Runs `body` with defaults of its own, removed afterwards.
    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test("A draft comes back unchanged after a relaunch, and only the last one is kept")
    func restores() throws {
        try withDefaults { defaults in
            #expect(LabCaptureDraftStore(defaults: defaults).load() == nil)
            let drafts = [
                LabCaptureDraft(title: " Untrimmed "),
                LabCaptureDraft(title: "Default workspace", destination: WorkspaceRef(nil, owner: alpha)),
                LabCaptureDraft(
                    title: "Plan", destination: WorkspaceRef("team", owner: beta),
                    project: ProjectRef("planning", owner: beta)),
            ]
            for draft in drafts {
                LabCaptureDraftStore(defaults: defaults).save(draft)
                #expect(LabCaptureDraftStore(defaults: defaults).load() == draft)
            }
        }
    }

    @Test("The accounts of the sample coordinator are the ones a draft may name")
    func matchesSamples() async throws {
        let coordinator = try AccountCoordinator.samples()
        let owners = coordinator.servers.map(\.id)
        await coordinator.close()
        #expect(Set(owners) == [alpha, beta])
    }

    @Test("Only the exact workspace of the exact server counts as available")
    func exactMembership() {
        let team = WorkspaceRef("team", owner: alpha)
        let draft = LabCaptureDraft(title: "Task", destination: team)
        #expect(draft.canSave(sources: [WorkspaceRef("team", owner: beta), team], project: nil))
        #expect(!draft.canSave(sources: [WorkspaceRef("team", owner: beta)], project: nil))
        #expect(!draft.canSave(sources: [WorkspaceRef(nil, owner: alpha)], project: nil))
        #expect(!draft.canSave(sources: [], project: nil))
        #expect(!LabCaptureDraft(title: "Task").canSave(sources: [team], project: nil))

        let unnamed = LabCaptureDraft(title: "Task", destination: WorkspaceRef(nil, owner: alpha))
        #expect(unnamed.canSave(sources: [WorkspaceRef(nil, owner: alpha)], project: nil))
        #expect(!unnamed.canSave(sources: [team], project: nil))
    }

    @Test("The project must be the draft's own, of the destination's server")
    func exactProject() {
        let team = WorkspaceRef("team", owner: alpha)
        let plan = ProjectRef("planning", owner: alpha)
        let draft = LabCaptureDraft(title: "Task", destination: team, project: plan)
        #expect(draft.canSave(sources: [team], project: plan))
        #expect(!draft.canSave(sources: [team], project: nil))
        #expect(!draft.canSave(sources: [team], project: ProjectRef("shared", owner: alpha)))
        #expect(!draft.canSave(sources: [team], project: ProjectRef("planning", owner: beta)))
        #expect(!LabCaptureDraft(title: "Task", destination: team).canSave(sources: [team], project: plan))

        let foreign = ProjectRef("planning", owner: beta)
        let mixed = LabCaptureDraft(title: "Task", destination: team, project: foreign)
        #expect(!mixed.canSave(sources: [team], project: foreign))
    }

    @Test("A blank title can't be saved", arguments: ["", "  ", "\n\t "])
    func blankTitle(_ title: String) {
        let team = WorkspaceRef("team", owner: alpha)
        #expect(!LabCaptureDraft(title: title, destination: team).canSave(sources: [team], project: nil))
    }

    @Test("A draft outlives its destination without moving, and can be saved once it is back")
    func staleDestination() throws {
        try withDefaults { defaults in
            let team = WorkspaceRef("team", owner: alpha)
            let plan = ProjectRef("planning", owner: alpha)
            let draft = LabCaptureDraft(title: "Task", destination: team, project: plan)
            LabCaptureDraftStore(defaults: defaults).save(draft)
            let restored = try #require(LabCaptureDraftStore(defaults: defaults).load())
            #expect(!restored.canSave(sources: [WorkspaceRef(nil, owner: alpha)], project: nil))
            #expect(restored == draft)
            #expect(restored.canSave(sources: [team], project: plan))
        }
    }

    @Test(
        "A draft naming any other owner is never written, returned or saveable",
        arguments: [
            RouteOwner.account(AccountID(rawValue: "0b1d6a52-real")),
            .account(AccountID(rawValue: "labs-sample-Gamma")),
            .account(AccountID(rawValue: "labs-sample-alpha")),
            .demo, .fixtures,
        ])
    func invalidOwner(_ owner: RouteOwner) throws {
        try withDefaults { defaults in
            let store = LabCaptureDraftStore(defaults: defaults)
            let kept = LabCaptureDraft(title: "Kept", destination: WorkspaceRef("team", owner: alpha))
            let foreign = WorkspaceRef("team", owner: owner)
            let project = ProjectRef("planning", owner: owner)
            let invalid = [
                LabCaptureDraft(title: "Task", destination: foreign),
                LabCaptureDraft(title: "Task", project: project),
                LabCaptureDraft(title: "Task", destination: kept.destination, project: project),
            ]
            #expect(!invalid[0].canSave(sources: [foreign], project: nil))
            for draft in invalid {
                store.clear()
                store.save(draft)
                #expect(defaults.object(forKey: LabCaptureDraftStore.key) == nil)
                store.save(kept)
                store.save(draft)
                #expect(store.load() == kept)
                // The same draft, written by something else.
                defaults.set(try stored(draft), forKey: LabCaptureDraftStore.key)
                #expect(store.load() == nil)
            }
        }
    }

    @Test("Clearing removes the draft and nothing else")
    func clearing() throws {
        try withDefaults { defaults in
            defaults.set("other", forKey: "OpenTodoLabSidebar")
            let store = LabCaptureDraftStore(defaults: defaults)
            store.save(LabCaptureDraft(title: "Task"))
            store.clear()
            #expect(store.load() == nil)
            #expect(defaults.object(forKey: LabCaptureDraftStore.key) == nil)
            #expect(defaults.string(forKey: "OpenTodoLabSidebar") == "other")
        }
    }

    @Test(
        "Data that can't be read whole gives no draft, never one with less in it",
        arguments: [
            "", "not json", "{}",
            #"{"version":2,"draft":{"title":"Task","destination":null,"project":null}}"#,
            #"{"version":1,"draft":{"title":"Task","destination":null}}"#,
            #"{"version":1,"draft":{"title":"Task","project":null}}"#,
            #"{"version":1,"draft":{"destination":null,"project":null}}"#,
            #"{"version":1,"draft":{"title":"Task","destination":{"owner":"account:labs-sample-Alpha"},"project":null}}"#,
            #"{"version":1,"draft":{"title":"Task","destination":{"owner":"account:","value":null},"project":null}}"#,
            #"{"version":1,"draft":{"title":"Task","destination":null,"project":{"owner":"account:labs-sample-Alpha"}}}"#,
        ])
    func malformed(_ json: String) throws {
        try withDefaults { defaults in
            defaults.set(Data(json.utf8), forKey: LabCaptureDraftStore.key)
            #expect(LabCaptureDraftStore(defaults: defaults).load() == nil)
        }
    }

    @Test("The stored form is readable, so the malformed cases fail for their own reason")
    func wellFormed() throws {
        try withDefaults { defaults in
            let json = #"{"version":1,"draft":{"title":"Task","destination":null,"project":null}}"#
            defaults.set(Data(json.utf8), forKey: LabCaptureDraftStore.key)
            #expect(LabCaptureDraftStore(defaults: defaults).load() == LabCaptureDraft(title: "Task"))
            defaults.set("Task", forKey: LabCaptureDraftStore.key)
            #expect(LabCaptureDraftStore(defaults: defaults).load() == nil)
        }
    }

    private func stored(_ draft: LabCaptureDraft) throws -> Data {
        struct Stored: Encodable {
            var version = 1
            var draft: LabCaptureDraft
        }
        return try JSONEncoder().encode(Stored(draft: draft))
    }
}
#endif
