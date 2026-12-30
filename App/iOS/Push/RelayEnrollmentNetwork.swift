#if os(iOS)
import Foundation

/// The requests of ``RelayClient`` that carry the session.
protocol RelayEnrollmentSession: Sendable {
    func register(
        deviceID: String, token: Data, environment: String, dueToken: String?
    ) async throws -> RelayRegistration
    func reportScheduled(registrationID: String, cursor: Int64, untilMilliseconds: Int64) async throws -> Bool
}

extension RelayClient: RelayEnrollmentSession {}

/// What ``RelayEnrollment`` needs from the network. Tests pass their own.
struct RelayEnrollmentNetwork {
    let session: @MainActor (_ owner: RelayOwner, _ sessionCookie: String) throws -> any RelayEnrollmentSession
    /// Succeeds also when the server does not know the due token.
    let revoke: @MainActor (_ server: String, _ dueToken: String) async throws -> Void

    static var live: RelayEnrollmentNetwork {
        RelayEnrollmentNetwork(
            session: { owner, sessionCookie in
                try RelayClient(
                    server: owner.server, relay: owner.relay, userID: owner.userID, sessionCookie: sessionCookie)
            },
            revoke: { server, dueToken in try await RelayClient.revoke(server: server, dueToken: dueToken) })
    }
}
#endif
