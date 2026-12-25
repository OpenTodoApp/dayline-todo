#if os(macOS)
import XCTest

/// "Sign in again" on the Mac (issue #311): the banner has its own place at the top of the
/// task list column. It pushes the rows down and covers neither the sidebar (its header,
/// Inbox and Today) nor the toolbar. Before, it was drawn over the top of the
/// whole window. Starts signed in on fixture data, with the Access session expired.
///
/// The macOS CI job runs these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`,
/// docs/workflow.md, "macOS UI tests").
final class MacSignInBannerTests: XCTestCase {
    @MainActor
    func testDatabaseRetryRestoresTasks() {
        let app = XCUIApplication.launchMac(flags: ["--fixture-database-retry"])
        let window = app.windows.firstMatch
        let retry = window.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        let rows = window.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-row-'")).firstMatch
        XCTAssertFalse(rows.exists)
        let changes = "3 changes on this device"
        let message = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", changes, changes)
        XCTAssertTrue(window.staticTexts.matching(message).firstMatch.exists)
        retry.click()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 10))
        XCTAssertTrue(rows.waitForExistence(timeout: 12))
    }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSignInAgainBannerHasItsOwnPlaceInTheListColumn() {
        let app = XCUIApplication.launchMac(flags: ["--sign-in-scenario=signInAgainAccessDenied"])
        let banner = app.descendants(matching: .any)["signInAgain"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))

        for item in ["inbox", "today"] {
            let row = app.descendants(matching: .any)["sidebar-\(item)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            XCTAssertFalse(
                banner.frame.intersects(row.frame),
                "The banner (\(banner.frame)) covers the sidebar's \(item) row (\(row.frame))")
        }

        let toolbar = app.toolbars.firstMatch
        if toolbar.exists {
            XCTAssertGreaterThanOrEqual(
                banner.frame.minY, toolbar.frame.maxY - 1,
                "The banner (\(banner.frame)) sits under the toolbar (\(toolbar.frame))")
        }

        let firstRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-row-'")).firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(
            firstRow.frame.minY, banner.frame.maxY - 1,
            "The first task row (\(firstRow.frame)) starts below the banner (\(banner.frame))")
    }
}
#endif
