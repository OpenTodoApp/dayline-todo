import Foundation

/// Where Settings is shown: a sheet of pushed pages on iPhone, a window with toolbar
/// tabs on the Mac (docs/ux-concept.md §5).
public enum SettingsPlatform: Hashable, Sendable {
    case iPhone
    case mac
}

/// The Settings pages that change real behaviour today (docs/ux-concept.md §5, WP-42).
/// Pages whose every row waits for another package are not listed; their rows are
/// ``UnavailableSetting``s.
public enum SettingsPage: String, CaseIterable, Identifiable, Hashable, Sendable, Codable {
    /// Server, connection, account, server version; Sign Out on the Mac.
    case account
    /// Status, last sync, unsent and failed changes, Sync Now, Copy Diagnostics.
    case sync
    /// The When picker's Weekend day (owner decision of 2026-12-07 in #87) and the
    /// account's "Complete subtasks with parent" (issue #148).
    case planning
    /// Where new tasks go, typed-date recognition.
    case quickAdd
    /// The App Shortcuts and how to bind a global key on the Mac.
    case shortcuts
    /// Reminders as local notifications on or off, and whether they show task titles
    /// (issue #156).
    case notifications
    /// Connection to the Watch, when Today was last sent, Send Today Now (issue #149). On
    /// iPhone only, and only with a paired Watch (``phoneSections(showsAppleWatch:)``).
    case appleWatch
    /// Accent colour.
    case appearance
    /// What leaves the device.
    case privacy
    /// Version, server version, licences.
    case about

    public var id: String { rawValue }

    /// The title's key in the app's `Settings` String Catalog.
    public var titleKey: String {
        switch self {
        case .account: "Account & Server"
        case .sync: "Sync"
        case .planning: "Today & Upcoming"
        case .quickAdd: "Quick Add"
        case .shortcuts: "Shortcuts & Siri"
        case .notifications: "Notifications"
        case .appleWatch: "Apple Watch"
        case .appearance: "Appearance"
        case .privacy: "Privacy"
        case .about: "About"
        }
    }

    /// The SF Symbol of the page's tile (docs/ux-concept.md §4.4).
    public var symbol: String {
        switch self {
        case .account: "server.rack"
        case .sync: "arrow.triangle.2.circlepath"
        case .planning: "sun.max.fill"
        case .quickAdd: "plus"
        case .shortcuts: "command"
        case .notifications: "bell.badge.fill"
        case .appleWatch: "applewatch"
        case .appearance: "paintbrush.fill"
        case .privacy: "hand.raised.fill"
        case .about: "info"
        }
    }

    /// The Mac tab's symbol (outlined, as in the system's Settings windows).
    public var macSymbol: String {
        switch self {
        case .account: "person.crop.circle"
        case .sync: "arrow.triangle.2.circlepath"
        case .planning: "sun.max"
        case .quickAdd: "plus.square"
        case .shortcuts: "command"
        case .notifications: "bell.badge"
        case .appleWatch: "applewatch"
        case .appearance: "paintbrush"
        case .privacy: "hand.raised"
        case .about: "info.circle"
        }
    }

    /// The iPhone sheet's sections below the account card, in order. The account page
    /// opens from the card. Apple Watch follows Notifications (docs/ux-concept.md §5).
    public static let phoneSections: [[SettingsPage]] = [
        [.sync],
        [.planning, .quickAdd, .shortcuts, .notifications, .appleWatch],
        [.appearance, .privacy],
        [.about],
    ]

    /// ``phoneSections`` as the sheet lists them: Apple Watch only while a Watch is paired.
    public static func phoneSections(showsAppleWatch: Bool) -> [[SettingsPage]] {
        phoneSections.map { pages in pages.filter { $0 != .appleWatch || showsAppleWatch } }
    }

