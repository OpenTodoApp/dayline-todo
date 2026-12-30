import OpenTodoPersistence

/// Whether the store can answer for the account up to its cursor.
package enum CopyCompleteness {
    /// `false` during a first copy, and while a server restore may keep something out of sight
    /// (issue #81): the server has more than the lists here show.
    package static func isComplete(in tx: any LocalStoreTransaction) throws -> Bool {
        try SyncMetadata.read(tx).firstCopyComplete && RestoreAccessGuard.read(tx).projects.isEmpty
            && RestoredProjects.read(tx).withheld.isEmpty && UnplacedItems.read(tx).protected.isEmpty
    }
}
