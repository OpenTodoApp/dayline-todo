import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// What Siri says when an intent finds no tasks to work on (December 2026 audit, D-3). A
/// signed-in account whose data can't be opened yet (its database failed to open, or the
/// account list is unreadable before the first unlock after a restart) is not "signed
/// out": Siri says the tasks can't be opened right now instead of asking the user to sign
/// in. Every bridge here is the test's own, never the app's.
@Suite("Siri without the account's data")
@MainActor
struct SiriAccountTests {
    @Test func signedOutAsksToSignIn() async {
        let bridge = QuickAddIntentBridge()
        bridge.isAccountDataPending = { false }
        await #expect(throws: TaskIntentError.signedOut) { try await bridge.requiredTarget() }
    }

    @Test func pendingDataIsNotSignedOut() async {
        let bridge = QuickAddIntentBridge()
        bridge.isAccountDataPending = { true }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await bridge.requiredTarget() }
    }

    /// Fixture data and previews: the app never says the data is pending.
    @Test func withoutAnAccountItIsSignedOut() async {
        let bridge = QuickAddIntentBridge()
        await #expect(throws: TaskIntentError.signedOut) { try await bridge.requiredTarget() }
    }

    /// The intent waits for a database that is still opening, then works on it.
    @Test func openedDataIsUsed() async throws {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [], tasks: [])
        let owner = RouteOwner.demo
        // Pending until the database is open, as `AccountSession.isAccountDataPending`.
        bridge.isAccountDataPending = { [unowned bridge] in bridge.intentTarget == nil }
        bridge.waitForAccount = { [unowned bridge] in bridge.follow(repository, owner: owner) }
        let target = try await bridge.requiredTarget()
        #expect(target.owner == owner)
        #expect(target.repository as? FixtureRepository === repository)
    }

    /// Issue #60: a task said while one account was open is never added to the next one.
    @Test func waitingIntentNeverMovesToAnotherAccount() async throws {
        let bridge = QuickAddIntentBridge()
        let ownerA = try #require(RouteOwner(storageValue: "account:a"))
        let ownerB = try #require(RouteOwner(storageValue: "account:b"))
        let (a, b) = (FixtureRepository(projects: [], tasks: []), FixtureRepository(projects: [], tasks: []))
        bridge.follow(a, owner: ownerA)
        bridge.waitForAccount = { [unowned bridge] in
            bridge.follow(nil)
            bridge.follow(b, owner: ownerB)
        }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await bridge.requiredTarget() }

        // Nothing open at the start, then A opened and closed: B is not what was meant either.
        bridge.waitForAccount = nil
        bridge.follow(nil)
        bridge.waitForAccount = { [unowned bridge] in
            bridge.follow(a, owner: ownerA)
            bridge.follow(b, owner: ownerB)
        }
        await #expect(throws: TaskIntentError.accountUnavailable) { try await bridge.requiredTarget() }

        // An intent started now is B's.
        bridge.waitForAccount = nil
        #expect(try await bridge.requiredTarget().owner == ownerB)
    }

    /// At launch the app says "nothing open yet" more than once: that closes no account.
    @Test func pendingLaunchStillOpens() async throws {
        let bridge = QuickAddIntentBridge()
        let owner = try #require(RouteOwner(storageValue: "account:a"))
        let repository = FixtureRepository(projects: [], tasks: [])
        bridge.waitForAccount = { [unowned bridge] in
            bridge.follow(nil)
            bridge.follow(nil)
            bridge.follow(repository, owner: owner)
        }
        #expect(try await bridge.requiredTarget().owner == owner)
    }

    @Test func pendingDataSaysWhatToDo() {
        let text = String(localized: TaskIntentError.accountUnavailable.localizedStringResource)
        #expect(!text.isEmpty)
        #expect(text != String(localized: TaskIntentError.signedOut.localizedStringResource))
    }
}

