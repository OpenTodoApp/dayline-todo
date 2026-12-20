import XCTest

/// Transient UI (the undo toast in the bottom accessory or a detail's toolbar, Quick
/// Add's "Added to …" confirmation, Settings' "Copied") goes away on its own a few
/// seconds after it appears (six for the toast and the confirmation, two for "Copied";
/// `TransientUIDuration` in OpenTodoFeatures). On a busy simulator, the other effects
/// of the same action (a sheet closing, a row leaving its list) can take longer than
/// that to show, and a test that checks them before it taps Undo raced the timer
/// (issue #181; first seen in #108).
///
/// So every UI test launch passes `--transient-ui-seconds=60` (read only by Debug builds):
/// the shared launch helper adds it (``AppLaunchArguments``, AppLaunch.swift), and
/// transient UI stays a minute, well past any test's waits. A test still checks the
/// transient UI first, while it is certainly there, and only then waits for the slower
/// effects (``XCTestCase/checkTransientUI(_:timeout:_:file:line:then:)``, issue #129).
/// The expiry tests launch with `keepsTransientUI: false` and check that the status
/// text goes away after the standard timer and that Undo stays available.
extension XCUIApplication {
    /// How long transient UI stays in UI tests.
    static let transientUISeconds = 60

    /// The launch argument that keeps transient UI ``transientUISeconds``
    /// (`--transient-ui-seconds=<n>`, `TransientUIDuration` in the app). A bare flag: it
    /// goes after every `-key value` pair (``AppLaunchArguments``, issue #160).
    static let transientUIArgument = "--transient-ui-seconds=\(transientUISeconds)"
}

extension XCTestCase {
    /// Checks the transient `element` first, then runs `slowerChecks`, the assertions
    /// that wait for the other effects of the same action.
    ///
    /// ```swift
    /// let undo = app.buttons["undo-button"]
    /// checkTransientUI(undo, "The change can be undone") {
    ///     XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The task leaves Today")
    /// }
    /// undo.tap()
    /// ```
    ///
    /// - Parameters:
    ///   - element: The toast, confirmation or its button. Asserted to appear within
    ///     `timeout`.
    ///   - message: The assertion's message for `element`.
    ///   - slowerChecks: The assertions on the action's other effects. Quick checks on
    ///     the transient UI itself (its label) go first in it.
    @MainActor
    func checkTransientUI(
        _ element: XCUIElement,
        timeout: TimeInterval = 5,
        _ message: @autoclosure () -> String = "",
        file: StaticString = #filePath,
        line: UInt = #line,
        then slowerChecks: () -> Void = {}
    ) {
        XCTAssertTrue(element.waitForPresence(timeout: timeout), message(), file: file, line: line)
        slowerChecks()
    }
}
