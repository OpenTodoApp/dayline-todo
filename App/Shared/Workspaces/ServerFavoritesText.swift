import Foundation

/// The texts of ``ServerFavoritesSection`` and ``SidebarEditor``, from Servers.xcstrings.
enum ServerFavoritesText {
    static var favorites: String { String(localized: "Favorites", table: "Servers") }
    static var add: String { String(localized: "Add to Favorites", table: "Servers") }
    static var remove: String { String(localized: "Remove from Favorites", table: "Servers") }

    static var moveUp: String { String(localized: "Move Up", table: "Servers") }
    static var moveDown: String { String(localized: "Move Down", table: "Servers") }
    static var moveToGroup: String { String(localized: "Move to Group", table: "Servers") }
    static var noGroup: String { String(localized: "No Group", table: "Servers") }

    /// Menu items that open the name dialog; its titles are without the ellipsis.
    static var newGroupAction: String { String(localized: "New Group…", table: "Servers") }
    static var renameGroupAction: String { String(localized: "Rename Group…", table: "Servers") }
    static var newGroup: String { String(localized: "New Group", table: "Servers") }
    static var renameGroup: String { String(localized: "Rename Group", table: "Servers") }
    static var deleteGroup: String { String(localized: "Delete Group", table: "Servers") }
    static var groupName: String { String(localized: "Group name", table: "Servers") }
    static var cancel: String { String(localized: "Cancel", table: "Servers") }
    static var save: String { String(localized: "Save", table: "Servers") }

    static var expanded: String { String(localized: "Expanded", table: "Servers") }
    static var collapsed: String { String(localized: "Collapsed", table: "Servers") }

    // MARK: Customize Sidebar

    /// The command that opens the sheet; the sheet's title is without the ellipsis.
    static var customizeSidebarAction: String { String(localized: "Customize Sidebar…", table: "Servers") }
    static var customizeSidebar: String { String(localized: "Customize Sidebar", table: "Servers") }
    static var appliesAtOnce: String {
        String(localized: "Applies only to this device. Changes take effect at once.", table: "Servers")
    }
    static var lists: String { String(localized: "Lists", table: "Servers") }
    /// Below the title of a list that can't be hidden.
    static var alwaysShown: String { String(localized: "Always shown", table: "Servers") }
    static var inboxStays: String {
        String(
            localized: "The Inbox always comes first. Changes take effect at once, only on this device.",
            table: "Servers")
    }
    /// Header above Completed and the Trash, which keep their place at the end.
    static var pinnedToEnd: String { String(localized: "At the Bottom", table: "Servers") }
    static var groupFavorites: String { String(localized: "Group Favorites", table: "Servers") }
    static var groupFavoritesNote: String {
        String(localized: "When this is off, favorites are one list. Your groups are kept.", table: "Servers")
    }
    static var showFavoritesFrom: String { String(localized: "Show Favorites From", table: "Servers") }
    static var hiddenFavoritesNote: String {
        String(localized: "Hidden favorites are not removed.", table: "Servers")
    }
    /// Opens the question, whose button is ``reset``. None of them says "sidebar": the
    /// iPhone's Projects tab has the same sheet.
    static var resetToDefault: String { String(localized: "Reset to Default…", table: "Servers") }
    static var resetQuestion: String { String(localized: "Reset to default?", table: "Servers") }
    static var reset: String { String(localized: "Reset", table: "Servers") }
    static var resetNote: String {
        String(
            localized: "Applies only to this device. Favorites and groups are kept.", table: "Servers")
    }
    static var done: String { String(localized: "Done", table: "Servers") }
}
