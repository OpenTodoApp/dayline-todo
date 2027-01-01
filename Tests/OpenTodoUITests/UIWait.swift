import XCTest

/// Waiting for the app to show something after a launch or a tap (issue #302).
///
/// On Xcode Cloud, three Quick Add tests in a row failed because Quick Add's title field
/// wasn't there 5 s after the tap on Add task (`waitForExistence(timeout: 5)`), and the
/// next tests of the class passed again: a stretch in which the simulator was starved,
/// like the 8 s stalls seen on the CI Mac (issue #232). A wait of 5 s there is a fixed
/// time, not the condition, and its failure said only "XCTAssertTrue failed", so a slow
/// sheet and a lost tap looked the same.
///
/// ``XCTestCase/waitUntil(_:in:timeout:file:line:_:)`` checks the condition itself, four
/// times a second, for up to ``UIWait/timeout``. When it gives up it fails with what it
/// waited for and attaches a screenshot and the app's element tree, so the failure shows
/// what was on screen instead.
enum UIWait {
    /// How long the app may take to show the result of a launch or a tap: past the 8 s
    /// stalls seen on CI runners, like ``TextValue/timeout``.
    static let timeout: TimeInterval = 15

    /// The pause between two checks.
    static let interval: TimeInterval = 0.25
}

extension XCUIElement {
    /// XCTest's first existence poll comes about a second after the call, even
    /// when the preceding launch or tap already waited for the app to idle.
    /// Check once now and spend only the remaining budget on delayed controls.
    /// Use for positive checks only, never to prove absence or stable geometry.
    @MainActor
    func waitForPresence(timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        if exists { return true }
        let remaining = deadline - ProcessInfo.processInfo.systemUptime
        return remaining > 0 && waitForExistence(timeout: remaining)
    }
}

extension XCTestCase {
    /// Waits until `condition` holds; otherwise fails the test with `what`, attaching a
    /// screenshot and `app`'s element tree.
    /// - Returns: Whether the condition held.
    @MainActor
    @discardableResult
    func waitUntil(
        _ what: @autoclosure () -> String,
        in app: XCUIApplication,
        timeout: TimeInterval = UIWait.timeout,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) -> Bool {
        let start = ProcessInfo.processInfo.systemUptime
        var attempts = 1
        while !condition() {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard elapsed < timeout else {
                // The attachments belong to the failure itself: CI exports only those
                // (scripts/ci/failure-report.sh), and one added to the test is left out.
                let attachments = screenAttachments(of: app)
                let timing = "\(attempts) checks in \(Int(elapsed)) s, budget \(Int(timeout)) s"
                let location = XCTSourceCodeLocation(filePath: "\(file)", lineNumber: Int(line))
                record(
                    XCTIssue(
                        type: .assertionFailure, compactDescription: "failed - \(what()): \(timing)",
                        sourceCodeContext: XCTSourceCodeContext(location: location), attachments: attachments))
                return false
            }
            attempts += 1
            RunLoop.current.run(until: Date().addingTimeInterval(UIWait.interval))
        }
        return true
    }

    /// During a push or sheet animation an enabled control can already report itself
    /// hittable at an intermediate position. Read enabled state and geometry together.
    /// Hit-test only after two matching frames, since each live query crosses into the app.
    @MainActor
    func waitForStableControl(
        _ control: XCUIElement, _ description: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        var previous: CGRect?
        return waitUntil(description, in: app, file: file, line: line) {
            guard let state = try? control.snapshot(), state.isEnabled, !state.frame.isEmpty else {
                previous = nil
                return false
            }
            defer { previous = state.frame }
            return state.frame == previous && control.isHittable
        }
    }

    /// Attaches what `app` shows to the test (``screenAttachments(of:)``).
    @MainActor
    func attachScreen(of app: XCUIApplication) {
        for attachment in screenAttachments(of: app) { add(attachment) }
    }

