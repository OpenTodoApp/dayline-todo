import Foundation

/// The texts of ``ServerFavoritesSection``, from Servers.xcstrings.
enum ServerFavoritesText {
    static var favorites: String { String(localized: "Favorites", table: "Servers") }
    /// The accessibility label of the menu beside the section's title.
    static var options: String { String(localized: "Favorites options", table: "Servers") }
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
    /// The accessibility label of a group's menu; its value is the group's name.
    static var groupOptions: String { String(localized: "Group options", table: "Servers") }
    static var cancel: String { String(localized: "Cancel", table: "Servers") }
    static var save: String { String(localized: "Save", table: "Servers") }

    static var expanded: String { String(localized: "Expanded", table: "Servers") }
    static var collapsed: String { String(localized: "Collapsed", table: "Servers") }
}