    /// The Mac window's tabs, in order. About is a tab too: the standard About panel
    /// cannot show the licences without a credits file. No Apple Watch: the Mac has no
    /// Watch link.
    public static let macTabs: [SettingsPage] = [
        .account, .sync, .planning, .quickAdd, .shortcuts, .notifications, .appearance, .privacy, .about,
    ]

    /// The pages on `platform`.
    public static func pages(on platform: SettingsPlatform) -> [SettingsPage] {
        switch platform {
        case .iPhone: [.account] + phoneSections.flatMap { $0 }
        case .mac: macTabs
        }
    }
}

/// A setting of docs/ux-concept.md §5 that does not work yet, and why. Settings never
/// shows a control that does nothing: the row is hidden, or shown disabled with its
/// reason.
public enum UnavailableSetting: String, CaseIterable, Hashable, Sendable {
    /// Arrive and leave reminders (WP-46, #93).
    case locationReminders
    /// Quick Add's "New tasks go to" choice: Quick Add always starts in the list you're
    /// in; choosing the Inbox instead needs a hook in Quick Add (reported in WP-42).
    /// Shown as that fact, not as a control.
    case quickAddDestination
    /// Alternative app icons: the app icon (WP-39, #69) shipped none.
    case alternateAppIcons
    /// "Day starts at" from the account's preferences: whether the server sends it over
    /// REST is unknown (server-contract Q7).
    case dayStart
    /// Remove Local Copy without signing out: not built; Sign Out removes the copy.
    case removeLocalCopy

    /// How Settings shows an unavailable setting.
    public enum Presentation: Hashable, Sendable {
        /// Not shown.
        case hidden
        /// Shown disabled, with ``UnavailableSetting/reasonKey`` under it.
        case disabled
    }

    /// How it is shown on `platform`.
    public func presentation(on platform: SettingsPlatform) -> Presentation {
        switch (self, platform) {
        case (.quickAddDestination, _): .disabled
        // Since WP-46 the setting is on the Notifications page (iPhone only); no longer
        // "Coming later".
        case (.locationReminders, _): .hidden
        case (.alternateAppIcons, _), (.dayStart, _), (.removeLocalCopy, _):
            .hidden
        }
    }

    /// The page it belongs to, or `nil` for a row of its own on the iPhone sheet's
    /// first page ("Coming later").
    public var page: SettingsPage? {
        switch self {
        case .locationReminders: nil
        case .quickAddDestination: .quickAdd
        case .alternateAppIcons: .appearance
        case .dayStart: .planning
        case .removeLocalCopy: .privacy
        }
    }

    /// The GitHub issue it waits for, if there is one.
    public var issue: Int? {
        switch self {
        case .locationReminders: 93
        case .quickAddDestination, .alternateAppIcons, .dayStart, .removeLocalCopy: nil
        }
    }

    /// The row's title key in the `Settings` String Catalog.
    public var titleKey: String {
        switch self {
        case .locationReminders: "Location Reminders"
        case .quickAddDestination: "New tasks go to"
        case .alternateAppIcons: "App Icon"
        case .dayStart: "Day starts at"
        case .removeLocalCopy: "Remove Local Copy…"
        }
    }

    /// Why it does not work yet: a key in the `Settings` String Catalog, shown under a
    /// disabled row.
    public var reasonKey: String {
        switch self {
        case .locationReminders: "Reminders when you arrive or leave a place aren't built yet."
        case .quickAddDestination:
            "Quick Add starts in the list you're in: a project adds to it, Today and Upcoming set the day, everything else goes to the Inbox."
        case .alternateAppIcons: "The app has one icon."
        case .dayStart: "Your day starts at midnight until the server's day start can be read."
        case .removeLocalCopy: "Sign Out removes this device's copy."
        }
    }

    /// The settings shown disabled on `page` of `platform`.
    public static func disabled(on page: SettingsPage?, platform: SettingsPlatform) -> [UnavailableSetting] {
        allCases.filter { $0.page == page && $0.presentation(on: platform) == .disabled }
    }
}
