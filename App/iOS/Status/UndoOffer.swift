#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import SwiftUI

/// What the iPhone and iPad say and offer about the latest change, in the Add Task bar
/// (``PhoneAccessory``) and at the top of an open task (``DetailUndo``): "Completed: Buy milk"
/// with Undo and, once that is undone, "Marked as not done: Buy milk" with Redo.
///
/// An offer is bound to the change it names (issue #135). A tap on one that a newer change has
/// replaced meanwhile, also from a menu that was still open, does nothing.
@MainActor
struct UndoOffer {
    enum Change: Hashable {
        case step(UndoToast)
        /// A task saved from Quick Add, which keeps its own confirmation.
        case save(QuickAddSavedTask)
    }

    let change: Change
    /// The change was just undone, and Redo is on offer.
    let isUndone: Bool
    let text: Text
    /// The text times out after a few seconds while Undo stays; it stays while VoiceOver runs.
    let showsText: Bool

    /// `nil` while there is nothing to say and the accessory only offers Add Task.
    static func current(
        undo: UndoCoordinator, quickAdd: QuickAddModel?, hidesQuickAddConfirmation: Bool = false
    ) -> UndoOffer? {
        if let step = undo.latestUndo {
            return UndoOffer(
                change: .step(step), isUndone: false, text: UndoActionText.text(for: step.action),
                showsText: undo.toast != nil)
        }
        if let quickAdd, let saved = quickAdd.lastSaved {
            return UndoOffer(
                change: .save(saved), isUndone: false, text: QuickAddStatusText.text(for: saved, in: quickAdd),
                showsText: !hidesQuickAddConfirmation || quickAdd.undoFailure != nil)
        }
        if let step = undo.undone {
            return UndoOffer(
                change: .step(step), isUndone: true,
                text: Text(verbatim: TaskActionFeedback.reversalText(of: step.action, isRedo: false)), showsText: true)
        }
        if let quickAdd, let saved = quickAdd.lastUndone {
            return UndoOffer(
                change: .save(saved), isUndone: true, text: QuickAddStatusText.undoneText(for: saved, in: quickAdd),
                showsText: true)
        }
        return nil
    }

    var title: Text { isUndone ? Text("Redo") : Text("Undo") }
    var symbolName: String { isUndone ? "arrow.uturn.forward" : "arrow.uturn.backward" }
    /// Beside the text: what happened, or that it was taken back.
    var statusSymbolName: String { isUndone ? "arrow.uturn.backward.circle.fill" : "checkmark.circle.fill" }

    /// Undoes or redoes the change the offer names, on the window's undo stack where it is next.
    func perform(undo: UndoCoordinator, quickAdd: QuickAddModel?, on stack: NativeUndoRegistrar?) {
        guard let current = Self.current(undo: undo, quickAdd: quickAdd), current.change == change,
            current.isUndone == isUndone
        else { return }
        let command =
            switch change {
            case let .step(step): step.id
            case let .save(saved): saved.id
            }
        if let stack, stack.reverse(command, isRedo: isUndone) != .notNext { return }
        Task {
            switch change {
            case let .step(step):
                await undo.revert(step.id, action: step.action, isRedo: isUndone)
            case let .save(saved):
                guard let inverse = await quickAdd?.undo(saved.id), isUndone else { return }
                quickAdd?.confirmRedo(of: QuickAddSavedTask(id: inverse, task: saved.task))
            }
        }
    }
}

/// The button of an ``UndoOffer``. While the status shows it acts at once. Later it is a symbol
/// that nobody can tell the change from, so a tap opens a menu that names the change, and the
/// Undo in there takes it back.
struct UndoOfferButton<Label: View>: View {
    let offer: UndoOffer
    let control: CaptureStatusPlacement.UndoControl
    let undo: UndoCoordinator
    @ViewBuilder let label: Label

    @Environment(\.phoneUndo) private var phoneUndo
    @Environment(\.quickAdd) private var quickAdd
    @State private var shownAt = ContinuousClock.now

    /// Redo takes Undo's place, where the second tap of a double tap would take the undo back.
    private static var redoDelay: Duration { .milliseconds(600) }

    var body: some View {
        Group {
            if control == .namesFirst {
                Menu {
                    Button(action: perform) {
                        offer.title
                        offer.text
                        Image(systemName: offer.symbolName)
                    }
                    .accessibilityIdentifier(offer.isUndone ? "redo-confirm" : "undo-confirm")
                } label: {
                    label
                }
            } else {
                Button(action: perform) { label }
                    .keyboardShortcut(offer.isUndone ? nil : KeyboardShortcut("z", modifiers: .command))
            }
        }
        .accessibilityIdentifier(offer.isUndone ? "redo-button" : "undo-button")
        .onChange(of: offer.change, initial: true) { shownAt = .now }
    }

    private func perform() {
        if offer.isUndone, ContinuousClock.now - shownAt < Self.redoDelay { return }
        offer.perform(undo: undo, quickAdd: quickAdd, on: phoneUndo)
    }
}
#endif
