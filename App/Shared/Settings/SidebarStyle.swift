import OpenTodoDesignSystem
import SwiftUI

enum SidebarStyle: String, CaseIterable {
    static let key = "appearance.sidebarStyle"
    case clear, color, compact

    var title: Text {
        switch self {
        case .clear: Text("SidebarStyle.clear", tableName: "Settings")
        case .color: Text("Colour", tableName: "Settings")
        case .compact: Text("Compact", tableName: "Settings")
        }
    }

    var rowPadding: CGFloat { self == .compact ? 1 : 5 }

    func tint(for icon: SidebarIcon) -> AnyShapeStyle {
        switch self {
        case .clear: return AnyShapeStyle(.accentText)
        case .compact: return AnyShapeStyle(.secondaryText)
        case .color:
            switch icon {
            case .inbox: return AnyShapeStyle(Color.blue)
            case .today: return AnyShapeStyle(Color.orange)
            case .upcoming: return AnyShapeStyle(Color.red)
            case .filters: return AnyShapeStyle(Color.purple)
            case .reporting: return AnyShapeStyle(Color.teal)
            case .projects: return AnyShapeStyle(Color.indigo)
            case .completed: return AnyShapeStyle(Color.green)
            case .trash, .help: return AnyShapeStyle(.secondaryText)
            case .bell: return AnyShapeStyle(Color.primary)
            }
        }
    }
}

enum SidebarIcon: String, CaseIterable {
    case inbox, today, upcoming, filters, reporting, projects, completed, trash, help, bell

    func asset(_ style: SidebarStyle) -> String {
        "sidebar-\(style.rawValue)-\(rawValue)"
    }
}

struct SidebarGlyph: View {
    let icon: SidebarIcon
    let style: SidebarStyle
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 19
    #if os(iOS)
    /// The accent fills the selected row while the sidebar has the focus. A tinted symbol would
    /// vanish on it, so there it is drawn like the row's name.
    @Environment(\.backgroundProminence) private var prominence
    private var tint: AnyShapeStyle {
        prominence == .increased ? AnyShapeStyle(.primary) : style.tint(for: icon)
    }
    #else
    private var tint: AnyShapeStyle { style.tint(for: icon) }
    #endif

    var body: some View {
        Image(decorative: icon.asset(style))
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(tint)
            .accessibilityHidden(true)
    }
}

struct SidebarStyleSettings: View {
    @AppStorage(SidebarStyle.key) private var style = SidebarStyle.clear

    var body: some View {
        Section {
            ForEach(SidebarStyle.allCases, id: \.self) { option in
                SettingsChoiceRow(isSelected: style == option) {
                    style = option
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            sample(option)
                            option.title.fixedSize()
                        }
                        VStack(alignment: .leading) {
                            option.title
                            sample(option)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.title)
                .accessibilityIdentifier("settings-sidebar-\(option.rawValue)")
            }
            #if os(iOS)
            SidebarCustomizeRow()
            #endif
        } header: {
            Text("Sidebar icons", tableName: "Settings")
        }
    }

    private func sample(_ option: SidebarStyle) -> some View {
        HStack(spacing: option == .compact ? 4 : 8) {
            ForEach([SidebarIcon.inbox, .today, .upcoming, .filters], id: \.self) { icon in
                SidebarGlyph(icon: icon, style: option)
            }
        }
    }
}
