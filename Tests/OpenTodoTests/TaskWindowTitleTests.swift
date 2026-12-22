#if os(iOS)
import Foundation
import Testing
import UIKit
@testable import OpenTodo

/// A task's own window is named after its task in the window list and the app switcher, where
/// every task's window was "Task" (audit E-11).
@MainActor
struct TaskWindowTitleTests {
    @Test("The window has the task's title, never an encrypted one")
    func title() {
        let english = Locale(identifier: "en")
        #expect(SceneTitle.title(ofTask: "Pay the electricity bill", locale: english) == "Pay the electricity bill")
        #expect(SceneTitle.title(ofTask: "enc:v1:aW52ZW50ZWQ=", locale: english) == "Encrypted title")
        let untitled = SceneTitle.title(ofTask: nil)
        #expect(SceneTitle.title(ofTask: "Private task", exposure: .restricted) == untitled)
        #expect(!untitled.isEmpty, "Until the task has loaded the window is a task's")
        #expect(SceneTitle.title(ofTask: "") == untitled)
    }

    @Test("The title goes to the window's scene")
    func sceneTitle() throws {
        let window = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first)
        let scene = try #require(window.windowScene)
        let previous = scene.title
        defer { scene.title = previous }
        let view = SceneTitle.SceneTitleView()
        view.title = "Pay the electricity bill"
        window.addSubview(view)
        defer { view.removeFromSuperview() }
        #expect(scene.title == "Pay the electricity bill")
        view.title = "Call the plumber"
        #expect(scene.title == "Call the plumber")
    }

    /// While the account changes, the previous content's view fades out behind the next one's
    /// (issue #54).
    @Test("A task's title leaves the scene with its content, and never replaces the next one's")
    func titleLeavesWithTheContent() throws {
        let window = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first)
        let scene = try #require(window.windowScene)
        let previous = scene.title
        defer { scene.title = previous }
        scene.title = nil
        let unnamed = scene.title

        let (old, next) = (SceneTitle.SceneTitleView(), SceneTitle.SceneTitleView())
        old.title = "Home's task"
        window.addSubview(old)
        #expect(scene.title == "Home's task")
        next.title = "Task"
        window.addSubview(next)
        #expect(scene.title == "Task")
        old.title = "Home's task, renamed"
        #expect(scene.title == "Task", "A late change of the previous content")
        old.removeFromSuperview()
        #expect(scene.title == "Task")
        next.removeFromSuperview()
        #expect(scene.title == unnamed, "Nothing names a task that is no longer shown")
    }
}
#endif
