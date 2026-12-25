import SwiftUI

/// Whether the app shows its own Undo button (issue #135): in the iPhone's and iPad's Add Task
/// bar, at the top of an open task and in the Mac window's status. On until it is turned off, and
/// on this device only, for every account. ⌘Z, Edit › Undo, Shake to Undo and the undo of typing
/// don't ask it.
enum UndoButtonPreference {
    static let key = "undo.showsButton"
    static let defaultValue = true
}

struct UndoButtonSettings: View {
    @AppStorage(UndoButtonPreference.key) private var showsButton = UndoButtonPreference.defaultValue

    var body: some View {
        Section {
            Toggle(isOn: $showsButton) { Text("Show Undo button", tableName: "Settings") }
                .accessibilityIdentifier("settings-undo-button")
        } header: {
            Text("Undo")
        } footer: {
            #if os(iOS)
            Text(
                "When it's off, you can still undo by shaking your device or pressing ⌘Z on a keyboard.",
                tableName: "Settings")
            #else
            Text("When it's off, you can still undo with ⌘Z or in the Edit menu.", tableName: "Settings")
            #endif
        }
    }
}
