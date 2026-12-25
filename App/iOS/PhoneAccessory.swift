#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The content of the tab bar's bottom accessory (docs/design.md, "Add task";
/// docs/ux-concept.md §4.5):
///
/// - normally **Add task** with where the task goes (``QuickAddAccessoryButton``);
/// - after completing a task or another undoable change, "Completed: Buy milk · Undo";
/// - after a Quick Add save, "Added to Inbox · Undo".
///
/// The two status states are the system's own accessory, not a toast of our own. They
/// keep a compact Add task button next to Undo, so capture stays one tap away in
/// every state; a divider sets the two apart. When the status text times out, Add Task takes
/// its place back and Undo stays as a symbol at the end, which names the change before it
/// undoes it (issue #135). After an undo the accessory says what was taken back and offers
/// Redo for as long. Without the Undo button (``UndoButtonPreference``) only the texts show.
/// At the accessibility text sizes the status shows above the accessory
/// instead, where it wraps (``PhoneAccessoryStatusBar``, ``CaptureStatusPlacement``).
struct PhoneAccessory: View {
    let context: QuickAddContext
    let undo: UndoCoordinator
    var hidesQuickAddConfirmation = false

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(UndoButtonPreference.key) private var showsUndoButton = UndoButtonPreference.defaultValue
    /// A wide capture bar has no tab bar. A tab bar gets the size of its enclosing
    /// scene, before UIKit caps it for the accessory.
    private var tabBarTextSize: DynamicTypeSize?

    func inTabBar(at size: DynamicTypeSize) -> Self {
        var copy = self
        copy.tabBarTextSize = size
        return copy
    }

    init(context: QuickAddContext, undo: UndoCoordinator, hidesQuickAddConfirmation: Bool = false) {
        self.context = context
        self.undo = undo
        self.hidesQuickAddConfirmation = hidesQuickAddConfirmation
    }

    var body: some View {
        let motion = AccessoryMotion(reduceMotion: reduceMotion)
        let offer = UndoOffer.current(
            undo: undo, quickAdd: quickAdd, hidesQuickAddConfirmation: hidesQuickAddConfirmation)
        Group {
            if let offer, showsUndoButton || offer.showsText {
                AccessoryStatus(offer: offer, undo: undo, tabBarTextSize: tabBarTextSize, context: context)
                    .accessibilityIdentifier(offer.accessoryIdentifier)
                    .transition(motion.transition)
            } else {
                QuickAddAccessoryButton(context: context)
                    .transition(motion.transition)
            }
        }
        .animation(motion.animation, value: undo.toast)
        .animation(motion.animation, value: undo.undone)
        .animation(motion.animation, value: quickAdd?.lastSaved)
        .animation(motion.animation, value: quickAdd?.lastUndone)
        // Like the tab bar, the accessory stops growing at the largest standard size;
        // its buttons show in the large content viewer at accessibility sizes, and the
        // status moves above it (PhoneAccessoryStatusBar).
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
}

extension UndoOffer {
    /// Names the accessory's status for the UI tests and the accessibility audit.
    fileprivate var accessoryIdentifier: String {
        if case .save = change { "quick-add-confirmation" } else { "accessory-undo-status" }
    }
}

/// How the accessory's states, and the status above it, come and go: with a blur, and
/// with Reduce Motion as a cross-fade, without scaling (docs/design.md: "With Reduce
/// Motion the same changes happen as cross-fades").
@MainActor
private struct AccessoryMotion {
    let reduceMotion: Bool

    var transition: AnyTransition {
        reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    var animation: Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .snappy
    }
}

/// "Completed: Buy milk" with Undo and a compact Add task button, and once the message has
/// gone, Add Task with Undo's symbol. While the tab bar is minimised (inline placement) the
/// message never shows; Undo then carries it for VoiceOver.
///
/// A vertical divider and some room set Undo and Add task apart: side by side in the same
/// tint they read as one control, and testers tapped one for the other (TestFlight
/// feedback). The message keeps to one line. At the accessibility text sizes it shows
/// above the tab bar's accessory instead, where it wraps (``PhoneAccessoryStatusBar``),
/// and Undo carries it; in the wide layout's capture bar a long press shows it whole in
/// the large content viewer (``CaptureStatusPlacement``).
private struct AccessoryStatus: View {
    let offer: UndoOffer
    let undo: UndoCoordinator
    let tabBarTextSize: DynamicTypeSize?
    let context: QuickAddContext

