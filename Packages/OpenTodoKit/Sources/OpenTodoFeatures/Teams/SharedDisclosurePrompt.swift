import Foundation
import Observation
import OpenTodoRepository

/// Asks the user, one move at a time, whether a task of their encrypted account may go,
/// unencrypted, to the members of a shared project (issue #81). Only the opt-in encrypted
/// Debug session injects it into its repository
/// (``LiveRepository/openAccountBound(databaseAt:accountID:client:userID:confirmDisclosure:transport:)``).
///
/// The screen shows ``pending`` and calls ``answer(_:)`` with the user's choice. Anything
/// but an explicit confirmation of the shown request is a refusal: a second request while
/// one is shown, a cancelled move, or ``cancel()`` when the window goes away.
@Observable
@MainActor
package final class SharedDisclosurePrompt: SharedDisclosureConfirming {
    /// The move the user is asked about; `nil` when nothing is asked.
    package private(set) var pending: SharedDisclosureRequest?
    @ObservationIgnored private var waiting: CheckedContinuation<Bool, Never>?

    package init() {}

    package func confirm(_ request: SharedDisclosureRequest) async -> Bool {
        guard pending == nil, waiting == nil, !Task.isCancelled else { return false }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = request
                waiting = continuation
            }
        } onCancel: {
            Task { @MainActor in self.finish(request, with: false) }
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
        pending = nil
        self.waiting = nil
        waiting.resume(returning: confirmed)
    }
}
