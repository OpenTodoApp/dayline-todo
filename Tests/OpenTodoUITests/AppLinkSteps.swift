import XCTest

/// The link of `PadAppLinkUITests` and `MacAppLinkUITests` (issue #120, docs/app-links.md).
/// No test presses Open, and the scheme is made up: even if the question went missing, no
/// installed app would take the address.
enum SampleAppLink {
    static let scheme = "exampledayline"
    static let address = "\(scheme)://open/items/one?source=notes&mode=read#part"
    /// Short, so that it stays on one line in the narrowest inspector.
    static let note = "[Example document](\(address))"
    static let task = "task-row-fixture-en-call-plumber"
}

extension XCTestCase {
    /// Presses the link the formatted `notes` start with. The notes are as wide as the detail
    /// and their text is short, so the middle of the notes can be beside the link.
    @MainActor
    func pressLeadingLink(of notes: XCUIElement, in app: XCUIApplication) {
        var previous: CGRect?
        waitUntil("The formatted notes are in place", in: app) {
            guard notes.exists else {
                previous = nil
                return false
            }
            let frame = notes.frame
            defer { previous = frame }
            return !frame.isEmpty && frame == previous
        }
        let link = notes.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .withOffset(CGVector(dx: 30, dy: 0))
        #if os(macOS)
        link.click()
        #else
        link.tap()
        #endif
    }
}