    @AppStorage(UndoButtonPreference.key) private var showsUndoButton = UndoButtonPreference.defaultValue
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    /// Outside a tab bar the accessory is the wide layout's capture bar.
    private var host: CaptureStatusPlacement.Host {
        guard tabBarTextSize != nil else { return .captureBar }
        return placement == .inline ? .tabBarInline : .tabBar
    }

    var body: some View {
        let layout = CaptureStatusPlacement(
            host: host, showsText: offer.showsText, isAccessibilitySize: tabBarTextSize?.isAccessibilitySize == true,
            hasUndoButton: showsUndoButton, isVoiceOverRunning: voiceOverEnabled)
        HStack(spacing: 8) {
            if layout.showsTextBesideUndo {
                Image(systemName: offer.statusSymbolName)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                offer.text
                    .font(.subheadline)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityShowsLargeContentViewer {
                        Label {
                            offer.text
                        } icon: {
                            Image(systemName: offer.statusSymbolName)
                        }
                    }
                    .accessibilityIdentifier("undo-status-message")
            }
            if layout.showsFullAddTask {
                // The minimised tab bar has no room for the name beside Undo.
                QuickAddAccessoryButton(
                    context: context, showsName: host != .tabBarInline || layout.undoControl == .none)
                    .padding(.horizontal, -16)
            }
            if layout.undoControl != .none {
                if layout.showsFullAddTask { divider }
                undoButton(layout)
                if !layout.showsFullAddTask { divider }
            }
            if !layout.showsFullAddTask {
                CompactAddTaskButton(context: context)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: layout.showsTextBesideUndo ? .leading : .center)
        .accessibilityElement(children: .contain)
    }

    private var divider: some View {
        Divider()
            .frame(height: 24)
            .padding(.horizontal, 4)
            .accessibilityHidden(true)
    }

    private func undoButton(_ layout: CaptureStatusPlacement) -> some View {
        UndoOfferButton(offer: offer, control: layout.undoControl, undo: undo) {
            Group {
                if layout.undoControl == .direct {
                    offer.title
                        .padding(.horizontal, 8)
                } else {
                    Image(systemName: offer.symbolName)
                }
            }
            .fontWeight(.semibold)
            .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .buttonShapeWhenShown()
        .foregroundStyle(.tint)
        .accessibilityLabel(offer.title)
        .accessibilityValue(layout.undoCarriesText ? offer.text : Text(verbatim: ""))
        .accessibilityShowsLargeContentViewer {
            Label {
                offer.title
            } icon: {
                Image(systemName: offer.symbolName)
            }
        }
        // The message gives way first: Undo's word is never cut ("Widerr…" at the
        // largest size in German).
        .layoutPriority(1)
    }
}

/// The status of the accessory's Undo at the accessibility text sizes, in a bar of its own
/// just above the accessory (``CaptureStatusPlacement``, plan U2). The accessory stops
/// growing at the largest standard size and its one line cut a long status short
/// ("Erledig…" at AX5); here it wraps at the user's text size over the full width, up to
/// a few lines. Undo and Add Task stay in the accessory, and Undo carries the status for
/// VoiceOver, also with the tab bar minimised.
///
/// It comes and goes with the accessory's status text: it times out after a few seconds
/// and stays while VoiceOver runs. The success is announced once, when the change is
/// stored (the shell's `onPerform`); this bar adds no announcement. It sits on the list
/// like the selection bar, in the bottom bar slot, so rows that scroll under it get the
/// scroll edge effect; no glass, it is no control.
struct PhoneAccessoryStatusBar: View {
    let undo: UndoCoordinator
    let hidesQuickAddConfirmation: Bool

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let motion = AccessoryMotion(reduceMotion: reduceMotion)
        let shown = shownOffer()
        let lineLimit = CaptureStatusPlacement.lineLimitAbove(isCompactHeight: verticalSizeClass == .compact)
        Group {
            if let shown {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: shown.statusSymbolName)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    shown.text
                        .font(.subheadline)
                        .lineLimit(lineLimit)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                // Large letters in the list can still be read through the scroll edge.
                // Cover only the message, leaving the system tab bar transparent.
                .background(.background, ignoresSafeAreaEdges: [])
                .overlay(alignment: .top) { Divider() }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("accessory-status-above")
                .transition(motion.transition)
            }
        }
        .animation(motion.animation, value: shown != nil)
    }

