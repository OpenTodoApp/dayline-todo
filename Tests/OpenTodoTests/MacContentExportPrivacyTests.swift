#if os(macOS)
import AppKit
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// What the Mac hands outside its windows while the account session restricts exposure
/// (issue #81): Services, Copy, Print and the Quick Entry panel. Invented data only.
@MainActor
@Suite("Mac exports follow the session's privacy policy", .serialized)
struct MacContentExportPrivacyTests {
    // MARK: - The policy

    @Test(
        "Only a policy that discloses everything lets content leave the windows",
        arguments: [
            (IntegrationPrivacy.legacy, true),
            (.unknown, false),
            (.locked("account"), false),
            (.unlocked("account"), false),
            // A grant for one account is not a grant for whichever window asks.
            (.unlocked("account", allowsDecryptedExport: true), false),
            (.unencrypted("account"), false),
            (.reported("account"), false),
        ])
    func policy(privacy: IntegrationPrivacy, allows: Bool) {
        #expect(MacContentExport.allows(privacy) == allows)
    }

    @Test("The windows go on for an account that was only reported as encrypted, and for no other withheld one")
    func reportedAccount() {
        #expect(MacContentExport.allows(IntegrationPrivacy.reported("account").ignoringReport))
        for privacy in [IntegrationPrivacy.unknown, .locked("account"), .unlocked("account")] {
            #expect(!MacContentExport.allows(privacy.ignoringReport))
        }
    }

    // MARK: - Services

    @Test("Services sends nothing while the session keeps content in the windows")
    func servicesWithheld() {
        let services = MacServices()
        services.allowsExport = { false }
        let commands = MacWindowCommands(undo: MacUndoMenu(firstResponder: { nil }, send: { _ in }))
        commands.provideServicesText { "Private title\n  private note" }
        services.window(commands, appearsActive: true)

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("unchanged", forType: .string)
        #expect(services.requestor(sendType: .string, returnType: nil) == nil)
        #expect(!services.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.string(forType: .string) == "unchanged")

        // An ordinary launch sends the selection as before.
        services.allowsExport = { true }
        #expect(services.requestor(sendType: .string, returnType: nil) as? MacServices === services)
        #expect(services.writeSelection(to: pasteboard, types: [.string]))
        #expect(pasteboard.string(forType: .string) == "Private title\n  private note")
    }

    // MARK: - Quick Entry

    /// An account's data: the fixtures and the demo are always shown, whatever the policy.
    private static let owner = RouteOwner.account(AccountID(rawValue: "account"))

    private func makeController(
        _ bridge: QuickAddIntentBridge, draft: InMemoryQuickAddDraftStore
    ) -> QuickEntryController {
        QuickEntryController(
            bridge: bridge, draftStore: { draft },
            shortcut: QuickEntryShortcutModel(store: InMemoryQuickEntryShortcutStore(), registrar: NoRegistrar()))
    }

    @Test(
        "Quick Entry shows no form, project or draft while the session is restricted",
        arguments: [IntegrationPrivacy.unknown, .locked("account"), .unlocked("account"), .unlocked("other")])
    func quickEntryWithheld(privacy: IntegrationPrivacy) async {
        let bridge = QuickAddIntentBridge()
        let draft = InMemoryQuickAddDraftStore()
        let controller = makeController(bridge, draft: draft)
        let repository = FixtureRepository(projects: [Project(id: "p", name: "Private project")], tasks: [])
        bridge.follow(repository, owner: Self.owner)
        bridge.applyPrivacy(privacy)
        defer {
            controller.close()
            bridge.follow(nil)
        }

        await controller.present(from: .service, title: "Private title", notes: QuickAddNotes("private note"))
        #expect(controller.panel?.isVisible == true)
        #expect(controller.shownContent == .unavailable)
        // Nothing was read into a session, and the sent text went nowhere.
        #expect(controller.session == nil)
        #expect(draft.draft == nil)
    }

    @Test("Quick Entry shows its form on an ordinary launch, and for an account without encryption")
    func quickEntryOrdinary() async throws {
        let bridge = QuickAddIntentBridge()
        let controller = makeController(bridge, draft: InMemoryQuickAddDraftStore())
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: Self.owner)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        #expect(bridge.privacy == .legacy)
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
        #expect(controller.session != nil)
        controller.close()

        bridge.applyPrivacy(.unencrypted("account"))
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
    }

    @Test("An account that is reported as encrypted while the panel is open keeps its form and its draft")
    func quickEntryReported() async throws {
        let bridge = QuickAddIntentBridge()
        let draft = InMemoryQuickAddDraftStore()
        let controller = makeController(bridge, draft: draft)
        bridge.follow(FixtureRepository(projects: [], tasks: []), owner: Self.owner)
        defer {
            controller.close()
            bridge.follow(nil)
        }
        await controller.present(from: .menu)
        let session = try #require(controller.session)
        session.model.title = "Private title"

        bridge.applyPrivacy(.reported("account"))
        #expect(controller.shownContent == .form)
        #expect(controller.session === session)
        #expect(session.model.title == "Private title")
        controller.close()
        await controller.present(from: .menu)
        #expect(controller.shownContent == .form)
        #expect(controller.session?.model.title == "Private title")
    }
}
#endif
