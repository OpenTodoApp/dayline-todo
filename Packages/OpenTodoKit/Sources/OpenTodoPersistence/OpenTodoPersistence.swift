// OpenTodoPersistence: the durable working copy and the outbox (docs/architecture.md,
// "Modules" and "Data flow").
//
// - `LocalStore` is the protocol the repository (WP-23) and the sync engine (WP-30)
//   use. Every write runs in one transaction (`LocalStore.write`); the two central
//   operations are `applyLocalChange` (row changes + enqueued ops) and
//   `applyServerChanges` (acks, pulled ops and rows, purges, cursor and generation).
// - `InMemoryLocalStore` is an actor over plain Swift values, for tests and previews.
// - `SQLiteLocalStore` stores everything in SQLite through GRDB.
//
// Library decision (WP-22): GRDB (github.com/groue/GRDB.swift, MIT), pinned to
// 7.12.1 in Vendor/GRDB.swift.
// - It builds and passes this module's tests on Linux (system libsqlite3, FTS5
//   available) and Apple platforms (SQLCipher, keyed only for encrypted accounts).
// - Versioned migrations (`DatabaseMigrator`), WAL with concurrent reads
//   (`DatabasePool`) and `ValueObservation`, which re-runs a query after every
//   committed change that touches its tables and drops duplicate results. Those are
//   exactly the observable queries the UI needs.
// - Swift 6 concurrency-checked (`Sendable` writers, async `write`).
// Alternatives: SwiftData/Core Data are Apple-only (no Linux tests) and give no
// control over the outbox transaction; raw `sqlite3` C calls would mean
// re-implementing migrations, observation and connection handling; SQLite.swift has
// no observation.
//
// Values are stored without wire mapping (WP-20 owns that): model types are columns;
// the raw JSON of op values is kept as `Data`, because it is untyped on the wire.

import OpenTodoModel
