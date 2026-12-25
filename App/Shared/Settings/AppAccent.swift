import Foundation
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

extension View {
    /// The accent the user chose in Settings › Appearance (Iris by default): the tint of
    /// every control below, and the environment's ``AccentColorChoice`` for `.accentFill`
    /// and `.onAccent`. Follows light and dark mode and Increase Contrast.
    ///
    /// Text and symbols in the accent use `.accentText`, not `.tint`: on the Mac in dark
    /// mode it is lighter than the tint, so it reaches 4.5:1 on the window background, and
    /// the tint keeps 3:1 behind the white of the system's controls (issue #413).
    func appAccent() -> some View {
        modifier(AppAccent())
    }
}

/// Implements `View.appAccent()`.
private struct AppAccent: ViewModifier {
    /// Runs ``SettingsLaunchOptions/resetIfRequested(_:)`` once, before the first read.
    private static let resetSettings: Void = SettingsLaunchOptions.resetIfRequested()

    @AppStorage(AccentPreference.key) private var accent = AccentColorChoice.default

    init() {
        _ = Self.resetSettings
    }

    func body(content: Content) -> some View {
        content
            .tint(accent.dynamicColor)
            .environment(\.accentColorChoice, accent)
    }
}

/// Launch argument for UI tests: start with the default accent and Weekend day, and the
/// Mac Settings window on its first tab (`-OpenTodoResetSettings YES`). Debug builds
/// only: a Release build ignores these defaults (audit I-14).
enum SettingsLaunchOptions {
    /// The Mac Settings window's selected tab.
    static let macTabKey = "settings.mac.tab"

    static func resetIfRequested(_ defaults: UserDefaults = .standard) {
        #if DEBUG
        // An interrupted UI test may leave this per-project preference enabled.
        // Remove the stored value once so the real toggle can still write it.
        if defaults.bool(forKey: "OpenTodoResetWorkCompleted"), ProcessInfo.processInfo.arguments.contains("--fixtures") {
            defaults.removeObject(forKey: CompletedPreferences.showsCompletedKey(for: ProjectID("fixture-en-project-work")))
        }
        if defaults.bool(forKey: "OpenTodoResetHomeCompleted"), ProcessInfo.processInfo.arguments.contains("--fixtures") {
            defaults.removeObject(forKey: CompletedPreferences.showsCompletedKey(for: ProjectID("fixture-en-project-home")))
        }
        guard defaults.bool(forKey: "OpenTodoResetSettings") else { return }
        for key in [FeedbackPreference.sound, FeedbackPreference.haptics, FeedbackPreference.tone] {
            defaults.removeObject(forKey: key)
        }
        defaults.removeObject(forKey: AccentPreference.key)
        defaults.removeObject(forKey: SidebarStyle.key)
        defaults.removeObject(forKey: TextSizePreference.key)
        defaults.removeObject(forKey: UndoButtonPreference.key)
        defaults.removeObject(forKey: WhenPreferences.weekendDayKey)
        defaults.removeObject(forKey: QuickAddRecognitionPreference.key)
        defaults.removeObject(forKey: QuickAddRecognitionMode.key)
        defaults.removeObject(forKey: macTabKey)
        #endif
    }
}

/// The app and system versions for Copy Diagnostics and About. No device name, no
/// identifiers.
extension SettingsDiagnostics.AppInfo {
    static var current: SettingsDiagnostics.AppInfo {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
        let systemName = "iOS"
        #elseif os(macOS)
        let systemName = "macOS"
        #else
        let systemName = "watchOS"
        #endif
        return SettingsDiagnostics.AppInfo(
            version: info["CFBundleShortVersionString"] as? String ?? "?",
            build: info["CFBundleVersion"] as? String ?? "?",
            system: "\(systemName) \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")
    }
}

/// The system clipboard.
@MainActor
enum SettingsPasteboard {
    static func copy(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
