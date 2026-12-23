import Observation
import OpenTodoFeatures
import SwiftUI

/// One window's Ramble sheet (issue #11): what opens it from Quick Add's chip and, on the Mac,
/// from File › New Task with Ramble…. `quickAddHost(_:ramble:)` shows it.
@Observable
@MainActor
final class RamblePresenter {
    /// The open sheet's Ramble; `nil` while there is none.
    var model: RambleModel?
    /// Whether the window's account is still the open one. The host sets it.
    @ObservationIgnored var accountIsCurrent: @MainActor () -> Bool = { true }

    @ObservationIgnored private let lists: TaskLists
    @ObservationIgnored private let speech: RambleSpeech
    @ObservationIgnored private var opening: Task<Void, Never>?

    /// - Parameter speech: Tests pass one without a microphone.
    init(lists: TaskLists, speech: RambleSpeech = .onDevice) {
        self.lists = lists
        self.speech = speech
    }

    func open() {
        guard model == nil else { return }
        model = lists.rambleModel(speech: speech, proposer: .onDevice, accountIsCurrent: accountIsCurrent)
    }

    /// Opens once Quick Add, which is closing, is gone: a window shows one sheet at a time.
    func openAfterQuickAdd() {
        opening?.cancel()
        opening = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            open()
        }
    }

    /// The window is gone, or its content is rebuilt for another account or locked. The microphone
    /// goes off now: the sheet's own end comes only after it has closed.
    func windowClosed() {
        opening?.cancel()
        opening = nil
        model?.end()
    }
}

extension View {
    /// Shows the sheet of `ramble` over this view.
    func rambleSheet(_ ramble: RamblePresenter) -> some View {
        modifier(RambleSheetModifier(ramble: ramble))
    }
}

private struct RambleSheetModifier: ViewModifier {
    @Bindable var ramble: RamblePresenter

    @Environment(\.serverAccounts) private var accounts

    /// Another account is being opened, or this one signed out.
    private var isAccountClosing: Bool {
        guard let session = accounts?.session else { return false }
        return session.isChangingServer || session.isInTransition
    }

    func body(content: Content) -> some View {
        content
            // On a view of its own: this one may already present Quick Add.
            .background {
                Color.clear
                    .sheet(item: $ramble.model) { model in
                        RambleSheet(model: model)
                            .asksBeforeSharingTasks(accounts?.session?.disclosurePrompt)
                    }
            }
            #if os(iOS)
            // The iPad's menu bar commands are dimmed under it (audit E-1).
            .coversWindow(while: ramble.model != nil)
            #endif
            .onAppear {
                guard let accounts else { return }
                let repository = accounts.repositoryID
                ramble.accountIsCurrent = { [weak accounts] in
                    guard let accounts else { return false }
                    let session = accounts.session
                    return accounts.repositoryID == repository && session?.isChangingServer != true
                        && session?.isInTransition != true
                }
            }
            // Closing the account can take a while, and may fail: the words so far stay.
            .onChange(of: isAccountClosing) { if isAccountClosing { ramble.model?.pause() } }
            .onDisappear { ramble.windowClosed() }
    }
}