    /// The accessory's status while it shows and the text size is an accessibility size.
    private func shownOffer() -> UndoOffer? {
        guard
            let offer = UndoOffer.current(
                undo: undo, quickAdd: quickAdd, hidesQuickAddConfirmation: hidesQuickAddConfirmation),
            CaptureStatusPlacement.showsTextAboveTabBar(
                showsText: offer.showsText, isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        else { return nil }
        return offer
    }
}

/// A "+" that opens Quick Add like the full Add task control, for the status states.
private struct CompactAddTaskButton: View {
    let context: QuickAddContext

    @Environment(\.quickAdd) private var quickAdd
    @Environment(\.quickAddNamespace) private var namespace

    var body: some View {
        if let quickAdd {
            Button {
                quickAdd.present(in: context, from: QuickAddAccessoryButton.sourceID)
            } label: {
                Image(systemName: "plus")
                    .fontWeight(.semibold)
                    .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .buttonShapeWhenShown(in: .circle)
            .foregroundStyle(.tint)
            .modifier(QuickAddTransitionSource(id: QuickAddAccessoryButton.sourceID, namespace: namespace))
            .accessibilityLabel(Text("Add Task", tableName: "QuickAdd"))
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
}

/// What the accessory says after a Quick Add save: where the task went ("Added to
/// Inbox", "Added to Home", "Added, due Tomorrow"), or that undoing it failed. Uses
/// Quick Add's own strings.
@MainActor
enum QuickAddStatusText {
    static func text(for saved: QuickAddSavedTask, in model: QuickAddModel) -> Text {
        if model.undoFailure != nil {
            return Text("Couldn't undo", tableName: "QuickAdd")
        }
        return Text(verbatim: destination(saved.task, in: model))
    }

    /// After that was undone: "Undone: Added to Inbox", or that redoing it failed.
    static func undoneText(for saved: QuickAddSavedTask, in model: QuickAddModel) -> Text {
        if model.undoFailure != nil {
            return Text("Couldn't redo the change", tableName: "Status")
        }
        return Text(
            verbatim: TaskActionFeedback.reversal(
                destination(saved.task, in: model), isRedo: false, locale: TaskActionFeedback.appLocale))
    }

    /// The VoiceOver announcement: where the task went and its title.
    static func announcement(for saved: QuickAddSavedTask, in model: QuickAddModel) -> String {
        destination(saved.task, in: model) + ": " + saved.task.title
    }

    private static func destination(_ task: TaskItem, in model: QuickAddModel) -> String {
        if let name = StructureNamePresentation.text(.project, model.projects.name(for: task.projectID)) {
            return String(localized: "Added to \(name)", table: "QuickAdd")
        }
        if let due = task.due {
            let text = DuePresentation(due: due, now: model.dayNow, calendar: .current, locale: .current).text
            return String(localized: "Added, due \(text)", table: "QuickAdd")
        }
        return String(localized: "Added to Inbox", table: "QuickAdd")
    }
}

extension View {
    /// The bottom accessory, turned off where it would cover content (a pushed task
    /// detail, finding F4). Turning it off needs iOS 26.1; on 26.0 it stays.
    @ViewBuilder
    func phoneBottomAccessory(isEnabled: Bool, _ accessory: PhoneAccessory) -> some View {
        if #available(iOS 26.1, *) {
            tabViewBottomAccessory(isEnabled: isEnabled) {
                accessory
            }
        } else {
            tabViewBottomAccessory {
                accessory
            }
        }
    }

    /// The bar above the tab bar's accessory that holds its status at the accessibility
    /// text sizes (``PhoneAccessoryStatusBar``), for a tab's lists and the screens they
    /// push. Empty, and taking no room, while the accessory is off (a pushed task detail
    /// has its Undo in the toolbar; Select mode has its own bar) or the status doesn't show.
    func phoneAccessoryStatus(_ accessory: PhoneAccessory, isEnabled: Bool) -> some View {
        safeAreaBar(edge: .bottom, spacing: 0) {
            if isEnabled {
                PhoneAccessoryStatusBar(
                    undo: accessory.undo, hidesQuickAddConfirmation: accessory.hidesQuickAddConfirmation)
            }
        }
    }
}
#endif
