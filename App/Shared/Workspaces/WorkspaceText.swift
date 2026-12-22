import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The workspace switcher's texts (issue #196), from Workspaces.xcstrings. The wording
/// follows the web app's (upstream web/src/locales, v1.15.0).
enum WorkspaceText {
    /// "Workspace": the switcher's accessibility label.
    static var title: Text { Text("Workspace", tableName: "Workspaces") }

    /// A workspace's name: the default workspace's untouched "Personal" translated, any
    /// other name as the server sends it.
    static func name(of workspace: Workspace) -> Text {
        if workspace.usesTranslatedDefaultName { return Text("Personal", tableName: "Workspaces") }
        return Text(verbatim: workspace.name)
    }

    /// "Server · Workspace", for a row that has to name its server itself.
    static func title(of workspace: Workspace, on server: String) -> String {
        let name =
            workspace.usesTranslatedDefaultName
            ? String(localized: "Personal", table: "Workspaces") : workspace.name
        return server + " · " + name
    }

    /// Under a workspace's name in the menu: its open Inbox and Today tasks.
    static func counts(_ counts: WorkspaceCounts) -> Text {
        Text("\(counts.inbox) in Inbox · \(counts.today) today", tableName: "Workspaces")
    }

    /// At the end of the menu: the app switches workspaces; the web app manages them.
    static var managedInWebApp: Text {
        Text("Create and manage workspaces in the OpenTodo web app.", tableName: "Workspaces")
    }

    /// The switcher's accessibility hint.
    static var hint: Text {
        Text("Shows the lists, projects and labels of another workspace.", tableName: "Workspaces")
    }
}
