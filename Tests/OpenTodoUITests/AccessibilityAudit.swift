import XCTest

/// What an accessibility audit does with the issues it finds.
enum AuditOutcome {
    /// Every issue of the app's own elements fails the test.
    case required
    /// Issues are written to the log and attached to the result, and the test passes. For a
    /// screen whose findings aren't all fixed or explained yet: the system's contrast and hit
    /// region checks also judge parts the app doesn't draw (the tab bar, glass, the
    /// toolbar), so a screen can have issues that are no defect of the app. Once a screen's
    /// findings are fixed, or accepted with their reason (``AcceptedAuditIssue``), its audit
    /// becomes ``required`` (F-21).
    ///
    /// With `OPENTODO_ACCESSIBILITY_AUDIT=strict` in the test runner's environment
    /// (`TEST_RUNNER_OPENTODO_ACCESSIBILITY_AUDIT=strict` in front of `xcodebuild`) these
    /// issues fail the test too. docs/workflow.md, "Accessibility audits".
    case reported

    static var isStrict: Bool {
        ProcessInfo.processInfo.environment["OPENTODO_ACCESSIBILITY_AUDIT"] == "strict"
    }
}

/// An audit issue that is no defect of the app, accepted with its reason (F-21). Narrow on
/// purpose: it names one audit type and where the element is, never a whole type, and an
/// issue without an element is never accepted. Accepted issues are attached to the audit's
/// activity and written to the log, so they stay visible. docs/workflow.md, "Accessibility
/// audits".
struct AcceptedAuditIssue: Sendable {
    enum Place: Sendable {
        /// The element reaches past the edge of the app's window.
        case pastTheWindowEdge
        /// The element lies inside an element with one of these identifiers.
        case inside([String])
    }

    let type: XCUIAccessibilityAuditType
    let place: Place
    let reason: String

    /// Accepted on every screen. The Mac's audit has no Dynamic Type check.
    static var everywhere: [AcceptedAuditIssue] {
        var accepted = [
            AcceptedAuditIssue(
                type: .contrast, place: .pastTheWindowEdge,
                reason: "The element reaches past the window's edge, under the system's scroll edge effect and the "
                    + "home indicator, and the audit measures its faded part; scrolled into view it has the "
                    + "list's colours")
        ]
        #if os(iOS)
        accepted.append(
            AcceptedAuditIssue(
                type: .dynamicType,
                place: .inside([
                    "quick-add-open", "accessory-undo-status", "quick-add-confirmation", "upcoming-week-strip",
                ]),
                reason: "Like the tab bar, the bottom accessory and the Upcoming week strip stop growing at the "
                    + "largest standard text size on purpose; at accessibility sizes a long press shows their "
                    + "buttons in the large content viewer (PhoneAccessory, QuickAddAccessoryButton, "
                    + "UpcomingWeekStrip)"))
        #endif
        return accepted
    }

    /// Missing geometry can never justify an exception.
    @MainActor
    fileprivate func matches(_ type: XCUIAccessibilityAuditType, reading: AuditReading) -> Bool {
        guard type == self.type, let frame = reading.element?.frame, !frame.isEmpty,
            let screen = reading.screen
        else { return false }
        switch place {
        case .pastTheWindowEdge:
            guard let window = screen.firstDescendant(where: { $0.elementType == .window })?.frame
            else { return false }
            return !window.isEmpty && !window.insetBy(dx: -1, dy: -1).contains(frame)
        case .inside(let identifiers):
            return screen.firstDescendant {
                identifiers.contains($0.identifier) && $0.frame.insetBy(dx: -1, dy: -1).contains(frame)
            } != nil
        }
    }
}

/// One reading per finding. Looking up the live element again for the keyboard, each
/// exception and the log repeats XCTest's retries if SwiftUI has replaced that element.
/// Never reuse geometry across findings: the system audit can change the layout.
@MainActor
private struct AuditReading {
    let element: (any XCUIElementSnapshot)?
    let screen: (any XCUIElementSnapshot)?

    init(_ issue: XCUIAccessibilityAuditIssue, in app: XCUIApplication) {
        element = try? issue.element?.snapshot()
        screen = element == nil ? nil : try? app.snapshot()
    }
}

extension XCUIElementSnapshot {
    @MainActor
    fileprivate func firstDescendant(where matches: (any XCUIElementSnapshot) -> Bool) -> (any XCUIElementSnapshot)? {
        for child in children {
            if matches(child) { return child }
            if let match = child.firstDescendant(where: matches) { return match }
        }
        return nil
    }
}

/// The language an audit launches the app in. The fixture data follows it
/// (`FixtureScenario`), so the rows have other identifiers.
enum AuditLanguage: String {
    case english = "en"
    case german = "de"

