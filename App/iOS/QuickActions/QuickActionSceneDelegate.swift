#if os(iOS)
import OpenTodoFeatures
import UIKit

/// The app's `UIApplicationDelegate` on iPhone and iPad, only for what SwiftUI's scenes
/// don't offer: it gives every scene ``QuickActionSceneDelegate``, which receives the Home
/// Screen quick actions (WP-24), and writes the quick actions at launch.
@MainActor
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        AppQuickActions.shared.start()
        return true
    }

    /// SwiftUI still makes and runs the scene; it also calls this delegate's scene methods.
    func application(
        _ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: connectingSceneSession.configuration.name, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = QuickActionSceneDelegate.self
        return configuration
    }
}

/// Receives a tapped Home Screen quick action (``AppQuickActions``): when it launches the
/// app, with the scene that connects; when the app runs, in the scene it brings forward.
/// Either way the window in use takes it, by the request window's rules.
@MainActor
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    #if DEBUG
    private let privacyCover = ScenePrivacyCover()

    func sceneWillResignActive(_ scene: UIScene) {
        coverIfRestricted(scene)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        coverIfRestricted(scene)
    }

    private func coverIfRestricted(_ scene: UIScene) {
        guard let scene = scene as? UIWindowScene,
            !AppIntegrationPrivacy.current.showsLists(for: nil)
        else { return }
        privacyCover.show(in: scene)
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        privacyCover.hide()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        privacyCover.hide()
    }
    #endif

    func scene(
        _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let item = connectionOptions.shortcutItem ?? Self.launchArgumentItem() {
            AppQuickActions.shared.perform(item)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(AppQuickActions.shared.perform(shortcutItem))
    }

    /// UI tests (`-OpenTodoQuickAction upcoming`): the first scene connects as if that quick
    /// action had launched the app. The simulator's Home Screen can't be relied on to show
    /// the menu, so the cold start is tested this way, through the same scene method.
    private static func launchArgumentItem() -> UIApplicationShortcutItem? {
        #if DEBUG
        guard !hasUsedLaunchArgument,
            let name = UserDefaults.standard.string(forKey: "OpenTodoQuickAction"),
            let action = HomeScreenQuickAction(rawValue: name)
        else { return nil }
        hasUsedLaunchArgument = true
        return UIApplicationShortcutItem(type: action.type, localizedTitle: name)
        #else
        nil
        #endif
    }

    #if DEBUG
    private static var hasUsedLaunchArgument = false
    #endif
}

#if DEBUG
/// Each scene covers its own windows, including presented sheets, before the
/// system takes its switcher snapshot. The cover never takes keyboard focus.
@MainActor
final class ScenePrivacyCover {
    private(set) var window: UIWindow?

    func show(in scene: UIWindowScene) {
        guard window == nil else { return }
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.backgroundColor = .systemBackground
        cover.isOpaque = true
        cover.isUserInteractionEnabled = false
        cover.accessibilityElementsHidden = true
        let controller = UIViewController()
        controller.view.backgroundColor = .systemBackground
        cover.rootViewController = controller
        window = cover
        cover.isHidden = false
    }

    func hide() {
        window?.isHidden = true
        window = nil
    }
}
#endif
#endif
