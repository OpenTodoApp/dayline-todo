import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The iPhone's add action (docs/design.md, "Capture", decision D6): an **Add Task**
/// control in the tab bar's bottom accessory, always visible, naming where the task
/// will go ("to Groceries"). It opens Quick Add as a sheet that grows from it. While
/// the tab bar is minimised the accessory sits inline with it and shows only
/// "Add Task", as it does where the destination doesn't fit beside it (issue #404).
struct QuickAddAccessoryButton: View {
    let context: QuickAddContext
    /// Only the "+", over the same width: in the minimised tab bar beside Undo.
    var showsName = true

    /// The zoom transition's source ID.
    static let sourceID = "quick-add-accessory"

    @Environment(\.quickAdd) private var model
    @Environment(\.quickAddNamespace) private var namespace
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    #endif

    var body: some View {
        if let model {
            Button {
                model.present(in: context, from: Self.sourceID)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                    // The action has the first claim on the width (issue #404): where "Add
                    // Task" and the destination don't fit one line ("Aufgabe hinzufügen für
                    // heute" at the largest text size), the destination is left out. VoiceOver
                    // and Voice Control still get it from the accessibility label.
                    ViewThatFits(in: .horizontal) {
                        if showsName {
                            if !isInline, let target = target(model) {
                                HStack(spacing: 8) {
                                    title
                                    // On glass, use the same adaptive foreground as the action.
                                    // The title’s semibold weight distinguishes the two.
                                    Text(verbatim: target)
                                }
                            }
                            title
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .lineLimit(1)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .modifier(QuickAddTransitionSource(id: Self.sourceID, namespace: namespace))
            .accessibilityLabel(accessibilityLabel(model))
            // Voice Control: "Add Task", as shown, whatever destination the label adds.
            .accessibilityInputLabels([Text("Add Task", tableName: "QuickAdd")])
            // The accessory stops growing at the largest standard text size, like the tab
            // bar: at accessibility sizes a long press shows it in the large content viewer.
            .accessibilityShowsLargeContentViewer {
                Label {
                    Text("Add Task", tableName: "QuickAdd")
                } icon: {
                    Image(systemName: "plus")
                }
            }
            .accessibilityIdentifier("quick-add-open")
        }
    }

    /// The action's name, on one line.
    private var title: some View {
        Text("Add Task", tableName: "QuickAdd")
            .fontWeight(.semibold)
    }

    private var isInline: Bool {
        #if os(iOS)
        placement == .inline
        #else
        false
        #endif
    }

    /// "to Inbox", "to Today", "to Groceries" or "for Fri, 12 Dec".
    private func target(_ model: QuickAddModel) -> String? {
        switch context {
        case .inbox:
            String(localized: "to Inbox", table: "QuickAdd", locale: locale)
        case .today:
            String(localized: "to Today", table: "QuickAdd", locale: locale)
        case let .day(day):
            day.start(in: .current).map {
                let date = $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale))
                return String(localized: "for \(date)", table: "QuickAdd", locale: locale)
            }
        case let .project(id):
            StructureNamePresentation.text(.project, model.projects.name(for: id), locale: locale)
                .map { String(localized: "to \($0)", table: "QuickAdd", locale: locale) }
        }
    }

    private func accessibilityLabel(_ model: QuickAddModel) -> Text {
        guard let target = target(model) else { return Text("Add Task", tableName: "QuickAdd") }
        return Text("Add Task, \(target)", tableName: "QuickAdd")
    }
}

#if os(iOS)
extension View {
    /// Puts the Add task control into the tab bar's bottom accessory.
    func quickAddAccessory(context: QuickAddContext) -> some View {
        tabViewBottomAccessory {
            QuickAddAccessoryButton(context: context)
        }
    }
}
#endif
