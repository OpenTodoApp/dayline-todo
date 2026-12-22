import SwiftUI

/// The Labs sidebar's texts, from Labs.xcstrings. Each key is used here once
/// (`LabSidebarStringsTests` compares this file with the catalog).
enum LabSidebarText {
    static var views: Text { Text("Views", tableName: "Labs") }
    static var allProjects: Text { Text("All Projects", tableName: "Labs") }
    static var newView: Text { Text("New View…", tableName: "Labs") }
    static var newViewTitle: Text { Text("New View", tableName: "Labs") }
    static var renameViewTitle: Text { Text("Rename View", tableName: "Labs") }
    static var viewName: Text { Text("View Name", tableName: "Labs") }
    static var newViewMessage: Text {
        Text("A view shows the projects you add to it and those matching the current filter.", tableName: "Labs")
    }
    static var save: Text { Text("Save", tableName: "Labs") }
    static var cancel: Text { Text("Cancel", tableName: "Labs") }
    static var rename: Text { Text("Rename…", tableName: "Labs") }
    static var deleteView: Text { Text("Delete View", tableName: "Labs") }
    static func viewFilter(_ filter: String) -> Text { Text("Filter: \(filter)", tableName: "Labs") }
    static var filterPrompt: Text { Text("Filter Projects", tableName: "Labs") }
    static var pinned: Text { Text("Favorites", tableName: "Labs") }
    static var hidden: Text { Text("Hidden", tableName: "Labs") }
    static var showHidden: Text { Text("Show Hidden Projects", tableName: "Labs") }
    static var pin: Text { Text("Add to Favorites", tableName: "Labs") }
    static var unpin: Text { Text("Remove from Favorites", tableName: "Labs") }
    static var treeWorkspaces: Text { Text("Workspaces in Project List", tableName: "Labs") }
    static func subprojects(of name: String) -> Text { Text("Sub-projects of \(name)", tableName: "Labs") }
    static var hide: Text { Text("Hide", tableName: "Labs") }
    static var show: Text { Text("Show", tableName: "Labs") }
    static var moveUp: Text { Text("Move Up", tableName: "Labs") }
    static var moveDown: Text { Text("Move Down", tableName: "Labs") }
    static var addToView: Text { Text("Add to View", tableName: "Labs") }
    static var noProjects: Text { Text("No Projects", tableName: "Labs") }
    static var edit: Text { Text("Edit Sidebar", tableName: "Labs") }
    static var flat: Text { Text("Flat Project List", tableName: "Labs") }
    static var reset: Text { Text("Reset Sidebar", tableName: "Labs") }
    static var resetMessage: Text {
        Text("Remove favorites, groups, views and other sidebar settings?", tableName: "Labs")
    }
    static var newGroup: Text { Text("New Favorite Group…", tableName: "Labs") }
    static var groupName: Text { Text("Group Name", tableName: "Labs") }
    static var renameGroup: Text { Text("Rename Group", tableName: "Labs") }
    static var deleteGroup: Text { Text("Delete Group and Keep Favorites", tableName: "Labs") }
    static var moveToGroup: Text { Text("Move Favorite to Group", tableName: "Labs") }
}
