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

    /// Bind preparation and storage to the same account and transport instance.
    func prepare(_ account: AccountID, _ secret: AccountUnlockSecret) async throws -> AccountUnlockModel.Commit {
        guard let found = await transport(account) else {
            throw AccountUnlockModel.Failure.accountUnavailable
        }
        do {
            let commit = try await found.prepareUnlock(secret.unlockSecret, for: account)
            return {
                do { try await commit() } catch { throw Self.failure(for: error) }
            }
        } catch {
            throw Self.failure(for: error)
        }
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
        self.init(account: account, prepare: { try await connection.prepare($0, $1) })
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
