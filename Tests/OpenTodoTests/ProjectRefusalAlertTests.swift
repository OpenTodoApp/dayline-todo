#if os(iOS) && targetEnvironment(simulator)
import OpenTodoModel
import OpenTodoRepository
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo
@testable import OpenTodoFeatures

/// A question or a name field that is open on the project page while a server restore gives the project's
/// ID to another owner's (issue #81). What was begun before is refused, and the page has to say so: its
/// rows go and come back during the restore, and the alert must not go with them. Invented data only.
@Suite("A refused change on the project page after a server restore", .serialized)
@MainActor
struct ProjectRefusalAlertTests {
    /// How the next owner's project arrives.
    enum Restore: CaseIterable {
        /// The first answer lists it. Only the page's rows are gone for a moment.
        case direct
        /// Nobody has the project in between.
        case twoSteps
    }

    @Test(
        "New Section says that nothing was saved, and the field opens empty for the next owner's project",
        arguments: Restore.allCases)
    func newSection(_ restore: Restore) async throws {
        let page = try await ProjectPage()
        defer { page.close() }

        try await page.choose("New Section")
        try page.type("Loose boards")
        try await page.restore(restore)
        #expect(page.fieldText == "Loose boards")
        try await page.press("Add")
        try await page.expectRefusal()
        #expect(await page.sectionNames() == ["Walls"])

        try await page.choose("New Section")
        #expect(page.fieldText == "")
        try page.type("Spare screws")
        try await page.press("Add")
        try await page.wait("The new name was not stored") { await page.sectionNames() == ["Walls", "Spare screws"] }
        #expect(page.alertTitle != page.text("Couldn't Make the Change"))
    }

    @Test(
        "Rename in a heading's menu says that nothing was saved, and opens with the name of now",
        arguments: Restore.allCases)
    func rename(_ restore: Restore) async throws {
        let page = try await ProjectPage()
        defer { page.close() }

        try await page.choose("Rename", from: .heading)
        try page.type("Old stone walls")
        try await page.restore(restore)
        #expect(page.fieldText == "Old stone walls")
        try await page.press("Rename")
        try await page.expectRefusal()
        #expect(await page.sectionNames() == ["Walls"])

        try await page.choose("Rename", from: .heading)
        #expect(page.fieldText == "Walls")
        try page.type("Wooden panels")
        try await page.press("Rename")
        try await page.wait("The new name was not stored") { await page.sectionNames() == ["Wooden panels"] }
    }

    @Test(
        "The question before a section is deleted says that nothing was saved, and asked again it deletes",
        arguments: Restore.allCases)
    func deleteSection(_ restore: Restore) async throws {
        let page = try await ProjectPage()
        defer { page.close() }

        try await page.choose("Delete…", from: .heading)
        try await page.restore(restore)
        try await page.press("Delete Section")
        try await page.expectRefusal()
        #expect(await page.sectionNames() == ["Walls"])

        try await page.choose("Delete…", from: .heading)
        try await page.press("Delete Section")
        try await page.wait("The next question deleted nothing") { await page.sectionNames().isEmpty }
    }

    @Test(
        "The question of Archive says that nothing was saved, and asked again it archives",
        arguments: Restore.allCases)
    func archive(_ restore: Restore) async throws {
        let page = try await ProjectPage()
        defer { page.close() }

        try await page.choose("Archive…")
        try await page.restore(restore)
        try await page.press("Archive Project")
        try await page.expectRefusal()
        #expect(await page.isArchived() == false)

        try await page.choose("Archive…")
        try await page.press("Archive Project")
        try await page.wait("The next question archived nothing") { await page.isArchived() }
    }

    @Test("The Sections sheet keeps the name that was typed into it", arguments: Restore.allCases)
    func sectionsSheet(_ restore: Restore) async throws {
        let page = try await ProjectPage()
        defer { page.close() }

        try await page.choose("Sections…") { page.sheetField != nil }
        let field = try #require(page.sheetField)
        field.text = "Rented tools"
        field.sendActions(for: .editingChanged)
        try await page.restore(restore)
        #expect(page.sheetField === field)
        #expect(page.sheetField?.text == "Rented tools")
    }

    @Test("Without a restore a name that can't be stored is refused on the page, and Cancel leaves nothing")
    func ordinaryName() async throws {
        let page = try await ProjectPage(getsNextOwner: false)
        defer { page.close() }

        try await page.choose("New Section")
        try page.type("   ")
        try await page.press("Add")
        try await page.expectRefusal(.emptyName)

        try await page.choose("New Section")
        try page.type("Not this one")
        try await page.press("Cancel")
        try await page.choose("New Section")
        #expect(page.fieldText == "")
        try await page.press("Cancel")
        #expect(await page.sectionNames() == ["Walls"])
    }
}