    /// The launch defaults; they replace the standard English ones
    /// (``AppLaunchArguments/standardDefaults``).
    var launchDefaults: KeyValuePairs<String, String> {
        switch self {
        case .english: ["AppleLanguages": "(en)", "AppleLocale": "en_US"]
        case .german: ["AppleLanguages": "(de)", "AppleLocale": "de_DE"]
        }
    }

    /// The row of a fixture task, for example `task-row-fixture-de-buy-milk`.
    func row(_ task: String) -> String { "task-row-fixture-\(rawValue)-\(task)" }
}

extension XCTestCase {
    /// Runs the system's accessibility audit for `types` on what `app` shows, as an activity
    /// named after the screen.
    ///
    /// Issues of the system keyboard are not the app's (issue #319): on some simulator
    /// clones the keyboard's QuickType suggestion cells (`TUIPredictionViewCell`) have no
    /// description while Quick Add shows the keyboard. Such an issue is attached to the
    /// activity and ignored, whatever the outcome. So is an accepted issue
    /// (``AcceptedAuditIssue/everywhere``, and the screen's own in `accepting`), with its
    /// reason, in the log as well.
    ///
    /// The app has to be in front before and after the audit (issue #413): an audit that
    /// loses the app (a crash, or the app leaving the foreground) fails as that, naming the
    /// screen and the app's state, and an audit that could not run attaches its error. Both
    /// fail the test with either outcome.
    @MainActor
    func audit(
        _ app: XCUIApplication, _ screen: String, for types: XCUIAccessibilityAuditType,
        outcome: AuditOutcome = .required, accepting: [AcceptedAuditIssue] = []
    ) throws {
        try XCTContext.runActivity(named: "Accessibility audit: \(screen)") { activity in
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is in front before the audit of \(screen) (state \(app.state.rawValue))")
            let exceptions = AcceptedAuditIssue.everywhere + accepting
            var reported: [String] = []
            do {
                try app.performAccessibilityAudit(for: types) { issue in
                    let reading = AuditReading(issue, in: app)
                    if Self.belongsToSystemKeyboard(issue, reading: reading) {
                        activity.attach(
                            Self.description(of: issue, reading: reading),
                            named: "Ignored: an issue of the system keyboard (issue #319)")
                        return true
                    }
                    if let accepted = exceptions.first(where: {
                        $0.matches(issue.auditType, reading: reading)
                    }) {
                        let description = Self.description(of: issue, reading: reading)
                        print("OpenTodoUITests: accepted in the audit of \(screen): \(accepted.reason)")
                        print("OpenTodoUITests:   \(description.replacingOccurrences(of: "\n", with: " | "))")
                        activity.attach(description, named: "Accepted: \(accepted.reason)")
                        return true
                    }
                    guard outcome == .reported, !AuditOutcome.isStrict else { return false }
                    reported.append(Self.description(of: issue, reading: reading))
                    return true
                }
            } catch {
                activity.attach(
                    "The audit of \(screen) could not run: \(error)\nApp state: \(app.state.rawValue)",
                    named: "Audit error: \(screen)")
                throw error
            }
            if !reported.isEmpty {
                // The log as well: the Mac's result bundle is deleted, its log is kept
                // (scripts/ci/mac-ui-tests.sh).
                print("OpenTodoUITests: accessibility audit of \(screen): \(reported.count) issue(s), not failing")
                for issue in reported {
                    print("OpenTodoUITests:   \(issue.replacingOccurrences(of: "\n", with: " | "))")
                }
                activity.attach(
                    reported.joined(separator: "\n\n"), named: "Reported: \(reported.count) issue(s) of \(screen)")
            }
            XCTAssertEqual(
                app.state, .runningForeground,
                "The app is still in front after the audit of \(screen) (state \(app.state.rawValue))")
        }
    }

    /// The issue and the element it is about, as text.
    @MainActor
    private static func description(of issue: XCUIAccessibilityAuditIssue, reading: AuditReading) -> String {
        var lines = [issue.compactDescription, issue.detailedDescription]
        if let element = reading.element {
            lines.append("\"\(element.label)\", identifier \"\(element.identifier)\", frame \(element.frame)")
        } else {
            lines.append("no element")
        }
        return lines.joined(separator: "\n")
    }

    /// Class names of the system keyboard's views as they appear in an audit issue's
    /// description (the QuickType bar's `TUIPredictionView…`, the keyboard's `UIKeyboard…`
    /// and `UIKB…`); no element of the app has such a name.
    private static var keyboardClassPrefixes: [String] { ["TUIPrediction", "UIKeyboard", "UIKB"] }

