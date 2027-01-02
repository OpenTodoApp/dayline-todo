#if os(macOS)
import AppKit
import SwiftUI

/// The keyboard's way to the list a window shows next, as after View › Projects: one per window.
///
/// The list that closes takes the keyboard with it, and SwiftUI counts it as focused until then,
/// for up to a few hundred milliseconds. Every list is ``MacFocus/list``, so asking for the next
/// one before that changes nothing. Asking before the next one is there is forgotten without a
/// word. Either way the keyboard ends up nowhere. So the window's request stays open until a list
/// really has the keyboard, and asks again until then.
///
/// The user going anywhere else ends the request at once: the keyboard is never taken from where
/// the user put it. SwiftUI moves the focus only with its next update, so an ask it hasn't acted on
/// yet is taken back.
@MainActor
final class MacListHandover {
    /// How long the lists may take to change places once the next one can be asked for. Later,
    /// the keyboard left the list for another reason, or the page has no list.
    static let patience: Duration = .seconds(5)

    /// How long the list can lose the keyboard once more after it got it, while it appears.
    static let settling: Duration = .seconds(1)

    /// Names one request for as long as it is open.
    struct Request: Equatable {
        fileprivate let id: Int
    }

    private enum Stage: Equatable {
        case idle
        /// The list hasn't loaded, or something is in front of it.
        case waiting
        /// The list is being asked for.
        case asking(until: ContinuousClock.Instant)
    }

    /// A sheet or popover in front of the list.
    private enum Cover {
        case none
        case inFront
        /// It closed, not with a click: until a list has the keyboard, it is where the sheet or
        /// popover left it. AppKit can give it to the search field then.
        case closed
    }

    /// Where the window is (``HostWindowReader``).
    let host: HostWindow
    private let responder: @MainActor () -> NSResponder?
    private let now: @MainActor () -> ContinuousClock.Instant
    private let event: @MainActor () -> TimeInterval?
    private var stage = Stage.idle
    private var cover = Cover.none
    /// The search field got the keyboard with a sheet or popover in front.
    private var searchTookKeyboard = false
    /// Counts the requests: what one of them put off does nothing once it has ended.
    private var count = 0
    /// What had the keyboard when the list was requested.
    private weak var origin: NSResponder?
    private var asking: Task<Void, Never>?
    /// Takes back the ask SwiftUI hasn't acted on yet.
    private var withdraw: (() -> Void)?
    /// A field clicked while SwiftUI was applying a list request. Only the same event
    /// may restore it, and only if that pending request actually moved focus to a list.
    private weak var clickedField: NSTextField?
    private var clickEvent: TimeInterval?
    private var clickedAt = ContinuousClock.now
    private weak var watched: NSWindow?
    private var watch: NSKeyValueObservation?

