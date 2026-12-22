#if os(iOS)
import OpenTodoFeatures
import SwiftUI

extension RouteOwner {
    /// Whether content of this owner only stands in for a signed-in account whose data is not
    /// open (issue #54).
    ///
    /// An account's repository closes before the next one opens, also when the same account
    /// opens again. Until then `AppAccounts` has only an empty repository that belongs to
    /// nobody, and SwiftUI builds every window's content on it: while the previous account's
    /// content fades out, or for as long as it takes where nothing covers the window.
    ///
    /// - Parameter gate: The window's gate. While the real demo data shows, it has no account.
    @MainActor
    func standsInForAccount(of gate: SignInGateModel?) -> Bool {
        // The gate is read only for this owner, so an account's own content, which can still
        // be fading out, is not drawn again when the gate moves on to the next account.
        self == .demo && gate?.account != nil
    }
}

extension View {
    /// Leaves a reminder, a link or Quick Add for the account's own content while this one
    /// stands in for it (``RouteOwner/standsInForAccount(of:)``). It would take the request
    /// for the wrong owner, which drops it.
    func leavesRequestsWhileStandingIn() -> some View {
        modifier(LeavesRequestsWhileStandingIn())
    }
}

private struct LeavesRequestsWhileStandingIn: ViewModifier {
    @Environment(\.routeOwner) private var owner
    @Environment(\.takesRequests) private var takesRequests
    @Environment(SignInGateModel.self) private var gate: SignInGateModel?

    func body(content: Content) -> some View {
        content.environment(\.takesRequests, takesRequests && !owner.standsInForAccount(of: gate))
    }
}
#endif