    /// `true` when `issue` is about an element of the system keyboard: its description
    /// names a keyboard class, or its element is a descendant of the keyboard (the same
    /// type at the same place).
    @MainActor
    private static func belongsToSystemKeyboard(_ issue: XCUIAccessibilityAuditIssue, reading: AuditReading) -> Bool {
        let described = issue.compactDescription + " " + issue.detailedDescription
        if keyboardClassPrefixes.contains(where: { described.contains($0) }) { return true }
        guard let element = reading.element, !element.frame.isEmpty,
            let keyboard = reading.screen?.firstDescendant(where: { $0.elementType == .keyboard })
        else { return false }
        return keyboard.firstDescendant {
            $0.elementType == element.elementType && $0.frame == element.frame
        } != nil
    }
}

extension XCTActivity {
    /// Attaches `text` and keeps it when the test passes.
    @MainActor
    fileprivate func attach(_ text: String, named name: String) {
        let note = XCTAttachment(string: text)
        note.name = name
        note.lifetime = .keepAlways
        add(note)
    }
}

#if os(iOS)
/// A list the shell opens from its tab bar, or from its sidebar in the wide layout.
enum AuditList: String {
    case inbox, upcoming, projects

    /// The tab's name.
    func tab(in language: AuditLanguage) -> String {
        switch (self, language) {
        case (.inbox, .english): "Inbox"
        case (.inbox, .german): "Eingang"
        case (.upcoming, .english): "Upcoming"
        case (.upcoming, .german): "Demnächst"
        case (.projects, .english): "Projects"
        case (.projects, .german): "Projekte"
        }
    }

    var sidebarRow: String { "wide-sidebar-\(rawValue)" }

    /// What shows once the list is on screen.
    func landmark(in language: AuditLanguage) -> String {
        switch self {
        case .inbox: language.row("buy-milk")
        case .upcoming: "upcoming-week-strip"
        case .projects: "projects-filters"  // Always visible at the top, even when later rows are offscreen.
        }
    }
}

extension XCTestCase {
    /// Launches the app in `language` and waits until Today, where every launch starts,
    /// shows its first fixture row: the shell is up and its lists have loaded.
    /// - Returns: The app, or `nil` (with a recorded failure) when Today never showed.
    @MainActor
    func launchForAudit(
        in language: AuditLanguage = .english, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIApplication? {
        let app = XCUIApplication.launchWithFixtures(defaults: language.launchDefaults)
        let isUp = waitUntil("Today shows its tasks after the launch", in: app, file: file, line: line) {
            auditElement(language.row("call-plumber"), in: app).exists
        }
        return isUp ? app : nil
    }

    /// Opens `list` through the shell on screen and waits for its content: taps its row of
    /// the regular-width layout, or else its tab. A tab is looked for in the tab bar first
    /// and then as any button with its name.
    /// - Returns: Whether the list shows; `false` comes with a recorded failure and the
    ///   screen attached.
    @MainActor
    func openForAudit(
        _ list: AuditList, in app: XCUIApplication, language: AuditLanguage = .english,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let name = list.tab(in: language)
        let tab = app.tabBars.buttons[name]
        let named = app.buttons[name].firstMatch
        let sidebar = auditElement(list.sidebarRow, in: app)
        guard
            waitUntil("The \(name) tab or the sidebar shows", in: app, file: file, line: line, {
                sidebar.exists || tab.exists || named.exists
            })
        else { return false }
        // The sidebar first: its rows can be buttons with a tab's name too.
        if sidebar.exists {
            sidebar.tap()
        } else {
            (tab.exists ? tab : named).tap()
        }
        return waitUntil("\(name) shows its content", in: app, file: file, line: line) {
            auditElement(list.landmark(in: language), in: app).exists
        }
    }

    /// Opens the detail of the Inbox's first fixture task.
    @MainActor
    func openTaskDetailForAudit(in app: XCUIApplication, language: AuditLanguage = .english) -> Bool {
        guard openForAudit(.inbox, in: app, language: language) else { return false }
        auditElement(language.row("buy-milk"), in: app).tap()
        return waitUntil("The task's detail opens", in: app) { auditElement("task-title-field", in: app).exists }
    }

    /// Opens Settings from the account button.
    @MainActor
    func openSettingsForAudit(in app: XCUIApplication) -> Bool {
        let account = app.buttons["account-button"].firstMatch
        guard waitUntil("The account button shows", in: app, { account.exists }) else { return false }
        account.tap()
        return waitUntil("Settings opens", in: app) { app.buttons["settings-close"].firstMatch.exists }
    }

    @MainActor
    func auditElement(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
