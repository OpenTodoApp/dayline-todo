import OpenTodoFeatures
import SwiftUI

/// Texts about the signed-in servers that several places share, from Servers.xcstrings.
enum ServerText {
    /// What a switch does to the other windows and the other servers.
    static var scope: Text {
        Text(
            "Switching changes all windows. Dayline can also sync your other servers and, with reminders on, show their timed reminders.",
            tableName: "Servers")
    }

    /// The same for a menu, where there is little room.
    static var changesAllWindows: Text { Text("Switching changes all windows.", tableName: "Servers") }

    static var addServer: Text { Text("Add Server…", tableName: "Servers") }
    static var manageServers: Text { Text("Manage Servers…", tableName: "Servers") }
    /// Asks the user to sign in to a server again; "Sign In Again" without the ellipsis is
    /// that server's state.
    static var signInAgain: Text { Text("Sign In Again…", tableName: "Servers") }

    static var nameOnThisDevice: Text {
        #if os(macOS)
        Text("Name on This Mac", tableName: "Servers")
        #else
        Text("Name on This Device", tableName: "Servers")
        #endif
    }

    /// Asks before the sign-in starts; its button is "Sign In…".
    static func signInQuestion(_ server: String) -> String {
        String(localized: "Sign in to “\(server)”?", table: "Servers")
    }
    static var signInReason: Text {
        Text("Its sign-in has expired. Once you’ve signed in, Dayline opens what you chose.", tableName: "Servers")
    }

    static func rename(_ server: String) -> String {
        String(localized: "Rename “\(server)”…", table: "Servers")
    }
    static func switching(to server: String) -> String {
        String(localized: "Switching to \(server)…", table: "Servers")
    }
    /// - Parameter servers: One name, or a list of them.
    static func needSignIn(_ servers: String) -> String {
        String(localized: "Sign in again: \(servers)", table: "Servers")
    }

    static var combinedLists: String { String(localized: "Combined Lists", table: "Servers") }

    /// Takes a list out of the sidebar, from the list's own menu.
    static func hide(_ name: String) -> String { String(localized: "Hide “\(name)”", table: "Servers") }
    static func isHidden(_ name: String) -> String { String(localized: "“\(name)” is hidden.", table: "Servers") }

    /// Where a list stands after VoiceOver moved it: "Projects, 2 of 6".
    static func place(of name: String, position: Int, count: Int) -> String {
        String(localized: "\(name), \(position) of \(count)", table: "Servers")
    }
}

extension SidebarStandardRow {
    /// The list's name as the sidebar shows it, for a sentence or an announcement.
    var name: String {
        switch self {
        case .today: String(localized: "Today")
        case .upcoming: String(localized: "Upcoming")
        case .assigned: String(localized: "Assigned to me", table: "Teams")
        case .filters: String(localized: "Filters & Labels", table: "Filters")
        case .reporting: String(localized: "Reporting", table: "Reporting")
        case .projects: String(localized: "Projects")
        case .completed: String(localized: "Completed", table: "Completed")
        case .trash: String(localized: "Trash", table: "Trash")
        }
    }
}
