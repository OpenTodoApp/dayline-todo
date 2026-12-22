import OpenTodoPersistence
import Synchronization

/// The last value of something read from the store, shared by everyone who reads it.
///
/// A read that fails says nothing about the account's data: a busy or briefly unreadable
/// database is not an account without workspaces. So a failure gives the last value that was
/// read, and `empty` only while nothing was ever read.
final class LastRead<Value: Sendable>: Sendable {
    private let value: Mutex<Value>
    private let body: @Sendable (any LocalStoreTransaction) throws -> Value

    init(empty: Value, _ body: @escaping @Sendable (any LocalStoreTransaction) throws -> Value) {
        value = Mutex(empty)
        self.body = body
    }

    /// Reads `store` in a read transaction of its own.
    func callAsFunction(_ store: any LocalStore) async -> Value {
        await reading(store).value
    }

    /// The fallback is suitable for display. Only a successful read can justify removing
    /// cached files on the strength of an entry being absent.
    func reading(_ store: any LocalStore) async -> (value: Value, succeeded: Bool) {
        guard let read = try? await store.read(body) else { return (value.withLock { $0 }, false) }
        value.withLock { $0 = read }
        return (read, true)
    }
}
