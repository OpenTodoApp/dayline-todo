import XCTest

/// The launch arguments of every UI test (issue #139): `-key value` defaults first, the
/// bare flags last, and `--fixtures` always among the flags.
///
/// - **`--fixtures` always.** Since WP-24 the app is live by default (`AppLaunchMode`): a
///   launch without it shows the sign-in flow, or the account stored on the machine that
///   runs the tests. New tests came in without it three times (#108, #112, #133), so no UI
///   test builds its own arguments: every launch goes through
///   ``XCUIApplication/launchWithFixtures(defaults:flags:resetsNavigation:keepsTransientUI:)`` (on the Mac
///   through `XCUIApplication.launchMac`, which calls it), and `scripts/ci/lint.sh` fails
///   on an `XCUIApplication()` or `.launch()` anywhere else. The sign-in flags
///   (`--show-sign-in`, `--sign-in-scenario=<name>`) win over it, so the sign-in tests
///   still see the sign-in flow on fake auth.
/// - **Transient UI stays a minute** (issue #181): `--transient-ui-seconds=60`
///   (``XCUIApplication/transientUIArgument``, TransientUI.swift) unless a launch passes
///   `keepsTransientUI: false` to exercise the standard timer.
/// - **Bare flags last** (issue #160): on the Mac, AppKit pairs the arguments as
///   `-key value` and opens whatever is left over as a file; a bare flag before a pair
///   leaves the pair's value over and the app opens no window. On iPhone the order does
///   not matter, so both platforms use the same order.
enum AppLaunchArguments {
    /// Fixture data, never a live account stored on this machine.
    static let fixtures = "--fixtures"

    /// English UI with US formats, the language every UI test asserts on.
    static let standardDefaults: KeyValuePairs<String, String> = [
        "AppleLanguages": "(en)",
        "AppleLocale": "en_US",
    ]

    /// The arguments for a launch: ``standardDefaults`` without those `defaults` replaces (an
    /// audit in German), then `OpenTodoResetNavigation` when
    /// `resetsNavigation` is `true` (start on Today with empty paths, no search text and no
    /// Quick Add draft an earlier run left behind), then `defaults`, all as `-key value`
    /// pairs; then ``fixtures``, ``XCUIApplication/transientUIArgument`` when
    /// `keepsTransientUI` is `true`, and `flags`.
    @MainActor
    static func make(
        defaults: [(key: String, value: String)] = [], flags: [String] = [], resetsNavigation: Bool = true,
        keepsTransientUI: Bool = true
    ) -> [String] {
        precondition(flags.allSatisfy { $0.hasPrefix("-") }, "A flag without a dash would be opened as a file")
        var pairs = standardDefaults.filter { standard in !defaults.contains { $0.key == standard.key } }
        if resetsNavigation { pairs.append((key: "OpenTodoResetNavigation", value: "YES")) }
        pairs += defaults
        var bare = [fixtures]
        if keepsTransientUI { bare.append(XCUIApplication.transientUIArgument) }
        return pairs.flatMap { ["-\($0.key)", $0.value] } + bare + flags.filter { !bare.contains($0) }
    }
}

extension XCUIApplication {
    /// Launches the app on fixture data with
    /// ``AppLaunchArguments/make(defaults:flags:resetsNavigation:keepsTransientUI:)``:
    /// the only way a UI test launches the app (issue #139).
    ///
    /// ```swift
    /// let app = XCUIApplication.launchWithFixtures()
    /// let large = XCUIApplication.launchWithFixtures(
    ///     defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
    /// let signIn = XCUIApplication.launchWithFixtures(flags: ["--sign-in-scenario=offline"])
    /// ```
    ///
    /// - Parameters:
    ///   - defaults: More `-key value` defaults, after the standard ones.
    ///   - flags: More bare flags, after `--fixtures`.
    ///   - resetsNavigation: `false` keeps what an earlier launch left (a relaunch that
    ///     restores the Quick Add draft).
    ///   - keepsTransientUI: `false` keeps the standard durations of the undo toast and the
    ///     confirmations (TransientUI.swift), for tests of the timer.
    @MainActor
    @discardableResult
    static func launchWithFixtures(
        defaults: KeyValuePairs<String, String> = [:], flags: [String] = [], resetsNavigation: Bool = true,
        keepsTransientUI: Bool = true
    ) -> XCUIApplication {
        launchWithFixtures(
            defaultPairs: Array(defaults), flags: flags, resetsNavigation: resetsNavigation,
            keepsTransientUI: keepsTransientUI)
    }

    /// ``launchWithFixtures(defaults:flags:resetsNavigation:keepsTransientUI:)`` with the
    /// defaults as an array, for launch helpers that add defaults of their own (`launchMac`).
    @MainActor
    static func launchWithFixtures(
        defaultPairs: [(key: String, value: String)], flags: [String], resetsNavigation: Bool,
        keepsTransientUI: Bool = true
    ) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = AppLaunchArguments.make(
            defaults: defaultPairs, flags: flags, resetsNavigation: resetsNavigation,
            keepsTransientUI: keepsTransientUI)
        // A failed launch can end the test even with continueAfterFailure enabled. Marking it
        // expected can report success before the first assertion runs (issue #302).
        app.launch()
        return app
    }
}