/// The project page in a real window, with one project and a list of projects that the test changes.
@MainActor
private final class ProjectPage {
    private static let reno = Project(id: "reno", name: "Reno", position: 1)
    private static let garden = Project(id: "garden", name: "Garden", position: 2)

    private let base = FixtureRepository(
        projects: [reno, garden],
        tasks: [TaskItem(id: "hall", title: "Paint the hall", projectID: "reno", createdAt: .distantPast)],
        sections: [ProjectSection(id: "walls", name: "Walls", projectID: "reno", position: 1)])
    private let lists: TaskLists
    private let window: UIWindow
    private var opened: UIContextMenuInteraction?
    /// A list without rows is only empty once the window knows that it was synced.
    private var status: Task<Void, Never>?

    /// With `getsNextOwner` false the project stays the user's, and nothing is refused because of a restore.
    init(getsNextOwner: Bool = true) async throws {
        lists = TaskLists(repository: InterruptedRepository(base, replaced: getsNextOwner ? ["reno"] : []))
        lists.projects.apply([Self.reno, Self.garden])
        status = Task { [status = lists.status] in await status.run() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(
            rootView: NavigationStack { ProjectScreen(lists: lists, projectID: "reno", scrollAnchor: .constant(nil)) })
        window.makeKeyAndVisible()
        try await wait("The page never showed its rows") { self.showsRows }
    }

    func close() {
        status?.cancel()
        opened?.dismissMenu()
        window.isHidden = true
        window.rootViewController = nil
    }

    // MARK: The restore

    /// The project goes and comes back with the same ID and name, and the window hears of the restore.
    func restore(_ restore: ProjectRefusalAlertTests.Restore) async throws {
        let mark = try JSONDecoder().decode(
            RestoreMark.self,
            from: Data(#"{"value": {"generation": "later", "guarded": [], "withheld": {"reno": ["kept"]}}}"#.utf8))
        let gone = try await base.perform(StructureCommand(.deleteProject("reno")))
        if restore == .twoSteps { lists.projects.apply([Self.garden], at: mark) }
        try await wait("The page kept its rows") { !self.showsRows }
        _ = try await base.undo(gone)
        lists.projects.apply([Self.reno, Self.garden], at: mark)
        try await wait("The page never got its rows back") { self.showsRows }
        // An open alert that goes with the rows is replaced a moment later. The next steps then act on the
        // new one, as the user would.
        try await Task.sleep(for: .milliseconds(600))
    }

    func sectionNames() async -> [String] {
        var sections = base.sections("reno").makeAsyncIterator()
        return await sections.next()?.map(\.name) ?? []
    }

    func isArchived() async -> Bool {
        (try? await base.currentProjects())?.first { $0.id == "reno" }?.isArchived ?? false
    }

    // MARK: The page

    /// The page's own list. A sheet over the page has one too.
    private var rows: UICollectionView? {
        window.rootViewController.flatMap { Self.views(UICollectionView.self, in: $0.view).first { !$0.isHidden } }
    }
    /// The section's heading comes with the rows. Before, the list can be there without them.
    private var showsRows: Bool { button(of: .heading) != nil }

    enum Menu {
        /// The "…" in the bar.
        case more
        /// The section's heading, on a long press.
        case heading
    }

    /// Chooses an entry of a menu as a tap does, and waits for what it opens.
    func choose(_ key: String, from menu: Menu = .more, opens: (() -> Bool)? = nil) async throws {
        let title = text(key)
        try await wait("Something is still over the page") { self.top == nil }
        opened = nil
        var restoreAnimations = false
        defer {
            if restoreAnimations { UIView.setAnimationsEnabled(true) }
        }
        try await wait("The menu doesn't offer \(title)") {
            self.open(menu)
            // Choose the visible action on this turn. The menu can close before a second lookup.
            guard let action = self.action(title) else { return false }
            // SwiftUI presents New Section on a later turn. Keep animations off until it appears.
            if key == "New Section", UIView.areAnimationsEnabled {
                restoreAnimations = true
                UIView.setAnimationsEnabled(false)
            }
            action.performWithSender(nil, target: nil)
            return true
        }
        opened?.dismissMenu()
        try await wait("\(title) opened nothing") {
            // A slow layout can start the presentation on the last check. Let UIKit
            // finish this turn before checking that the alert is ready for input.
            if key == "New Section", let alert = self.top as? UIAlertController, alert.isBeingPresented {
                await withCheckedContinuation { continuation in
                    let endOfTurn = CFRunLoopObserverCreateWithHandler(
                        nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
                    ) { _, _ in continuation.resume() }
                    CFRunLoopAddObserver(CFRunLoopGetMain(), endOfTurn, .commonModes)
                }
            }
            return opens?() ?? (self.alert != nil)
        }
    }

    /// Opens the menu of the page's button. The page may make a button anew, and then its open menu is gone.
    private func open(_ menu: Menu) {
        guard let button = button(of: menu), let interaction = button.contextMenuInteraction, interaction !== opened
        else { return }
        opened = interaction
        switch menu {
        case .more: button.performPrimaryAction()
        case .heading:
            // A tap folds the section and a long press opens the menu, which a test can't do. For a moment
            // the tap opens the same menu.
            button.showsMenuAsPrimaryAction = true
            button.performPrimaryAction()
            button.showsMenuAsPrimaryAction = false
        }
    }

    private func button(of menu: Menu) -> UIControl? {
        let place: UIView? = menu == .heading ? rows : window
        return place.flatMap { place in
            Self.views(UIControl.self, in: place).first {
                !$0.isHidden && $0.window != nil && $0.contextMenuInteraction != nil
                    && $0.showsMenuAsPrimaryAction == (menu == .more)
            }
        }
    }

    private func action(_ title: String) -> UIAction? {
        func actions(in menu: UIMenu) -> [UIAction] {
            menu.children.flatMap { child in
                (child as? UIMenu).map(actions) ?? [child as? UIAction].compactMap { $0 }
            }
        }
        var open: UIMenu?
        opened?.updateVisibleMenu {
            open = $0
            return $0
        }
        return open.flatMap { actions(in: $0).first { $0.title == title } }
    }

    // MARK: Alerts, questions and the sheet

    /// The uppermost view controller over the page.
    private var top: UIViewController? {
        var top = window.rootViewController?.presentedViewController
        while let next = top?.presentedViewController { top = next }
        return top
    }

    /// The alert or question over the page, once it has appeared.
    private var alert: UIAlertController? {
        (top as? UIAlertController).flatMap { $0.isBeingPresented || $0.isBeingDismissed ? nil : $0 }
    }
    var alertTitle: String? { alert?.title }
    var fieldText: String? { alert?.textFields?.first?.text }

    /// The field for a new section in the Sections sheet.
    var sheetField: UITextField? {
        guard let sheet = top, !(sheet is UIAlertController) else { return nil }
        return Self.views(UITextField.self, in: sheet.view).first
    }

    func type(_ name: String) throws {
        let field = try #require(alert?.textFields?.first)
        field.text = name
        field.sendActions(for: .editingChanged)
    }

    /// Presses a button of the alert or question as VoiceOver does.
    func press(_ key: String) async throws {
        let title = text(key)
        try await wait("Nothing open has \(title)") { self.alert?.actions.contains { $0.title == title } == true }
        let view = try #require(alert?.view)
        let isPressed = Self.views(UILabel.self, in: view).filter { $0.text == title }.contains { label in
            // The button is one of the views around its title.
            sequence(first: label as UIView, next: \.superview).prefix { $0 !== view }
                .contains { $0.accessibilityActivate() }
        }
        try #require(isPressed, "\(title) can't be pressed")
    }

    /// The alert that names the reason, with OK. Then it goes and nothing is left over the page.
    func expectRefusal(_ failure: StructureFailure = .changed) async throws {
        let title = text("Couldn't Make the Change")
        try await wait("The page didn't say that the change was refused") { self.alertTitle == title }
        #expect(alert?.message == StructureText.failure(failure))
        try await press("OK")
        try await wait("Something is still over the page") { self.top == nil }
    }

    // MARK: Helpers

    func text(_ key: String) -> String { Bundle.main.localizedString(forKey: key, value: nil, table: "Structure") }

    func wait(_ problem: Comment, until isReady: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(8)
        while true {
            // The alert can finish presenting during the last sleep, even if the task resumes late.
            window.layoutIfNeeded()
            if await isReady() { return }
            let now = ContinuousClock.now
            guard now < deadline else { break }
            try await Task.sleep(until: min(now + .milliseconds(32), deadline), clock: .continuous)
        }
        Issue.record(problem)
        throw CancellationError()
    }

    private static func views<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
        ((view as? Kind).map { [$0] } ?? []) + view.subviews.flatMap { views(kind, in: $0) }
    }
}
#endif
