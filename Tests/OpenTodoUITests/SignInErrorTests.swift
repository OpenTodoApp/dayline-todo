import XCTest

#if os(iOS)
/// Error screens of the sign-in flow, scripted with `--sign-in-scenario=<name>`. Each
/// scenario fails once and succeeds after the offered action (version errors excepted).
final class SignInErrorTests: XCTestCase {
    @MainActor
    func testDatabaseRetryRestoresTasks() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--fixture-database-retry"])
        let retry = app.buttons["Retry"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        let rows = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'task-row-'")).firstMatch
        XCTAssertFalse(rows.exists)
        let changes = "3 changes on this device"
        let message = NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", changes, changes)
        XCTAssertTrue(app.staticTexts.matching(message).firstMatch.exists)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 10))
        XCTAssertTrue(rows.waitForExistence(timeout: 12))
    }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testOfflineOffersRetry() {
        let app = XCUIApplication.signIn(scenario: "offline")
        app.enterServer()
        XCTAssertTrue(app.element(containing: "You're offline").waitForPresence(timeout: 10))
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.secureTextFields["signIn.apiToken"].waitForPresence(timeout: 10))
    }

    @MainActor
    func testTunnelDownSaysServerNotReachable() {
        let app = XCUIApplication.signIn(scenario: "tunnelUnavailable")
        app.enterServer()
        XCTAssertTrue(app.element(containing: "Your server isn't reachable right now").waitForPresence(timeout: 10))
        XCTAssertTrue(app.element(containing: "Cloudflare Ray ID").exists)
        app.buttons["Retry"].tap()
        XCTAssertTrue(app.secureTextFields["signIn.apiToken"].waitForPresence(timeout: 10))
    }

    @MainActor
    func testChallengeHasNoteForServerOwner() {
        let app = XCUIApplication.signIn(scenario: "challenge")
        app.enterServer()
        XCTAssertTrue(app.element(containing: "Cloudflare is blocking the app").waitForPresence(timeout: 10))
        XCTAssertTrue(app.element(containing: "WAF skip rule").exists)
    }

    @MainActor
    func testAccessDeniedOffersAnotherAccount() {
        let app = XCUIApplication.signIn(scenario: "accessDenied")
        app.enterServer()
        let login = app.buttons["signIn.cloudflareLogin"]
        XCTAssertTrue(login.waitForPresence(timeout: 10))
        login.tap()
        XCTAssertTrue(
            app.element(containing: "Your account doesn't have access to this server").waitForPresence(timeout: 10))
        app.buttons["Sign In with Another Account"].tap()
        XCTAssertTrue(app.secureTextFields["signIn.apiToken"].waitForPresence(timeout: 10))
    }

    /// "Sign in again" after the Access session ended, when Access denies the identity the
    /// login remembers (issue #123): "Sign in with another account" logs in again in a fresh
    /// session, and the gate's banner goes away. Starts signed in, on fixture data.
    @MainActor
    func testSignInAgainDeniedOffersFreshSession() {
        let app = XCUIApplication.signIn(scenario: "signInAgainAccessDenied")
        let expired = app.element(containing: "Your Cloudflare Access session has expired")
        XCTAssertTrue(expired.waitForPresence(timeout: 10))
        app.buttons["Sign In"].firstMatch.tap()

        let denied = app.element(containing: "Your account doesn't have access to this server")
        XCTAssertTrue(denied.waitForPresence(timeout: 10))
        app.buttons["Sign In with Another Account"].firstMatch.tap()

        // The fresh login takes the fake's 0.3 s; a denial would bring the banner back.
        XCTAssertTrue(denied.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.element(containing: "Waiting for Cloudflare sign-in").waitForNonExistence(timeout: 10))
        XCTAssertFalse(denied.waitForExistence(timeout: 2))
        XCTAssertFalse(expired.exists)
        XCTAssertFalse(app.buttons["Sign In"].exists)
    }

    /// "Sign in again" is part of the list, below the navigation bar and its title, not
    /// drawn behind them (issue #311).
    @MainActor
    func testSignInAgainBannerSitsBelowTheTitle() {
        // Task 551 is an open Inbox task far below the initial viewport.
        let anchor = "fixture-en-large-551"
        let defaults: KeyValuePairs<String, String> = [
            "OpenTodoFixtureScenario": "large",
            "OpenTodoFixtureTaskCount": "1100",
            "OpenTodoFixtureInboxAnchor": anchor,
        ]
        let ordinary = XCUIApplication.launchWithFixtures(defaults: defaults)
        let row = ordinary.descendants(matching: .any)["task-row-\(anchor)"].firstMatch
        waitUntil("Inbox restores the saved task without a notice", in: ordinary) {
            row.exists && row.isHittable
        }

        let app = XCUIApplication.launchWithFixtures(
            defaults: defaults, flags: ["--sign-in-scenario=signInAgainAccessDenied"])
        let banner = app.descendants(matching: .any)["signInAgain"].firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        let bar = app.navigationBars.firstMatch
        XCTAssertTrue(bar.waitForPresence(timeout: 10))
        XCTAssertGreaterThanOrEqual(
            banner.frame.minY, bar.frame.maxY - 1,
            "The banner (\(banner.frame)) overlaps the navigation bar (\(bar.frame))")
    }

    @MainActor
    func testAccessLoginRequiredOffersLoginAndServiceToken() {
        let app = XCUIApplication.signIn(scenario: "accessGate")
        app.enterServer()
        let login = app.buttons["signIn.cloudflareLogin"]
        XCTAssertTrue(login.waitForPresence(timeout: 10))
        login.tap()
        app.enterAPIToken()
        XCTAssertTrue(
            app.element(containing: "This server is protected by Cloudflare Access").waitForPresence(timeout: 10))
        XCTAssertTrue(app.buttons["Sign In"].exists)
        app.buttons["Use Service Token"].tap()
        XCTAssertTrue(app.textFields["signIn.clientID"].waitForPresence(timeout: 10))
    }

    @MainActor
    func testServerRefusalBeforeTokenEntryOffersRetry() {
        let app = XCUIApplication.signIn(scenario: "refusedProbe")
        app.enterServer()
        let refusal = app.element(containing: "Your server refused the request")
        XCTAssertTrue(refusal.waitForPresence(timeout: 10))
        XCTAssertFalse(app.element(containing: "This token isn't valid").exists)
        XCTAssertFalse(app.buttons["Paste Token Again"].exists)
        let token = app.secureTextFields["signIn.apiToken"]
        XCTAssertFalse(token.exists)
        let retry = app.buttons["Retry"].firstMatch
        guard waitForStableControl(retry, "The server check offers Retry", in: app) else { return }
        retry.tap()
        XCTAssertTrue(token.waitForPresence(timeout: 10))
        XCTAssertFalse(refusal.exists)
    }

    @MainActor
    func testInvalidTokenPasteAgain() {
        let app = XCUIApplication.signIn(scenario: "invalidToken")
        app.enterServer()
        app.enterAPIToken()
        XCTAssertTrue(app.element(containing: "This token isn't valid").waitForPresence(timeout: 10))
        app.buttons["Paste Token Again"].tap()
        app.enterAPIToken()
        XCTAssertTrue(app.buttons["signIn.start"].waitForPresence(timeout: 10))
    }

    @MainActor
    func testExpiredTokenNamesOpenTodo() {
        let app = XCUIApplication.signIn(scenario: "expiredToken")
        app.enterServer()
        app.enterAPIToken()
        XCTAssertTrue(app.element(containing: "Your OpenTodo token is no longer valid").waitForPresence(timeout: 10))
    }

    @MainActor
    func testUnsupportedVersionShowsBothVersions() {
        let app = XCUIApplication.signIn(scenario: "unsupportedVersion")
        app.enterServer()
        XCTAssertTrue(app.element(containing: "This server version isn't supported").waitForPresence(timeout: 10))
        XCTAssertTrue(app.element(containing: "Server version: 1.5.0").exists)
        XCTAssertTrue(app.element(containing: "Minimum version: 1.6.0").exists)
        XCTAssertFalse(app.buttons["Retry"].exists)
    }

    @MainActor
    func testReadOnlyTokenAsksForFullAccess() {
        let app = XCUIApplication.signIn(scenario: "readOnlyToken")
        app.enterServer()
        app.enterAPIToken()
        XCTAssertTrue(app.element(containing: "Create a token with Full access").waitForPresence(timeout: 10))
        app.enterAPIToken()
        XCTAssertTrue(app.buttons["signIn.start"].waitForPresence(timeout: 10))
    }
}
#endif
