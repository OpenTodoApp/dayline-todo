import OpenTodoFeatures
import SwiftUI

/// Where ``TodayLayout`` is kept: in the app's preferences on this device.
@MainActor
enum TodayLayoutPreference {
    /// Fixture launches (UI tests, demos) keep nothing on the device and start with the list,
    /// or with what a launch argument names (`-OpenTodoTodayLayout timeline`).
    static let store: UserDefaults = {
        let name = "OpenTodoTodayLayoutFixtures"
        guard AppLaunchMode.current != .live, let fixtures = UserDefaults(suiteName: name) else { return .standard }
        fixtures.removePersistentDomain(forName: name)
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        fixtures.set(arguments[TodayLayout.key], forKey: TodayLayout.key)
        return fixtures
    }()
}

/// List or timeline (issue #68): in the iPhone's and iPad's "…" menu of Today.
struct TodayLayoutPicker: View {
    @Binding var layout: TodayLayout

    var body: some View {
        Picker(selection: $layout) {
            ForEach(TodayLayout.allCases, id: \.self) { layout in
                Label {
                    switch layout {
                    case .list: Text("List", tableName: "Timeline")
                    case .timeline: Text("Timeline", tableName: "Timeline")
                    }
                } icon: {
                    Image(systemName: layout == .list ? "list.bullet" : "clock")
                }
                .tag(layout)
            }
        } label: {
            Text("Show Today As", tableName: "Timeline")
        }
        .pickerStyle(.inline)
        .accessibilityIdentifier("today-layout")
    }
}

#if os(macOS)
/// Turns Today's timeline on and off (issue #68): in the Mac's toolbar.
struct TodayTimelineToggle: View {
    @AppStorage(TodayLayout.key, store: TodayLayoutPreference.store) private var layout = TodayLayout.list

    var body: some View {
        Toggle(isOn: showsTimeline) {
            Label {
                Text("Timeline", tableName: "Timeline")
            } icon: {
                Image(systemName: "clock")
            }
        }
        .help(Text("Show Today as a timeline", tableName: "Timeline"))
        .accessibilityIdentifier("toolbar-timeline")
    }

    private var showsTimeline: Binding<Bool> {
        Binding {
            layout == .timeline
        } set: { isOn in
            layout = isOn ? .timeline : .list
        }
    }
}
#endif
