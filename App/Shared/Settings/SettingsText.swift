import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

// The names of the Settings model's pages, unavailable rows and accents, from the
// `Settings` String Catalog (Settings.xcstrings, WP-42).
//
// The keys are literals, so Xcode keeps them in the catalog. They are the same keys as
// `SettingsPage.titleKey`, `UnavailableSetting.titleKey` / `reasonKey` and
// `AccentColorChoice.nameKey`; `SettingsStringsTests` (Linux) checks that each has
// English and German text.

extension SettingsPage {
    var title: Text {
        switch self {
        case .account: Text("Account & Server", tableName: "Settings")
        case .sync: Text("Sync", tableName: "Settings")
        case .planning: Text("Today & Upcoming", tableName: "Settings")
        case .quickAdd: Text("Quick Add", tableName: "Settings")
        case .shortcuts: Text("Shortcuts & Siri", tableName: "Settings")
        case .notifications: Text("Notifications", tableName: "Settings")
        case .appleWatch: Text("Apple Watch", tableName: "Settings")
        case .appearance: Text("Appearance", tableName: "Settings")
        case .privacy: Text("Privacy", tableName: "Settings")
        case .about: Text("About", tableName: "Settings")
        }
    }

    /// The tile's colour (docs/ux-concept.md §4.4, as in the system Settings app);
    /// `nil` for the chosen accent. Decorative: the title says what the page is.
    var tileColor: Color? {
        switch self {
        case .account: .gray
        case .sync: .green
        case .planning: .orange
        case .quickAdd: nil
        case .shortcuts: .pink
        case .notifications: .red
        case .appleWatch: .gray
        case .appearance: .indigo
        case .privacy: .blue
        case .about: .gray
        }
    }
}

extension UnavailableSetting {
    var title: Text {
        switch self {
        case .locationReminders: Text("Location Reminders", tableName: "Settings")
        case .quickAddDestination: Text("New tasks go to", tableName: "Settings")
        case .alternateAppIcons: Text("App Icon", tableName: "Settings")
        case .dayStart: Text("Day starts at", tableName: "Settings")
        case .removeLocalCopy: Text("Remove Local Copy…", tableName: "Settings")
        }
    }

    /// Why it does not work yet. Only the settings shown disabled need one.
    var reason: Text {
        switch self {
        case .locationReminders:
            Text("Reminders when you arrive or leave a place aren't built yet.", tableName: "Settings")
        case .quickAddDestination:
            Text(
                "Quick Add starts in the list you're in: a project adds to it, Today and Upcoming set the day, everything else goes to the Inbox.",
                tableName: "Settings")
        case .alternateAppIcons, .dayStart, .removeLocalCopy:
            // Hidden settings show no reason.
            Text(verbatim: "")
        }
    }

    /// The SF Symbol of a row under "Coming later".
    var symbol: String {
        switch self {
        case .locationReminders: "location.fill"
        default: "ellipsis"
        }
    }
}

extension AccentColorChoice {
    var name: Text {
        switch self {
        case .iris: Text("Iris", tableName: "Settings")
        case .ocean: Text("Ocean", tableName: "Settings")
        case .teal: Text("Teal", tableName: "Settings")
        case .grape: Text("Grape", tableName: "Settings")
        case .graphite: Text("Graphite", tableName: "Settings")
        }
    }
}

extension ConnectionMode {
    /// How the app reaches the server, in WP-21's words (SignIn table).
    var text: Text {
        switch self {
        case .tunnelOnly: Text("Connected directly", tableName: "SignIn")
        case .accessLogin: Text("Connected through your Cloudflare Access login", tableName: "SignIn")
        case .accessServiceToken: Text("Connected through a Cloudflare Access service token", tableName: "SignIn")
        }
    }
}

/// A Settings page's tile: a white symbol on a coloured rounded square, as in the
/// system Settings app (docs/ux-concept.md §4.4). Decorative. On the chosen accent the
/// symbol is ``OnAccent`` instead (issue #291): in dark mode the accents are light, and
/// white on them stays below 4.5:1, so it is black there, as on every other accent fill.
struct SettingsTile: View {
    let systemName: String
    /// `nil` for the chosen accent.
    let color: Color?

    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 29

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.55, weight: .medium))
            .foregroundStyle(symbolStyle)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(fill))
            .accessibilityHidden(true)
    }

    private var symbolStyle: AnyShapeStyle {
        color == nil ? AnyShapeStyle(.onAccent) : AnyShapeStyle(.white)
    }

    private var fill: AnyShapeStyle {
        if let color { AnyShapeStyle(color.gradient) } else { AnyShapeStyle(.tint) }
    }
}
