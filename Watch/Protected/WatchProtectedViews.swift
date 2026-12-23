import OpenTodoWatchBridge
import SwiftUI

/// In place of an encrypted account's tasks (issue #81) while they are not on the Watch: why, and
/// what helps. Names nothing of the account.
struct WatchProtectedStatusView: View {
    let state: ProtectedWatchStore.State
    let retry: () -> Void

    init(_ model: WatchProtectedModel) {
        self.init(state: model.state) { model.retry() }
    }

    init(state: ProtectedWatchStore.State, retry: @escaping () -> Void) {
        self.state = state
        self.retry = retry
    }

    var body: some View {
        switch state {
        case .inactive, .open:
            // Here, but not drawn: the wrist is down.
            WatchLabel(LocalizedStringResource("Tasks hidden", table: "WatchProtected"), systemImage: "eye.slash")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .asking:
            HStack(spacing: 8) {
                ProgressView()
                    .fixedSize()
                    .accessibilityHidden(true)
                WatchText(LocalizedStringResource("Asking your iPhone…", table: "WatchProtected"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case let .unavailable(reason):
            VStack(alignment: .leading, spacing: 4) {
                WatchLabel(title(of: reason), systemImage: symbol(of: reason))
                    .font(.headline)
                WatchText(explanation(of: reason))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Button(action: retry) {
                WatchButtonLabel("Try Again", systemImage: "arrow.clockwise")
            }
        }
    }

    private func title(of reason: ProtectedWatchStore.Reason) -> LocalizedStringResource {
        switch reason {
        case .phoneNotReachable: "iPhone not reachable"
        case .locked: LocalizedStringResource("Locked on iPhone", table: "WatchProtected")
        case .noAnswer: LocalizedStringResource("No answer from iPhone", table: "WatchProtected")
        }
    }

    private func symbol(of reason: ProtectedWatchStore.Reason) -> String {
        switch reason {
        case .phoneNotReachable: "iphone.slash"
        case .locked: "lock"
        case .noAnswer: "iphone"
        }
    }

    private func explanation(of reason: ProtectedWatchStore.Reason) -> LocalizedStringResource {
        switch reason {
        case .phoneNotReachable:
            LocalizedStringResource(
                "This account is encrypted. Its tasks show only while your iPhone is nearby.", table: "WatchProtected")
        case .locked:
            LocalizedStringResource(
                "Unlock this account in Dayline on your iPhone to see its tasks here.", table: "WatchProtected")
        case .noAnswer:
            LocalizedStringResource("Open Dayline on your iPhone, then try again.", table: "WatchProtected")
        }
    }
}

extension View {
    /// Says that a change of an encrypted account's task was not made. Nothing was kept for
    /// later, so the row shows the task as it was.
    func watchProtectedFailure(of model: WatchProtectedModel) -> some View {
        alert(
            Text("Task not changed", tableName: "WatchProtected"),
            isPresented: Binding(get: { model.failure != nil }, set: { if !$0 { model.failure = nil } }),
            presenting: model.failure
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.explanation)
        }
    }
}

extension WatchProtectedModel.Failure {
    var explanation: LocalizedStringResource {
        switch self {
        case .notSent:
            LocalizedStringResource(
                "Your iPhone didn't confirm the change. Keep it nearby and try again.", table: "WatchProtected")
        case .refused:
            LocalizedStringResource(
                "Repeating and shared tasks of an encrypted account can't be changed from your Watch.",
                table: "WatchProtected")
        }
    }
}

#Preview("Asking") {
    List { WatchProtectedStatusView(state: .asking) {} }
}

#Preview("Locked") {
    List { WatchProtectedStatusView(state: .unavailable(.locked)) {} }
}

#Preview("iPhone nicht erreichbar") {
    List { WatchProtectedStatusView(state: .unavailable(.phoneNotReachable)) {} }
        .environment(\.locale, Locale(identifier: "de"))
}