    /// What `app` shows: a screenshot and its element tree. On the Mac only the element tree:
    /// a screenshot there is cut from the real desktop and can show other apps' windows
    /// (docs/workflow.md, "macOS UI tests").
    @MainActor
    private func screenAttachments(of app: XCUIApplication) -> [XCTAttachment] {
        var attachments: [XCTAttachment] = []
        #if !os(macOS)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Screen when the wait gave up"
        screenshot.lifetime = .keepAlways
        attachments.append(screenshot)
        #endif
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Element tree when the wait gave up"
        tree.lifetime = .keepAlways
        attachments.append(tree)
        return attachments
    }
}

#if os(iOS)
extension XCTestCase {
    /// On iPad the sidebar is usually there at launch. Only a compact
    /// portrait layout needs the rotation and a second check.
    @MainActor
    func requireWideSidebar(_ row: XCUIElement) throws {
        if row.waitForPresence(timeout: 3) { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        guard row.waitForPresence(timeout: 5) else {
            throw XCTSkip("The regular-width layout is not on screen (compact width)")
        }
    }

    /// One accessibility tree per attempt. A failed read must never count as a
    /// missing element. Callers checking absence also require a visible screen marker.
    @MainActor
    func waitForScreen(
        _ description: String, in app: XCUIApplication, timeout: TimeInterval = UIWait.timeout,
        file: StaticString = #filePath, line: UInt = #line,
        matching condition: ([String: any XCUIElementSnapshot]) -> Bool
    ) {
        var lastRead = "No snapshot"
        waitUntil("\(description). \(lastRead)", in: app, timeout: timeout, file: file, line: line) {
            do {
                var pending: [any XCUIElementSnapshot] = [try app.snapshot()]
                var elements: [String: any XCUIElementSnapshot] = [:]
                while let node = pending.popLast() {
                    if !node.identifier.isEmpty, elements[node.identifier] == nil {
                        elements[node.identifier] = node
                    }
                    pending.append(contentsOf: node.children.reversed())
                }
                lastRead = "Read \(elements.count) identifiers"
                return condition(elements)
            } catch {
                lastRead = error.localizedDescription
                return false
            }
        }
    }

    /// Types a keyboard shortcut once the app's key commands are known to the system.
    ///
    /// XCUITest plugs in a virtual hardware keyboard for each `typeKey` and unplugs it
    /// afterwards. An app tells the system its key commands only when a keyboard appears,
    /// and XCUITest sends the key about 3 ms later. Whoever registered ⌘Z by then gets it:
    /// in a passing run the app registered 1 ms before the key, in a failed one 7 ms after
    /// it, and SpringBoard, which has a ⌘Z of its own, took the key. Shift alone does
    /// nothing in the app, but plugs the keyboard in; the registration outlasts it. The
    /// shortcut itself is typed exactly once.
    @MainActor
    func typeShortcut(_ key: String, modifierFlags: XCUIElement.KeyModifierFlags, in app: XCUIApplication) {
        app.typeKey(.shift, modifierFlags: [])
        app.typeKey(key, modifierFlags: modifierFlags)
    }

    /// Taps Add task in the bottom accessory once it can be tapped, and returns Quick Add's
    /// title field once the sheet shows it (issue #302). Each step waits for its condition
    /// (``waitUntil(_:in:timeout:file:line:_:)``); a failure says whether Add task never
    /// became tappable or the sheet never showed, with the screen attached.
    @MainActor
    @discardableResult
    func tapAddTask(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let add = app.buttons["quick-add-open"].firstMatch
        let title = app.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        guard waitUntil("Add task can be tapped", in: app, file: file, line: line, { add.exists && add.isHittable })
        else { return title }
        add.tap()
        waitUntil("Quick Add opens: its title field shows after the tap on Add task", in: app, file: file, line: line) {
            title.exists
        }
        return title
    }
}
#endif