/// Add Task runs on a locked device (`.alwaysAllowed`, audit R4): it may add, but neither its
/// answer nor the project picker names a project of the account to whoever holds the device.
/// The project names here are invented markers. Every bridge is the test's own.
@Suite("Siri on a locked device")
@MainActor
struct SiriLockedDeviceTests {
    private static let marker = "R4-MARKER project"
    private static let due = Due.floating(CalendarDay(year: 2026, month: 12, day: 18), hour: 9, minute: 0)

    private func text(_ resource: LocalizedStringResource) -> String {
        var resource = resource
        resource.locale = Locale(identifier: "en_GB")
        return String(localized: resource)
    }

    private func bridge(locked: Bool) -> QuickAddIntentBridge {
        let bridge = QuickAddIntentBridge()
        let repository = FixtureRepository(projects: [Project(id: "p", name: Self.marker)], tasks: [])
        bridge.follow(repository, owner: .demo)
        bridge.isDeviceLocked = { locked }
        return bridge
    }

    @Test("Locked: the answer names no project, also when the shortcut has one")
    func lockedAnswer() throws {
        let destination = AddTaskIntent.destination(projectName: Self.marker, mayNameProject: false)
        #expect(destination == .unnamedProject)
        let when = try #require(ShortcutDue.text(for: Self.due))
        let plain = text(AddTaskIntent.answer(title: "Buy milk", destination: destination, due: nil))
        let dated = text(AddTaskIntent.answer(title: "Buy milk", destination: destination, due: Self.due))
        #expect(plain == "Added “Buy milk”.", "Not called the Inbox either")
        #expect(dated == "Added “Buy milk” for \(when).", "The due that was said is still repeated (D-4)")
        #expect(!plain.contains(Self.marker) && !dated.contains(Self.marker))
    }

    @Test("When allowed, the answer names the project; without one, the Inbox")
    func unlockedAnswer() {
        #expect(AddTaskIntent.destination(projectName: Self.marker, mayNameProject: true) == .project(Self.marker))
        #expect(AddTaskIntent.destination(projectName: nil, mayNameProject: false) == .inbox)
        let inbox = text(AddTaskIntent.answer(title: "Buy milk", destination: .inbox, due: nil))
        #expect(inbox == "Added “Buy milk” to the Inbox.")
    }

    @Test("Locked: the project picker offers no project; unlocked it does")
    func projectSuggestions() async {
        #expect(await ProjectEntityQuery.suggestions(from: bridge(locked: true)).isEmpty)
        let unlocked = await ProjectEntityQuery.suggestions(from: bridge(locked: false))
        #expect(unlocked.map(\.name) == [Self.marker])
    }

    @Test("A lock while waiting for the account suppresses project suggestions")
    func lockDuringOpen() async {
        let bridge = bridge(locked: false)
        bridge.waitForAccount = { [weak bridge] in bridge?.isDeviceLocked = { true } }
        #expect(await ProjectEntityQuery.suggestions(from: bridge).isEmpty)
    }

    @Test("A saved project still routes to its ID without disclosing its name while protected")
    func savedProject() async throws {
        let bridge = bridge(locked: true)
        let id = ProjectRef("p", owner: .demo).intentIdentifier
        let saved = await ProjectEntityQuery.saved([id], from: bridge)
        let entity = try #require(saved.first)
        #expect(entity.id == id)
        #expect(!entity.name.contains(Self.marker))
        bridge.isDeviceLocked = { false }
        #expect(await ProjectEntityQuery.saved([id], from: bridge).map(\.name) == [Self.marker])
    }

    @Test("Task and project lookups suppress a result if the device locks or the repository changes")
    func interruptedPicker() async throws {
        let bridge = bridge(locked: false)
        let original = try #require(bridge.intentTarget)
        let locked = await bridge.visibleEntities { _ in
            bridge.isDeviceLocked = { true }
            return [Self.marker]
        }
        #expect(locked.isEmpty)
        #expect(!bridge.mayNameProject(in: original))
        bridge.isDeviceLocked = { false }
        let replaced = await bridge.visibleEntities { _ in
            bridge.follow(FixtureRepository(projects: [], tasks: []), owner: .demo)
            return [Self.marker]
        }
        #expect(replaced.isEmpty)
        #expect(!bridge.mayNameProject(in: original))
    }
}
