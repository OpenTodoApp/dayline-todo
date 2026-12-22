import OpenTodoCredentials
import Testing
@testable import OpenTodoFeatures

/// ``ContentKeyLedger/Lease`` and the store reference behind it are unchecked `Sendable`
/// (issue #49): sessions of one account open, unlock and end in tasks of their own. Whatever
/// the order, only the newest session's key counts. Invented keys only.
@Suite("Content key ledger with sessions running at the same time")
struct ContentKeyLedgerTests {
    private struct Session: Sendable {
        let lease: ContentKeyLedger.Lease
        let key: StoredCredential
        let isStored: Bool
    }

    private let account = AccountID(rawValue: "home")
    private let ledger = ContentKeyLedger()
    private let store = InMemoryCredentialStore()

    @Test("Of many sessions opened at once one is current, and the stored key is its own")
    func oneCurrentSession() async throws {
        let sessions = try await withThrowingTaskGroup(of: Session.self) { group in
            for index in 0..<64 {
                group.addTask {
                    let key = StoredCredential(value: "invented-key-\(index)")
                    let lease = ledger.open(account, in: store)
                    return Session(lease: lease, key: key, isStored: try ledger.commit(key, for: lease))
                }
            }
            var sessions: [Session] = []
            for try await session in group { sessions.append(session) }
            return sessions
        }

        let current = sessions.filter { ledger.isCurrent($0.lease) }
        try #require(current.count == 1)
        let newest = current[0]
        #expect(newest.isStored)
        #expect(try store.credential(.contentKey, for: account) == newest.key)
        for session in sessions {
            let expected = session.key == newest.key ? newest.key : nil
            #expect(try ledger.read(session.lease) == expected)
        }

        // Sign-out expires the newest one too.
        ledger.retire(account, in: store)
        #expect(!ledger.isCurrent(newest.lease))
        #expect(try ledger.read(newest.lease) == nil)
    }

    @Test("Older sessions that end or unlock late neither remove nor replace the newer session's key")
    func lateSessions() async throws {
        let older = (0..<32).map { _ in ledger.open(account, in: store) }
        let newest = ledger.open(account, in: store)
        let key = StoredCredential(value: "invented-key")
        try #require(try ledger.commit(key, for: newest))

        try await withThrowingTaskGroup(of: Bool.self) { group in
            for lease in older {
                group.addTask {
                    try ledger.revoke(lease)
                    return try !ledger.commit(StoredCredential(value: "invented-late-key"), for: lease)
                }
                group.addTask { try ledger.read(newest) == key }
            }
            for try await isRight in group { #expect(isRight) }
        }
        #expect(ledger.isCurrent(newest))
        #expect(try store.credential(.contentKey, for: account) == key)
    }
}
