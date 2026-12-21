// swift-tools-version: 6.1
// Runtime targets of GRDB.swift v7.12.1, with upstream's SQLCipher configuration on Apple.
import PackageDescription

#if os(macOS)
let dependencies: [Package.Dependency] = [
    .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0")
]
let cipher = Target.Dependency.product(name: "SQLCipher", package: "SQLCipher.swift")
let adapter = Target.target(name: "GRDBSQLCipher", dependencies: [cipher])
let sqlite: [Target.Dependency] = [cipher, "GRDBSQLCipher"]
let settings: [SwiftSetting] = [.define("SQLCipher"), .define("SQLITE_HAS_CODEC")]
let cSettings: [CSetting] = [.define("SQLITE_HAS_CODEC")]
#else
let dependencies: [Package.Dependency] = []
let adapter = Target.systemLibrary(name: "GRDBSQLite", providers: [.apt(["libsqlite3-dev"])])
let sqlite: [Target.Dependency] = ["GRDBSQLite"]
let settings: [SwiftSetting] = [.define("SQLITE_DISABLE_SNAPSHOT")]
let cSettings: [CSetting] = []
#endif

let package = Package(
    name: "GRDB",
    platforms: [.iOS(.v13), .macOS(.v10_15), .tvOS(.v13), .watchOS(.v9)],
    products: [.library(name: "GRDB", targets: ["GRDB"])],
    dependencies: dependencies,
    targets: [
        adapter,
        .target(
            name: "GRDB", dependencies: sqlite, path: "GRDB",
            resources: [.copy("PrivacyInfo.xcprivacy"), .copy("ThirdPartyNotices.txt")],
            cSettings: cSettings,
            swiftSettings: settings + [
                .define("SQLITE_ENABLE_FTS5"), .define("SQLITE_ENABLE_SNAPSHOT"),
                .enableUpcomingFeature("MemberImportVisibility"),
            ])
    ])
