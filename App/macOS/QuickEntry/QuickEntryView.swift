#if os(macOS)
import OpenTodoFeatures
import OpenTodoDesignSystem
import SwiftUI

/// The Quick Entry panel's content (docs/ux-concept.md §3.3): the app's Quick Add
/// form, 560 pt wide, on system glass. Return saves and Esc cancels through the form's
/// own Add and Cancel buttons; when the form closes (saved or discarded) the panel
/// closes. On a small screen the form keeps inside its visible frame and scrolls
/// (``quickEntrySurface(_:)``).
struct QuickEntryView: View {
    static let width: CGFloat = 560

    @Bindable var model: QuickAddModel
    /// How large the form may get on the panel's screen.
    let room: QuickEntryRoom
    let destination: QuickEntrySwitch
    let onClose: @MainActor () -> Void
    @AccessibilityFocusState private var isProblemFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem = destination.problem {
                Label {
                    problem.fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(StatusTint(.attention))
                }
                .font(.subheadline)
                .padding([.horizontal, .top], 20)
                .accessibilityElement(children: .combine)
                .accessibilityFocused($isProblemFocused)
                .accessibilityIdentifier("quick-entry-switch-problem")
            }
            QuickAddView(model: model, style: .popover)
                .disabled(destination.isChanging)
        }
        .quickEntrySurface(room)
        // VoiceOver reads it; the keyboard stays in the title.
        .onChange(of: destination.problem) { _, problem in
            isProblemFocused = problem != nil
        }
        .onChange(of: model.isPresented) { _, isPresented in
            guard !isPresented else { return }
            // Close after this update: the panel removes this view.
            Task { @MainActor in onClose() }
        }
    }
}

/// A change of server from the panel's destination menu (issue #59).
@MainActor
@Observable
final class QuickEntrySwitch {
    /// The chosen server is being opened: the form takes no typing.
    var isChanging = false
    /// Why the chosen server or workspace is not open, until the panel closes.
    var problem: Text?
}

extension View {
    /// The panel's surface, for the form and the sign-in message: 560 pt wide, or the
    /// screen's room where that is narrower, and as tall as the content up to the room's
    /// height (U4, issue #47). Taller content (a long pasted title, the attached notes, a
    /// failure, a draft problem and a project hint together, a zoomed display) scrolls, so
    /// Add and Cancel never end up behind the Dock or off the screen. Where it fits, nothing
    /// scrolls or bounces, and the surface is exactly as tall as the content.
    func quickEntrySurface(_ room: QuickEntryRoom) -> some View {
        modifier(QuickEntrySurface(room: room))
    }
}

private struct QuickEntrySurface: ViewModifier {
    let room: QuickEntryRoom
    @State private var contentHeight: CGFloat?

    func body(content: Content) -> some View {
        // The text editor receives the draft after the panel's initial fitting pass.
        // Measure the document independently of the viewport, so a change in wrapping
        // updates the hosting controller's size even when the scroll view already fits.
        ScrollView {
            content
                // The scroll view intercepts background drags on this borderless
                // panel. Use the form's top padding and let it scroll with the form.
                .overlay(alignment: .top) {
                    Color.clear
                        .frame(height: 16)
                        .contentShape(Rectangle())
                        .gesture(WindowDragGesture())
                        .accessibilityHidden(true)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height.rounded(.up)
                } action: { height in
                    if height > 0 { contentHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Keep the first line of the title legible at the top edge of the panel.
        .scrollEdgeEffectHidden(true, for: .all)
        .frame(width: min(QuickEntryView.width, room.maxSize.width))
        .frame(height: contentHeight.map { min($0, room.maxSize.height) })
        .frame(maxHeight: room.maxSize.height)
        // Glass; opaque with Reduce Transparency, outlined with Increase Contrast (#413).
        .controlSurface(in: .rect(cornerRadius: Radius.large))
    }
}
#endif
