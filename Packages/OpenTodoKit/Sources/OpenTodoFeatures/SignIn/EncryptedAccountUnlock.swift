#if canImport(CryptoKit) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials

/// The staged connection from ``AccountUnlockModel`` to ``EncryptedAccountTransport``
/// (issue #81). Internal and unused by the app: nothing creates it until encrypted sync is
/// proven safe. It adds no cryptography; the transport derives, checks and stores the key.
struct EncryptedAccountUnlock: Sendable {
    /// The transport of a signed-in account, or `nil` once it is gone.
    let transport: @Sendable (AccountID) async -> EncryptedAccountTransport?

    /// ``AccountUnlockModel/Unlock``: the transport checks the profile, fetches the key
    /// record, unwraps the content key and stores it for its own account only.
    func unlock(_ account: AccountID, _ secret: AccountUnlockSecret) async throws {
        guard let found = await self.transport(account) else {
            throw AccountUnlockModel.Failure.accountUnavailable
        }
        do {
            try await found.unlock(secret.unlockSecret)
        } catch {
            throw Self.failure(for: error)
        }
    }

    /// ``AccountUnlockModel/Discard``: an unlock the user no longer wants is locked again.
    func discard(_ account: AccountID) async throws {
        try await self.transport(account)?.lock()
    }

    /// The model's words for what the transport and the key record throw. Network and
    /// server problems stay ``AppError``s; cancellation stays `CancellationError`.
    static func failure(for error: any Error) -> any Error {
        switch error {
        case let error as EncryptedContentError:
            // A malformed or unsupported key record is nothing the user can fix by typing.
            return error == .invalidSecret
                ? AccountUnlockModel.Failure.invalidSecret : AccountUnlockModel.Failure.unexpected
        case let failure as EncryptedAccountTransport.Failure:
            switch failure {
            case .wrongAccount: return AccountUnlockModel.Failure.wrongAccount
            case .locked: return AccountUnlockModel.Failure.interrupted
            case .profileChanged: return AccountUnlockModel.Failure.encryptionChanged
            }
        case let refusal as OpenTodoRefusal:
            // The key record refused: a token that may not read it, or no record any more.
            return refusal.isScopeProblem
                ? AccountUnlockModel.Failure.connection(.insufficientScope)
                : AccountUnlockModel.Failure.encryptionChanged
        default:
            return error
        }
    }
}

extension AccountUnlockModel {
    /// Staged: a model whose unlock goes through the account's encrypted transport.
    convenience init(account: AccountID, connection: EncryptedAccountUnlock) {
        self.init(
            account: account,
            unlock: { try await connection.unlock($0, $1) },
            discard: { try await connection.discard($0) })
    }
}

extension AccountUnlockSecret {
    /// The API layer's form. Never leaves the process: no request contains either secret.
    var unlockSecret: UnlockSecret {
        switch method {
        case .passphrase: .passphrase(value)
        case .recoveryKey: .recovery(value)
        }
    }
}
#endif
