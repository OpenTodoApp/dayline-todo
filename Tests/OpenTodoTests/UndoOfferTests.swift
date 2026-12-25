#if os(iOS)
import Foundation
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// What the iPhone's and iPad's Undo and Redo offer, and that a tap does only what the button
/// said (issue #135). Invented data only.
@MainActor
struct UndoOfferTests {
    private static let milk = TaskItem(id: "milk", title: "Buy milk", createdAt: Date())
    private static let bread = TaskItem(id: "bread", title: "Buy bread", createdAt: Date())

    /// The shell's parts, connected as in `PhoneShell`.
    @MainActor
    private final class Shell {
        let repository = FixtureRepository(projects: [], tasks: [milk, bread])
        let scope = RepositoryUndoScope()
        let undo: UndoCoordinator
        let quickAdd: QuickAddModel
        let stack: NativeUndoRegistrar
        let manager = UndoManager()

        init() {
            undo = UndoCoordinator(repository: repository, toastDuration: .seconds(60), coalescingWindow: .zero)
            let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
            quickAdd = QuickAddModel(repository: repository, projects: projects, store: InMemoryQuickAddDraftStore())
            stack = NativeUndoRegistrar(scope: scope)
            stack.undoManager = manager
            undo.registerSteps(with: stack, quickAdd: quickAdd)
            quickAdd.registerUndo(on: stack, with: undo)
        }

        var offer: UndoOffer? { UndoOffer.current(undo: undo, quickAdd: quickAdd) }

        func tap(_ offer: UndoOffer) { offer.perform(undo: undo, quickAdd: quickAdd, on: stack) }

        func complete(_ task: TaskItem) async -> Bool { await undo.complete(task, at: Date()) }

        func isCompleted(_ task: TaskItem) async -> Bool? { await repository.task(task.id)?.isCompleted }

        func add(_ title: String) async -> TaskID? {
            quickAdd.present(in: .inbox)
            quickAdd.title = title
            guard await quickAdd.save() else { return nil }
            return quickAdd.lastSaved?.task.id
        }
    }

    private func eventually(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<500 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @Test func undoOffersRedoOfTheSameChange() async throws {
        let shell = Shell()
        #expect(shell.offer == nil)
        #expect(await shell.complete(Self.milk))
        let undo = try #require(shell.offer)
        #expect(!undo.isUndone)
        #expect(undo.showsText)

        shell.tap(undo)
        #expect(await eventually { shell.offer?.isUndone == true })
        #expect(await shell.isCompleted(Self.milk) == false)

        // The second tap of a double tap still has the old button: it does nothing.
        shell.tap(undo)
        let redo = try #require(shell.offer)
        #expect(redo.isUndone)

        shell.tap(redo)
        #expect(await eventually { shell.offer?.isUndone == false })
        #expect(await shell.isCompleted(Self.milk) == true)
    }

    @Test func staleButtonLeavesTheNewerChange() async throws {
        let shell = Shell()
        #expect(await shell.complete(Self.milk))
        let stale = try #require(shell.offer)
        #expect(await shell.complete(Self.bread))

        shell.tap(stale)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await shell.isCompleted(Self.milk) == true)
        #expect(await shell.isCompleted(Self.bread) == true)
        #expect(shell.offer?.isUndone == false)
    }

    /// The status text has gone, the button stays and still knows its change.
    @Test func hiddenTextKeepsTheOffer() async throws {
        let shell = Shell()
        #expect(await shell.complete(Self.milk))
        shell.undo.dismissToast()
        let offer = try #require(shell.offer)
        #expect(!offer.showsText)
        shell.tap(offer)
        #expect(await eventually { await shell.isCompleted(Self.milk) == false })
    }

    @Test func quickAddIsUndoneRedoneAndUndoneAgain() async throws {
        let shell = Shell()
        let id = try #require(await shell.add("Buy eggs"))
        let undo = try #require(shell.offer)
        shell.tap(undo)
        #expect(await eventually { shell.offer?.isUndone == true })
        #expect(await shell.repository.task(id)?.isDeleted ?? true)

        shell.tap(try #require(shell.offer))
        #expect(await eventually { shell.offer?.isUndone == false })
        #expect(await shell.repository.task(id)?.isDeleted == false)

        shell.tap(try #require(shell.offer))
        #expect(await eventually { shell.offer?.isUndone == true })
        #expect(await shell.repository.task(id)?.isDeleted ?? true)
    }

    /// Undoing one kind of change after the other always offers the redo of the latest undo.
    @Test func redoNamesTheLatestUndo() async throws {
        let shell = Shell()
        #expect(await shell.complete(Self.milk))
        #expect(await shell.add("Buy eggs") != nil)

        shell.manager.undo()
        #expect(await eventually { shell.quickAdd.lastUndone != nil })
        guard case .save = try #require(shell.offer).change else {
            Issue.record("The save was undone last")
            return
        }
        shell.manager.undo()
        #expect(await eventually { shell.undo.undone != nil })
        guard case .step = try #require(shell.offer).change else {
            Issue.record("The completion was undone last")
            return
        }
        #expect(shell.quickAdd.lastUndone == nil)

        shell.tap(try #require(shell.offer))
        #expect(await eventually { await shell.isCompleted(Self.milk) == true })
    }

    /// After a sign-out nothing is written to the account that was open.
    @Test func closedAccountIsLeftAlone() async throws {
        let shell = Shell()
        #expect(await shell.complete(Self.milk))
        let offer = try #require(shell.offer)
        shell.scope.invalidate()
        shell.tap(offer)
        try await Task.sleep(for: .milliseconds(50))
        #expect(await shell.isCompleted(Self.milk) == true)
    }

    @Test func buttonShowsUntilItIsTurnedOff() throws {
        #expect(UndoButtonPreference.defaultValue)
        let suite = "UndoOfferTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "OpenTodoResetSettings")
        defaults.set(false, forKey: UndoButtonPreference.key)
        SettingsLaunchOptions.resetIfRequested(defaults)
        #expect(defaults.object(forKey: UndoButtonPreference.key) == nil, "UI tests start with the default")
    }
}
#endif