    /// - Parameters:
    ///   - responder: What has the keyboard; by default, in the window of ``host``.
    ///   - now: The time a click in a field is measured with (``restoreClickIfOvertaken(_:)``).
    ///   - event: The timestamp of the event the app handles, which tells that click from a later one.
    init(
        responder: (@MainActor () -> NSResponder?)? = nil,
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now },
        event: @escaping @MainActor () -> TimeInterval? = { NSApp.currentEvent?.timestamp }
    ) {
        let host = HostWindow()
        self.host = host
        self.responder = responder ?? { Self.responder(in: host.window) }
        self.now = now
        self.event = event
    }

    /// The request under way.
    var request: Request? { stage == .idle ? nil : Request(id: count) }

    /// Return can arrive in a table before SwiftUI reports its focus. A named destination
    /// elsewhere (including the sidebar, also a table) or a field editor takes precedence.
    func isInList(_ focus: MacFocus?) -> Bool {
        guard focus == nil || focus == .list else { return false }
        if let view = responder() as? NSView { return view is NSTableView }
        return focus == .list
    }

    /// The window wants the keyboard in its list, in place of anything it wanted before.
    func begin() {
        clickedField = nil
        withdraw = nil
        asking?.cancel()
        count += 1
        stage = .waiting
        origin = responder()
        watchWindow()
    }

    /// The user went on, such as to the search field, or the window shows something else.
    func end() {
        let withdraw = withdraw
        close()
        withdraw?()
    }

    private func close() {
        asking?.cancel()
        asking = nil
        withdraw = nil
        stage = .idle
        origin = nil
        if cover == .closed { cover = .none }
    }

    /// SwiftUI can still report the outgoing list as focused when its table has gone.
    /// Writing .list then does nothing. Withdrawing that no-op would clear a later click.
    func ask(
        _ request: Request?, focus: FocusState<MacFocus?>.Binding, isLoaded: @escaping () -> Bool = { true }
    ) {
        ask(request, isLoaded: isLoaded) {
            guard focus.wrappedValue != .list else { return false }
            focus.wrappedValue = .list
            return true
        } unfocusList: {
            // The pending write may not yet be readable through the binding. Supersede
            // it even in that interval, unless another destination already has focus.
            if focus.wrappedValue == nil || focus.wrappedValue == .list { focus.wrappedValue = nil }
        }
    }

    /// Asks for the list with `focusList` until it has the keyboard, for as long as `request` is
    /// open; nothing without one. `unfocusList` takes that back.
    ///
    /// - Parameter isLoaded: The list has its rows. While it hasn't, or while something is in
    ///   front of it (``setCovered(_:byPointer:)``), the request waits for the next call.
    func ask(
        _ request: Request?, isLoaded: @escaping () -> Bool, focusList: @escaping () -> Bool,
        unfocusList: @escaping () -> Void
    ) {
        guard let request, request == self.request else { return }
        asking?.cancel()
        asking = Task { [weak self] in
            // Not in the update that takes the focus away: that one would win.
            await Task.yield()
            var pause = Duration.milliseconds(50)
            while !Task.isCancelled, let self, self.asks(request, isLoaded: isLoaded()) {
                if focusList() { self.withdraw = unfocusList }
                try? await Task.sleep(for: pause)
                pause = min(pause * 2, .milliseconds(400))
            }
        }
    }

    /// Whether to ask for the list now. A request the user has overtaken ends here, and one that
    /// took too long; one whose list isn't there to be asked for goes on waiting.
    func asks(_ request: Request, isLoaded: Bool, at now: ContinuousClock.Instant = .now) -> Bool {
        guard request == self.request else { return false }
        if case let .asking(deadline) = stage, now >= deadline {
            close()
            return false
        }
        guard cover != .inFront else {
            stage = .waiting
            return false
        }
        if let view = responder() as? NSView, view !== origin {
            if view is NSTableView {
                // A list has the keyboard: the next one, or the sidebar, of which SwiftUI tells
                // later (``focusChanged(to:)``).
                if case let .asking(deadline) = stage { stage = .asking(until: min(deadline, now + Self.settling)) }
                cover = .none
                return false
            }
            // The user went to a field or button SwiftUI's focus has no name for, such as a comment.
            guard cover == .closed else {
                end()
                return false
            }
        }
        guard isLoaded else {
            stage = .waiting
            return false
        }
        if stage == .waiting { stage = .asking(until: now + Self.patience) }
        return true
    }

    /// The keyboard went to `place`, as SwiftUI knows it. Returns the request that asks for the
    /// list again at once: the closed one has let go only now.
    func focusChanged(to place: MacFocus?) -> Request? {
        guard let place else { return stage == .waiting ? nil : request }
        if let field = clickedField {
            clickedField = nil
            if place == .list { restoreClickIfOvertaken(field) }
        }
        withdraw = nil
        // The user went to the sidebar or the inspector.
        if place != .list { end() }
        return nil
    }

    /// The keyboard went to another view, before SwiftUI tells. In a text field or on a button, the
    /// user went there; which list has it, only SwiftUI knows.
    func responderChanged() {
        guard stage != .idle, cover == .none, let view = responder() as? NSView, view !== origin,
            !(view is NSTableView)
        else { return }
        if withdraw != nil, let field = view as? NSTextField, field.isEditable {
            clickedField = field
            clickEvent = event()
            clickedAt = now()
        }
        end()
    }

    private func restoreClickIfOvertaken(_ field: NSTextField) {
        guard let table = responder() as? NSTableView else { return }
        Task { [weak self, weak table, weak field, count] in
            guard let self, self.count == count, self.cover == .none, self.stage == .idle,
                self.clickEvent == self.event(),
                self.clickedAt.duration(to: self.now()) < .milliseconds(300),
                let field, let window = field.window, window.isKeyWindow, window.attachedSheet == nil,
                let table, window.firstResponder === table, table.window === window,
                field.isEnabled, !field.isHiddenOrHasHiddenAncestor
            else { return }
            window.makeFirstResponder(field)
        }
    }

    private func watchWindow() {
        guard let window = host.window, window !== watched else { return }
        watched = window
        watch = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.responderChanged() }
        }
    }

    /// The search field got the keyboard: the user went there, unless a sheet or popover that
    /// closes left it there.
    func searchFieldFocused() {
        switch cover {
        case .none: end()
        case .inFront: searchTookKeyboard = true
        case .closed: break
        }
    }

    /// A sheet or popover is in front of the list, or closed. A request goes on after that.
    ///
    /// - Parameter byPointer: It closed with a click, which may have gone to the search field.
    func setCovered(_ isCovered: Bool, byPointer: Bool) {
        let clickedSearch = byPointer && searchTookKeyboard
        searchTookKeyboard = false
        cover = isCovered ? .inFront : byPointer ? .none : .closed
        guard !isCovered else { return }
        if clickedSearch || stage == .idle { end() } else { origin = responder() }
    }

    /// What has the keyboard in `window`. A window's text fields share one editor, so the field
    /// stands for it.
    static func responder(in window: NSWindow?) -> NSResponder? {
        let responder = window?.firstResponder
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            return field
        }
        return responder
    }
}
#endif
