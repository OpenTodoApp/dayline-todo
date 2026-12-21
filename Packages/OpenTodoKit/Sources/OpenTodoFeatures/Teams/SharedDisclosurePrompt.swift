import Foundation
import Observation
import OpenTodoRepository

/// Asks the user, one change at a time, whether a task of their encrypted account may go,
/// unencrypted, to the members of a shared project (issue #81). Only the opt-in encrypted
/// Debug session injects it into its repository
/// (``LiveRepository/openAccountBound(databaseAt:accountID:client:userID:confirmDisclosure:transport:)``).
///
/// The screen shows ``pending`` and calls ``answer(_:)`` with the user's choice. Anything
/// but an explicit confirmation of the shown request is a refusal: a second request while
/// one is shown, a cancelled move, or ``cancel()`` when the window goes away.
@Observable
@MainActor
public final class SharedDisclosurePrompt: SharedDisclosureConfirming {
    /// The move the user is asked about; `nil` when nothing is asked.
    package private(set) var pending: SharedDisclosureRequest?
    @ObservationIgnored private var waiting: CheckedContinuation<Bool, Never>?

    /// Only the details needed on screen cross the package boundary. Each presentation
    /// gets a fresh ID, even if a cancelled command is retried unchanged.
    public struct Presentation: Identifiable, Equatable, Sendable {
        public let id = UUID()
        public let title: String
        public let project: String
        public let count: Int
        public let isTextEdit: Bool
        public let isCreation: Bool
        public let editedNotes: String?
    }

    private var presentation: Presentation?
    private var windows: [UUID] = []
    private var presentingWindow: UUID?
    private var closed = false

    package init() {}

    public func attach(_ window: UUID) {
        guard !closed, !windows.contains(window) else { return }
        windows.append(window)
    }

    public func detach(_ window: UUID) {
        windows.removeAll { $0 == window }
        if presentingWindow == window { cancel() }
    }

    public func presentation(in window: UUID) -> Presentation? {
        presentingWindow == window ? presentation : nil
    }

    public func answer(_ shown: Presentation, confirmed: Bool) {
        guard presentation?.id == shown.id, let pending else { return }
        answer(pending, confirmed: confirmed)
    }

    package func close() {
        closed = true
        windows.removeAll()
        cancel()
    }

    package func confirm(_ request: SharedDisclosureRequest) async -> Bool {
        guard !closed, let window = windows.last, pending == nil, waiting == nil, !Task.isCancelled
        else { return false }
        let editedNotes: String?
        let isTextEdit: Bool
        let isCreation: Bool
        switch request.operation {
        case .editTaskText(let notes):
            (editedNotes, isTextEdit, isCreation) = (notes, true, false)
        case .createSharedTask(let notes):
            (editedNotes, isTextEdit, isCreation) = (notes, false, true)
        case .moveTaskAcrossScopes, .redoMoveTaskAcrossScopes:
            (editedNotes, isTextEdit, isCreation) = (nil, false, false)
        }
        let shown = Presentation(
            title: request.title, project: request.destinationName, count: request.taskCount,
            isTextEdit: isTextEdit, isCreation: isCreation, editedNotes: editedNotes)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                presentingWindow = window
                presentation = shown
                pending = request
                waiting = continuation
            }
        } onCancel: {
            Task { @MainActor in self.answer(shown, confirmed: false) }
        }
    }

    /// The user's answer to ``pending``. `confirmed` is `true` only for the confirm button.
    package func answer(_ request: SharedDisclosureRequest, confirmed: Bool) {
        finish(request, with: confirmed)
    }

    /// Refuses whatever is asked.
    package func cancel() {
        if let pending { finish(pending, with: false) }
    }

    /// Answers `request` only while it is the one shown: an answer for another request
    /// never confirms this one.
    private func finish(_ request: SharedDisclosureRequest, with confirmed: Bool) {
        guard pending == request, let waiting else { return }
        presentingWindow = nil
        presentation = nil
        pending = nil
        self.waiting = nil
        waiting.resume(returning: confirmed)
    }
}
