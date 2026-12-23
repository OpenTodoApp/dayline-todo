import XCTest

#if os(iOS)
import UIKit

/// The sign-in flow on fake auth, reached with `--sign-in-scenario=<name>`
/// (App/Shared/SignIn/SignInGate.swift). No network, no real hostnames or tokens.
final class SignInFlowTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testModeATunnelOnlyHappyPath() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer()
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected directly")
        app.buttons["signIn.start"].tap()
        XCTAssertTrue(app.staticTexts["Today"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testEncryptedAccountExplainsLimitsBeforeStartingSync() {
        let app = XCUIApplication.signIn(scenario: "encryptedAccount")
        app.enterServer()
        app.enterAPIToken()
        let notice = app.element(containing: "End-to-end encryption is on")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        let explanation = notice.label
        XCTAssertTrue(explanation.contains("on this device with your passphrase or recovery key"))
        XCTAssertTrue(explanation.contains("Personal tasks stay end-to-end encrypted"))
        XCTAssertTrue(explanation.contains("Tasks in shared projects aren’t end-to-end encrypted"))
        XCTAssertTrue(explanation.contains("work with this account while it’s unlocked, but not with every task"))
        XCTAssertTrue(explanation.contains("Widgets, Share and Spotlight get no text from its tasks"))
        XCTAssertTrue(explanation.contains("Its notifications never name a task, and location reminders stay off"))
        app.buttons["signIn.back"].tap()
        XCTAssertTrue(app.secureTextFields["signIn.apiToken"].waitForExistence(timeout: 10))
        XCTAssertFalse(notice.exists)
    }

    @MainActor
    func testEncryptedAccountCanReadTheNoticeAndReachStartAtLargestTextSize() {
        let app = XCUIApplication.signIn(
            scenario: "encryptedAccount",
            defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
        app.enterServer()
        app.enterAPIToken()
        let notice = app.element(containing: "End-to-end encryption is on")
        XCTAssertTrue(notice.waitForExistence(timeout: 10))
        XCTAssertTrue(notice.label.contains("Drafts are kept in memory only"))
        let start = app.buttons["signIn.start"]
        for _ in 0..<12 {
            if start.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(start.isHittable)
        app.buttons["signIn.back"].tap()
        XCTAssertTrue(app.secureTextFields["signIn.apiToken"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testSignInButtonSubmitsTokenWithoutReturn() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer()
        let field = app.secureTextFields["signIn.apiToken"]
        XCTAssertTrue(field.waitForPresence(timeout: 10))
        field.tap()
        field.typeText("ot_uitest-not-a-token")
        let signIn = app.buttons["signIn.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        if !signIn.isHittable { app.swipeUp() }
        XCTAssertTrue(signIn.isHittable)
        signIn.tap()
        app.expectSignedIn(connection: "Connected directly")
    }

    /// TestFlight TF-6 (build 20261213.1146): "After entering the token the sign in button
    /// does not respond". That build could reach the token step without a connection mode,
    /// where Sign In returned without a word; #24 fixed it (`SignInModelTests`, "An
    /// authentication error during the probe cannot open an unconfigured token form"). These
    /// tests keep the way testers enter the token working: pasted from the pasteboard, as
    /// they copy it from the OpenTodo web app, and submitted while the keyboard is open.
    @MainActor
    func testPastedTokenSubmitsWithReturn() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer()
        let field = app.pasteAPIToken()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        field.typeText("\n")
        app.expectSignedIn(connection: "Connected directly")
    }

    /// TF-6: the pasted token, submitted with the Sign In button while the keyboard is
    /// still open.
    @MainActor
    func testPastedTokenSubmitsWithSignInButtonWhileKeyboardIsOpen() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer()
        app.pasteAPIToken()
        XCTAssertTrue(app.keyboards.firstMatch.exists)
        let signIn = app.buttons["signIn.signIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 10))
        if !signIn.isHittable { app.swipeUp() }
        XCTAssertTrue(signIn.isHittable)
        signIn.tap()
        app.expectSignedIn(connection: "Connected directly")
    }

    /// TF-6 after a rejected token: "Paste Token Again" empties the field (the tester's
    /// screenshot showed it empty with Sign In enabled); the token pasted next signs in
    /// with Return.
    @MainActor
    func testPastedTokenSubmitsAfterPasteTokenAgain() {
        let app = XCUIApplication.signIn(scenario: "invalidToken")
        app.enterServer()
        app.enterAPIToken()
        XCTAssertTrue(app.descendants(matching: .any)["signIn.error"].waitForExistence(timeout: 10))
        let again = app.buttons["Paste Token Again"]
        XCTAssertTrue(again.waitForPresence(timeout: 5))
        again.tap()
        let field = app.pasteAPIToken()
        field.typeText("\n")
        app.expectSignedIn(connection: "Connected directly")
    }

    @MainActor
    func testModeBAccessLoginHappyPath() {
        let app = XCUIApplication.signIn(scenario: "accessLogin")
        app.enterServer()
        XCTAssertTrue(app.element(containing: "This server is protected by Cloudflare Access").waitForExistence(timeout: 10))
        let login = app.buttons["signIn.cloudflareLogin"]
        XCTAssertTrue(login.waitForPresence(timeout: 10))
        login.tap()
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected through your Cloudflare Access login")
    }

    /// Mode B through the system browser (issue #115); the fake answers like the relay would.
    @MainActor
    func testModeBBrowserLoginHappyPath() {
        let app = XCUIApplication.signIn(scenario: "accessLogin")
        app.enterServer()
        let browser = app.buttons["signIn.browserLogin"]
        XCTAssertTrue(browser.waitForExistence(timeout: 10))
        // The login inside the app stays for the email code and GitHub.
        XCTAssertTrue(app.buttons["signIn.cloudflareLogin"].exists)
        browser.tap()
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected through your Cloudflare Access login")
    }

    @MainActor
    func testModeCServiceTokenHappyPath() {
        let app = XCUIApplication.signIn(scenario: "serviceToken")
        app.enterServer()
        let clientID = app.textFields["signIn.clientID"]
        XCTAssertTrue(clientID.waitForPresence(timeout: 10))
        clientID.tap()
        clientID.typeText("uitest-client-id.access\n")
        let secret = app.secureTextFields["signIn.clientSecret"]
        XCTAssertTrue(secret.waitForPresence(timeout: 5))
        secret.tap()
        secret.typeText("uitest-not-a-secret\n")
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected through a Cloudflare Access service token")
    }

    @MainActor
    func testAccessChoiceExplainsBothWays() {
        let app = XCUIApplication.signIn(scenario: "accessChoice")
        app.enterServer()
        let serviceToken = app.buttons["signIn.choice.serviceToken"]
        XCTAssertTrue(serviceToken.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["signIn.choice.login"].exists)
        serviceToken.tap()
        XCTAssertTrue(app.textFields["signIn.clientID"].waitForExistence(timeout: 5))
        app.buttons["signIn.back"].tap()
        XCTAssertTrue(app.buttons["signIn.choice.login"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testShowSignInStartsWithAccessLogin() {
        let app = XCUIApplication.signIn(flags: ["--show-sign-in"])
        app.enterServer()
        XCTAssertTrue(app.buttons["signIn.cloudflareLogin"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testLocalHTTPRequiresConsentBeforeSendingTheToken() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer("http://nas.local:8080")
        app.enterAPIToken()
        let problem = app.descendants(matching: .any)["signIn.inputProblem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["signIn.start"].exists)
        let consent = app.switches["signIn.allowUnencrypted"].firstMatch
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        XCTAssertTrue(consent.label.contains("nas.local:8080"))
        if !consent.isHittable { app.swipeUp() }
        guard waitForStableControl(consent, "The consent switch settles", in: app) else { return }
        // SwiftUI exposes the full row as a switch. Its centre is the label.
        XCTAssertEqual(consent.value as? String, "0")
        consent.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        waitUntil("Consent clears the warning", in: app) { !problem.exists }
        let signIn = app.buttons["signIn.signIn"]
        if !signIn.isHittable { app.swipeUp() }
        guard waitForStableControl(signIn, "Consent enables Sign In", in: app) else { return }
        signIn.tap()
        waitUntil("The direct connection is ready", in: app) {
            app.buttons["signIn.start"].exists && app.element(containing: "Connected directly").exists
        }
    }

    @MainActor
    func testHTTPAddressIsRejected() {
        let app = XCUIApplication.signIn(scenario: "tunnelOnly")
        app.enterServer("http://opentodo.example.com")
        XCTAssertTrue(app.descendants(matching: .any)["signIn.inputProblem"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.textFields["signIn.server"].exists)
    }
}

// MARK: - Helpers

extension XCUIApplication {
    /// Launches the app in English with the sign-in flow on the given fake scenario. The
    /// sign-in flags win over `--fixtures` (``AppLaunchArguments``). `defaults` are more
    /// `-key value` pairs and `flags` more bare flags: a pair passed as flags leaves its value
    /// without a dash, which `AppLaunchArguments.make` refuses with a trap.
    @MainActor
    static func signIn(
        scenario: String? = nil, defaults: KeyValuePairs<String, String> = [:], flags: [String] = []
    ) -> XCUIApplication {
        let scenarioFlags = scenario.map { ["--sign-in-scenario=\($0)"] } ?? []
        return .launchWithFixtures(defaults: defaults, flags: scenarioFlags + flags, resetsNavigation: false)
    }

    /// Types the server address (replacing a pre-filled one) and submits it with Return.
    @MainActor
    func enterServer(_ address: String = "opentodo.example.com") {
        let field = textFields["signIn.server"]
        XCTAssertTrue(field.waitForPresence(timeout: 10))
        field.tap()
        if let value = field.value as? String, !value.isEmpty, value != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        field.typeText(address + "\n")
    }

    /// Pastes (types) a made-up API token and submits it.
    @MainActor
    func enterAPIToken(_ token: String = "ot_uitest-not-a-token") {
        let field = secureTextFields["signIn.apiToken"]
        XCTAssertTrue(field.waitForPresence(timeout: 10))
        field.tap()
        field.typeText(token + "\n")
    }

    /// Puts a made-up API token on the pasteboard and pastes it into the token field with
    /// the edit menu, without submitting it. The keyboard stays open.
    @MainActor
    @discardableResult
    func pasteAPIToken(_ token: String = "ot_uitest-not-a-token") -> XCUIElement {
        UIPasteboard.general.string = token
        let field = secureTextFields["signIn.apiToken"]
        XCTAssertTrue(field.waitForPresence(timeout: 10))
        field.tap()
        // A tap on the field once it has the keyboard focus shows the edit menu with Paste.
        // Two taps 0.4 s apart once got no menu (private CI run of #95), so the second tap
        // waits for the focus, and a long press tries once more when the menu stays away.
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, "The token field has the keyboard focus")
        let menuItemOrButton = NSPredicate(
            format: "label == 'Paste' AND (elementType == %d OR elementType == %d)",
            XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)
        let paste = descendants(matching: .any).matching(menuItemOrButton).firstMatch
        field.tap()
        if !paste.waitForExistence(timeout: 3) { field.press(forDuration: 1) }
        XCTAssertTrue(paste.waitForPresence(timeout: 5))
        paste.tap()
        // A secure field shows one dot per character.
        let pasted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value.length == %d", token.count), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed, "The token field holds the pasted token")
        return field
    }

    /// Checks the done step.
    @MainActor
    func expectSignedIn(connection: String) {
        XCTAssertTrue(buttons["signIn.start"].waitForExistence(timeout: 10))
        XCTAssertTrue(element(containing: "You're signed in").exists)
        XCTAssertTrue(element(containing: connection).exists)
        XCTAssertTrue(element(containing: "opentodo.example.com").exists)
    }

    /// The first element whose label contains `text` (error banners combine title,
    /// message and details into one element).
    @MainActor
    func element(containing text: String) -> XCUIElement {
        descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}
#endif
