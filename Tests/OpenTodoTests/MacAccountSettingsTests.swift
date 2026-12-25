#if os(macOS)
import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
@testable import OpenTodo

/// Settings › Account on the Mac (issue #57): every server with its state and its details,
/// the way out of an expired sign-in, and the default for new tasks. Invented data only.
@MainActor
@Suite("Mac account settings", .serialized)
struct MacAccountSettingsTests {
    private static let size = CGSize(width: 640, height: 900)

    private func session(_ servers: [(String, AccountStatus)]) async throws -> AccountSession {
        let session = try SwitchingFixture.session(
            of: servers.map { name, status in
                .init(name, status: status, repository: FixtureRepository(projects: [], tasks: []))
            })
        await session.waitUntilOpened()
        return session
    }

    private func reader(
        _ session: AccountSession, onSignIn: @escaping @MainActor (StoredAccount.ID) -> Void = { _ in }
    ) throws -> MacAccessibilityReader {
        let repository = try #require(session.repository)
        let context = SettingsContext(
            account: session.account?.account, accountStatus: session.gate.signInAgainReason,
            status: StatusModel(repository: repository), model: SettingsModel(repository: repository, platform: .mac),
            onSignOut: {}, onSignIn: onSignIn)
        return MacAccessibilityReader(
            size: Self.size,
            MacAccountSettings(context: context)
                .environment(\.serverAccounts, AppAccounts.make(fixtures: session))
                .environment(\.serverNavigation, ServerNavigation()))
    }

    private func eventually(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    @Test("One server has its details, and further ones can be added")
    func oneServer() async throws {
        let reader = try reader(try await session([("Home", .active)]))
        defer { reader.close() }
        let isThere = try await eventually { reader.element("settings-sign-out") != nil }
        #expect(isThere, "\(reader.elements)")
        #expect(reader.element("settings-server-Home") != nil)
        #expect(reader.element("settings-add-server")?.isEnabled == true)
        #expect(reader.element("settings-remove-server")?.isEnabled == true)
        #expect(reader.element("settings-server-name") == nil, "Nothing to tell it from")
        #expect(reader.element("settings-server-sign-in") == nil)
        #expect(reader.element("settings-capture-default") == nil, "One server: its Inbox")
    }

    @Test("Several servers: the open one's details first, and one default for all of them")
    func severalServers() async throws {
        let session = try await session([("Home", .active), ("Work", .active), ("Club", .tokenRejected)])
        let reader = try reader(session)
        defer { reader.close() }
        let isThere = try await eventually {
            ["Home", "Work", "Club"].allSatisfy { reader.element("settings-server-\($0)") != nil }
                && reader.element("settings-capture-default") != nil
        }
        #expect(isThere, "\(reader.elements)")
        #expect(reader.element("settings-server-name") != nil)
        #expect(reader.element("settings-server-open") == nil)
        #expect(reader.element("settings-remove-server")?.isEnabled == true)

        // Another server: it can be opened, but not signed out of unseen.
        reader.selectRow(1)
        let opens = try await eventually { reader.element("settings-server-open")?.isEnabled == true }
        #expect(opens, "\(reader.elements)")
        #expect(reader.element("settings-remove-server")?.isEnabled == false)
        #expect(reader.element("settings-sign-out")?.isEnabled == false)
        #expect(session.account?.id.rawValue == "Home", "Looking at a server doesn't open it")
    }

    @Test("A server whose sign-in expired offers it, the open one included, and stays signed in")
    func expired() async throws {
        let session = try await session([("Club", .tokenRejected), ("Home", .active), ("Gym", .accessExpired)])
        let reader = try reader(session)
        defer { reader.close() }
        let open = try await eventually { reader.element("settings-server-sign-in")?.isEnabled == true }
        #expect(open, "\(reader.elements)")
        reader.selectRow(1)
        let isGone = try await eventually { reader.element("settings-server-sign-in") == nil }
        #expect(isGone)
        reader.selectRow(2)
        let other = try await eventually { reader.element("settings-server-sign-in")?.isEnabled == true }
        #expect(other, "\(reader.elements)")
        #expect(reader.element("settings-server-open") == nil)
        #expect(session.enrolledAccounts.count == 3)
        #expect(session.account?.id.rawValue == "Club")
    }

    @Test("An encryption that has to be confirmed again offers the sign-in, although the stored one works")
    func encryptionUnconfirmed() async throws {
        let session = try await session([("Home", .active)])
        session.gate.markEncryptionUnconfirmed()
        let reader = try reader(session)
        defer { reader.close() }
        let offered = try await eventually { reader.element("settings-server-sign-in")?.isEnabled == true }
        #expect(offered, "\(reader.elements)")
        #expect(session.account?.status == .active)
    }
}
#endif
