# GRDB runtime

This local package contains the runtime from [GRDB.swift 7.12.1](https://github.com/groue/GRDB.swift/tree/ba709ef3c4976c5bde0eea7e997d6a7e31ac1c8d). The local manifest selects one SQLite provider for GRDB and the app. Apple builds use the official SQLCipher binary package pinned here. Linux builds use system SQLite. Only encrypted accounts receive a key.

To update, extract `LICENSE`, `GRDB` (excluding `Documentation.docc`), `Sources/GRDBSQLite` and `Sources/GRDBSQLCipher` from the reviewed revision. Keep the local manifest and refresh the bundled licenses in `GRDB/ThirdPartyNotices.txt`. Strip trailing whitespace. The local Swift 6 adjustment restricts the encoding and decoding user-info dictionaries in `EncodableRecord` and `FetchableRecord` to Sendable values for Foundation's JSON codecs.

Review the new manifests and release crypto inventory together. Run the package tests with warnings as errors, the migration and coexistence tests on macOS, and Apple Release builds. Verify that SQLCipher and the notices are embedded in the resulting apps.
