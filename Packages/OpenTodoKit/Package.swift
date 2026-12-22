// swift-tools-version: 6.0
//
// OpenTodoKit: all non-UI logic of OpenTodo for Apple.
// Module responsibilities and dependency directions: docs/architecture.md ("Modules").
// Dependencies only point downward in that table. Third-party: GRDB (SQLite), used
// only by OpenTodoPersistence; the reason is documented there (WP-22). Test-only:
// swift-snapshot-testing, for the iOS snapshot tests of OpenTodoDesignSystem (WP-10).

import PackageDescription

let modules = [
    "OpenTodoModel",
    "OpenTodoFixtures",
    "OpenTodoAPI",
    "OpenTodoCredentials",
    "OpenTodoPersistence",
    "OpenTodoSync",
    "OpenTodoRepository",
    "OpenTodoFeatures",
    "OpenTodoDesignSystem",
    "OpenTodoWatchBridge",
    "OpenTodoExtensionBridge",
]

let package = Package(
    name: "OpenTodoKit",
    defaultLocalization: "en",
    platforms: [
        .iOS("26.0"),
        .macOS("26.0"),
        .watchOS("26.0"),
    ],
    products: modules.map { .library(name: $0, targets: [$0]) },
    dependencies: [
        // SQLite for OpenTodoPersistence (WP-22). Builds on Apple platforms and Linux.
        .package(path: "Vendor/GRDB.swift"),
        // Snapshot tests of OpenTodoDesignSystem (iOS only). Test-only.
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
    ],
    targets: [
        // Value types, no I/O. (Linux)
        .target(name: "OpenTodoModel"),
        // Invented English and German sample data. (Linux)
        .target(name: "OpenTodoFixtures", dependencies: ["OpenTodoModel"]),
        // HTTP client and error classification, WP-20. (Linux)
        .target(
            name: "OpenTodoAPI",
            dependencies: ["OpenTodoModel"],
            // Pinned server schema (v1.15.0); input for code generation later, not a resource.
            exclude: ["openapi.yaml"]
        ),
        // Keychain storage and the WebKit-free parts of the Access login, WP-21. The Keychain
        // store is Apple-only (`#if canImport(Security)`); the rest builds on Linux.
        .target(name: "OpenTodoCredentials", dependencies: ["OpenTodoModel"]),
        // LocalStore protocol and SQLite implementation, WP-22.
        .target(
            name: "OpenTodoPersistence",
            dependencies: ["OpenTodoModel", .product(name: "GRDB", package: "GRDB.swift")]
        ),
        // SyncEngine actor, WP-30. (Linux)
        .target(name: "OpenTodoSync", dependencies: ["OpenTodoModel", "OpenTodoAPI", "OpenTodoPersistence"]),
        // The only API the UI layer uses.
        .target(
            name: "OpenTodoRepository",
            // OpenTodoAPI directly: LiveRepository takes the client its SyncEngine (WP-30) uses.
            dependencies: ["OpenTodoModel", "OpenTodoAPI", "OpenTodoPersistence", "OpenTodoSync"]
        ),
        // @Observable @MainActor screen models. API and Credentials: the live sign-in and
        // the stored accounts (WP-21). Sync: the app's sync triggers (WP-24). ExtensionBridge:
        // the app's side of the widgets and extensions (WP-51).
        .target(
            name: "OpenTodoFeatures",
            dependencies: [
                "OpenTodoRepository", "OpenTodoAPI", "OpenTodoCredentials", "OpenTodoSync", "OpenTodoExtensionBridge",
            ],
            // Dayline Help, as Markdown: read on GitHub and bundled for offline use (docs/help/README.md).
            resources: [.copy("Help/Guide")]
        ),
        // SwiftUI components, WP-10. Text logic is Linux-safe; views need SwiftUI.
        // Fixtures feed the previews and snapshot galleries (DEBUG only).
        .target(
            name: "OpenTodoDesignSystem",
            dependencies: ["OpenTodoModel", "OpenTodoFixtures"],
            resources: [.process("Resources")]
        ),
        // iPhone <-> Watch bridge, WP-32: versioned messages, the Watch's durable command
        // queue, the iPhone's command intake and snapshot publishing, behind a transport
        // protocol that WatchConnectivity implements in the apps. Model only, so the Watch
        // app links no database or network code. (Linux)
        .target(name: "OpenTodoWatchBridge", dependencies: ["OpenTodoModel"]),
        // App <-> extensions (widgets, controls, the Share extension, the Watch complication's
        // link), WP-51: the shared App Group folder with the app's Today state and the
        // extensions' command queue, what the widget shows, and shared items as a task draft.
        // Model and the Watch's Today snapshot only, so an extension links no database or
        // network code and holds no credentials. (Linux)
        .target(name: "OpenTodoExtensionBridge", dependencies: ["OpenTodoModel", "OpenTodoWatchBridge"]),

        .testTarget(name: "OpenTodoModelTests", dependencies: ["OpenTodoModel"]),
        // Recorded and synthetic HTTP responses: Tests/OpenTodoAPITests/Fixtures/README.md.
        .testTarget(
            name: "OpenTodoAPITests",
            dependencies: ["OpenTodoAPI", "OpenTodoModel"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "OpenTodoFixturesTests",
            dependencies: ["OpenTodoFixtures", "OpenTodoModel"]
        ),
        .testTarget(
            name: "OpenTodoRepositoryTests",
            dependencies: [
                "OpenTodoRepository", "OpenTodoFixtures", "OpenTodoModel", "OpenTodoAPI", "OpenTodoPersistence",
                "OpenTodoSync",
                // Issue #75: the Watch bridge end to end against LiveRepository and its fake server.
                "OpenTodoWatchBridge",
                // Exercise reminder and Spotlight reads against the same large synced account.
                // WP-51: the extensions' queue taken in and synced exactly once, end to end.
                "OpenTodoFeatures", "OpenTodoExtensionBridge",
                // Audit A-3 to A-5: damaged rows, and the queries the observations run per commit.
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        // Sync engine property tests against a fake server built from upstream docs/sync.md.
        .testTarget(
            name: "OpenTodoSyncTests",
            dependencies: [
                "OpenTodoSync", "OpenTodoAPI", "OpenTodoPersistence", "OpenTodoModel", "OpenTodoFixtures",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "OpenTodoFeaturesTests",
            dependencies: [
                "OpenTodoFeatures", "OpenTodoRepository", "OpenTodoFixtures", "OpenTodoModel",
                "OpenTodoDesignSystem", "OpenTodoPersistence",
                // WP-21: the live sign-in over a stub transport, stored accounts.
                "OpenTodoAPI", "OpenTodoCredentials",
                // Issue #149: the Watch link on the account session's hook.
                // Issue #27: the Watch reads the iPhone's reminder notifications.
                "OpenTodoWatchBridge",
                // WP-51: the intake of commands queued by extensions, the widgets' Today state.
                "OpenTodoExtensionBridge",
                // Audit B-7: an account database whose outbox can no longer be read.
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(name: "OpenTodoCredentialsTests", dependencies: ["OpenTodoCredentials"]),
        .testTarget(
            name: "OpenTodoPersistenceTests",
            dependencies: [
                "OpenTodoPersistence", "OpenTodoFixtures", "OpenTodoModel",
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "OpenTodoWatchBridgeTests",
            // OpenTodoRepository: end-to-end intake tests against FixtureRepository.
            dependencies: ["OpenTodoWatchBridge", "OpenTodoFixtures", "OpenTodoModel", "OpenTodoRepository"]
        ),
        .testTarget(
            name: "OpenTodoExtensionBridgeTests",
            dependencies: ["OpenTodoExtensionBridge", "OpenTodoWatchBridge", "OpenTodoModel"]
        ),
        .testTarget(
            name: "OpenTodoDesignSystemTests",
            dependencies: [
                "OpenTodoDesignSystem",
                "OpenTodoFixtures",
                "OpenTodoModel",
                .product(
                    name: "SnapshotTesting",
                    package: "swift-snapshot-testing",
                    condition: .when(platforms: [.iOS])
                ),
            ],
            exclude: ["__Snapshots__"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
