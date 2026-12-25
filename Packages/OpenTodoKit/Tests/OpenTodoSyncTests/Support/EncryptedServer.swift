#if canImport(CryptoKit)
import CryptoKit
import Foundation
import OpenTodoAPI

@testable import OpenTodoSync

/// The checks and the sealing of the encrypted account transport, in front of `server`.
struct EncryptedServer: MembershipAwareTransport {
    static let account = SharedIntentAccount(
        accountID: "home", server: URL(string: "https://todo.example.test")!, user: "user-1")

    let server: any SyncTransport
    let clock: TestClock
    let outbox: EncryptedOutbox
    let writer: EncryptedExchange
    let intentAccount = Self.account
    let sessionID = UUID()

    init(_ server: any SyncTransport, device: Device, key: SymmetricKey) throws {
        self.server = server
        clock = device.clock
        outbox = EncryptedOutbox(
            accountID: intentAccount.accountID, server: intentAccount.server, store: device.store)
        writer = EncryptedExchange(cipher: try EncryptedContent(key: key))
    }

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        try await exchange(request, observation: nil, session: sessionID)
    }

    func exchange(
        _ request: SyncRequest, observation: MembershipObservation?, session: UUID
    ) async throws -> SyncResponse {
        let authorization = try await outbox.authorizeShared(
            request, user: intentAccount.user, observation: observation, now: clock.now)
        guard authorization.isAuthorized else {
            if authorization.refused == [.membershipsStale]
                || authorization.resolution.blocked == [.membershipsUnknown]
            {
                throw SyncPreflightError.refreshMemberships
            }
            throw EncryptedExchange.Failure.unresolvedScope
        }
        let sealed = try writer.sending(request, scope: authorization.exchangeScope(for:))
        return try writer.receiving(await server.exchange(sealed))
    }
}
#endif
