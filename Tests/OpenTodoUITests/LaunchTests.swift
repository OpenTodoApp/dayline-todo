import XCTest

#if os(iOS)
final class LaunchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsToday() {
        let app = XCUIApplication.launchWithFixtures()
        XCTAssertTrue(app.staticTexts["Today"].firstMatch.waitForExistence(timeout: 10))
    }
}
#endif
