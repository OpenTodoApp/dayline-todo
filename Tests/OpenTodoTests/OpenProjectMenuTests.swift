#if os(iOS) && targetEnvironment(simulator)
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo
@testable import OpenTodoFeatures

/// A project menu that is open on iPhone or iPad during a server restore (issue #81). SwiftUI would update
/// it, and its entry for the user's project would stand for the next owner's and look the same. So nothing
/// that was opened before the restore may choose that one. Opened again, the menu does. Invented data only.
@Suite("A project menu that is open during a server restore", .serialized)
@MainActor
struct OpenProjectMenuTests {
    private static let projects = [Project(id: "reno", name: "Reno"), Project(id: "garden", name: "Garden")]

    @Test("Add to in Quick Add doesn't take the next owner's project, and keeps the text")
    func addTo() async throws {
        let repository = FixtureRepository(projects: Self.projects, tasks: [])
        let projects = ProjectsModel(repository: repository, status: StatusModel(repository: repository))
        projects.apply(Self.projects)
        let model = QuickAddModel(repository: repository, projects: projects, store: InMemoryQuickAddDraftStore())
        model.present(in: .inbox)
        let form = QuickAddView(model: model, style: .sheet)
            .environment(\.repository, repository)
            .environment(\.quickAddFocusesTitle, false)
        let window = try MenuWindow(form)
        defer { window.close() }
        // Typed into the open form: an editor in a new window first writes its own empty text.
        try await window.settle()
        model.title = "Call the notary"

        try await window.openMenu()
        #expect(model.title == "Call the notary")
        projects.apply(Self.projects, at: try Self.restored())
        let now = try #require(model.projectOptions.first { $0.id == "reno" }).shown
        try await window.settle()
        window.chooseInOpenMenu("Reno")
        try await window.settle()
        #expect(model.shownProject != now)
        #expect(model.projectName == nil)
        #expect(model.title == "Call the notary")

        try await window.openMenu()
        #expect(window.chooseInOpenMenu("Reno"), "The menu opened again offers the project")
        try await window.settle()
        #expect(model.shownProject == now)
        #expect(model.projectName == "Reno")
        #expect(model.title == "Call the notary")
    }

    @Test("The menu above an open task doesn't move it into the next owner's project")
    func move() async throws {
        let task = TaskItem(id: "notary", title: "Call the notary", createdAt: .distantPast)
        let repository = FixtureRepository(projects: Self.projects, tasks: [task])
        let lists = TaskLists(repository: repository)
        lists.projects.apply(Self.projects)
        let model = lists.detailModel(task.id, initialTask: task)
        let window = try MenuWindow(Detail(model: model))
        defer { window.close() }

        try await window.openMenu()
        lists.projects.apply(Self.projects, at: try Self.restored())
        try await window.settle()
        window.chooseInOpenMenu("Reno")
        try await window.settle()
        #expect(try await repository.currentTask(task.id)?.projectID == nil)

        try await window.openMenu()
        #expect(window.chooseInOpenMenu("Reno"), "The menu opened again offers the project")
        try await window.settle()
        #expect(try await repository.currentTask(task.id)?.projectID == "reno")
    }

    /// After a server restore that keeps the account's own "Reno" aside.
    private static func restored() throws -> RestoreMark {
        let json = #"{"value": {"generation": "later", "guarded": [], "withheld": {"reno": ["kept"]}}}"#
        return try JSONDecoder().decode(RestoreMark.self, from: Data(json.utf8))
    }

    /// The menu in a form, as in `TaskDetailScreen`.
    private struct Detail: View {
        let model: TaskDetailModel

        var body: some View {
            Form {
                if let task = model.task, let breadcrumb = model.breadcrumb(calendar: .current) {
                    TaskDetailBreadcrumbMenu(
                        task: task, breadcrumb: breadcrumb, section: nil, projectOptions: model.projectOptions,
                        model: model)
                }
            }
        }
    }
}

/// A view in a real window whose lowest menu is the one with the projects.
@MainActor
private final class MenuWindow {
    private let window: UIWindow
    /// Of the menu that was opened last, also once its control is gone.
    private var opened: UIContextMenuInteraction?

    init(_ view: some View) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController = UIHostingController(rootView: view.environment(\.locale, Locale(identifier: "en")))
        window.makeKeyAndVisible()
    }

    func close() {
        opened?.dismissMenu()
        window.isHidden = true
        window.rootViewController = nil
    }

    func openMenu() async throws {
        opened?.dismissMenu()
        try await wait("The earlier menu did not close") {
            openMenu == nil && menuButton?.contextMenuInteraction != nil
        }
        let button = try #require(menuButton)
        opened = button.contextMenuInteraction
        button.performPrimaryAction()
        try await wait("The menu never opened with its projects") { action("Reno") != nil && action("Garden") != nil }
    }

    /// Chooses as a tap does, and closes the menu.
    /// - Returns: `false` when no menu is open, or none with that entry.
    @discardableResult
    func chooseInOpenMenu(_ title: String) -> Bool {
        guard let action = action(title) else { return false }
        action.performWithSender(nil, target: nil)
        opened?.dismissMenu()
        return true
    }

    /// The open menu follows an update with a later turn of the run loop.
    func settle() async throws { try await Task.sleep(for: .milliseconds(600)) }

    private var openMenu: UIMenu? {
        var menu: UIMenu?
        opened?.updateVisibleMenu {
            menu = $0
            return $0
        }
        return menu
    }

    private func action(_ title: String) -> UIAction? {
        func actions(in menu: UIMenu) -> [UIAction] {
            menu.children.flatMap { child in
                (child as? UIMenu).map(actions) ?? [child as? UIAction].compactMap { $0 }
            }
        }
        return openMenu.flatMap { actions(in: $0).first { $0.title == title } }
    }

    private var menuButton: UIControl? {
        func controls(in view: UIView) -> [UIControl] {
            ((view as? UIControl).map { [$0] } ?? []) + view.subviews.flatMap(controls)
        }
        return controls(in: window).filter { $0.showsMenuAsPrimaryAction && !$0.isHidden && $0.window != nil }
            .max { $0.convert($0.bounds, to: window).maxY < $1.convert($1.bounds, to: window).maxY }
    }

    private func wait(_ problem: Comment, until isReady: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        repeat {
            window.layoutIfNeeded()
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(32))
        } while ContinuousClock.now < deadline
        Issue.record(problem)
        throw CancellationError()
    }
}
#endif
