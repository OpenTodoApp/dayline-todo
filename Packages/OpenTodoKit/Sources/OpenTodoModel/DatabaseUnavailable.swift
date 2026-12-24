/// Why a signed-in account's local database cannot be used (issue #28). Which one applies
/// is decided where the database is opened (`SQLiteLocalStore` in OpenTodoPersistence); the
/// words are the design system's (`ErrorPresentation`).
///
/// None of them is an empty account: the account stays signed in, and the database file,
/// with whatever it holds, stays where it is. Nothing is deleted, replaced or reset.
public enum DatabaseProblem: String, Hashable, Sendable, CaseIterable {
    /// The database file could not be opened or read: the storage is not available (before
    /// the first unlock after a restart, a full disk, a refused permission) or the file is
    /// not a database this app can read.
    case openFailed
    /// The file opened, but bringing it to this version's schema failed. The migration that
    /// failed was rolled back, so the database is as the last version left it.
    case migrationFailed
    /// The database was written by a newer version of the app: it names schema migrations
    /// this version does not know, other than ones that only add indexes. This version runs
    /// no migration on it and writes to none of its tables.
    case newerSchema
}

/// The error of opening an account's local database when it cannot be used, and what the
/// app shows instead of the account's content while that lasts (issue #28).
///
/// It carries no path, no SQL and no message of the underlying failure, so it is safe to
/// show and to copy.
public struct DatabaseUnavailable: Error, Hashable, Sendable {
    public var problem: DatabaseProblem
    /// The changes in the database's outbox that the server has not confirmed, each change
    /// counted once as the sync status counts them; `nil` when they could not be counted
    /// reliably.
    ///
    /// Only a ``DatabaseProblem/migrationFailed`` database is counted: it opened, and its
    /// schema is one this version knows. A file that did not open cannot be read, and the
    /// outbox of a newer schema may mean something else, so neither reports a number. Nor does
    /// one that keeps projects aside after a server restore (issue #81): they are not in the
    /// outbox and may exist only on this device.
    public var unsentChangeCount: Int?

    public init(_ problem: DatabaseProblem, unsentChangeCount: Int? = nil) {
        self.problem = problem
        self.unsentChangeCount = unsentChangeCount.map { max(0, $0) }
    }
}
