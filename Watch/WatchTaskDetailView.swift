import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// A task on the Watch: title, due, status, and one large action. Complete turns into
/// "Mark as not done", which undoes it.
struct WatchTaskDetailView: View {
    let model: WatchTodayModel
    let route: WatchTaskRoute

    var body: some View {
        if model.row(for: route) != nil {
            ScrollView {
                WatchTaskDetailContent(model: model, route: route)
            }
        } else if model.protected.hidesTasks {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    WatchProtectedStatusView(model.protected)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Group {
                if route.list == nil {
                    WatchText("This task is no longer in Today")
                } else {
                    WatchText(LocalizedStringResource("This task is no longer in this list", table: "WatchLists"))
                }
            }
            .foregroundStyle(.secondary)
        }
    }
}

/// What the detail scrolls: the task and its action. A view of its own because the Watch
/// snapshot tests draw it with `ImageRenderer`, which draws nothing for a `ScrollView`.
struct WatchTaskDetailContent: View {
    let model: WatchTodayModel
    let route: WatchTaskRoute

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let row = model.row(for: route) {
            VStack(alignment: .leading, spacing: 12) {
                WatchTaskSummary(row: row, today: model.day, titleFont: .headline)
                // Standard watchOS button styles: full width and at least 44 pt
                // high by themselves, drawn by the system with Liquid Glass.
                if let commandID = row.unassignedCommandID {
                    // For no account yet: nothing to complete, but it can go.
                    Button(role: .destructive) {
                        model.deleteUnassigned(commandID)
                        dismiss()
                    } label: {
                        WatchButtonLabel("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                    .watchButtonBorder()
                } else if row.isCompleted {
                    Button {
                        model.setCompletion(of: route, shown: row, to: false)
                    } label: {
                        WatchButtonLabel("Mark as not done", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.bordered)
                    .watchButtonBorder()
                } else {
                    Button {
                        model.setCompletion(of: route, shown: row, to: true)
                    } label: {
                        WatchButtonLabel("Complete", systemImage: "checkmark")
                            // On the accent fill (audit H-10): black where white is too faint.
                            .onAccentLabel()
                    }
                    .buttonStyle(.borderedProminent)
                    .watchButtonBorder()
                    .handGestureShortcut(.primaryAction)
                }
            }
        }
    }
}
