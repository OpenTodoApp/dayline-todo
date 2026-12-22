#if os(macOS)
import AppKit
import OpenTodoExtensionBridge
import OpenTodoFeatures

/// The Mac's Services menu (audit F-20), both ways:
///
/// - **Sending:** with tasks selected in the key window's list, the app menu's Services, and
///   the Services items of the list's context, offer what works on text ("New Note With
///   Selection", "Look Up", a web search): the selected tasks' titles and notes
///   (``TaskPrintout/servicesText(_:locale:)``). AppKit asks the responder chain which object
///   can send text (`validRequestor(forSendType:returnType:)`); a text field with the
///   insertion point answers for its own text first, and the app's delegate answers for the
///   tasks (``MacAppDelegate``). The window says which tasks those are while it is the active
///   window (``MacWindowCommands/servicesText()``).
/// - **Receiving:** "New Task in Dayline", in other apps' Services menus for selected text
///   (`NSServices` in `Config/OpenTodo-Info.plist`, its title in `ServicesMenu.xcstrings`),
///   opens Quick Entry over that app, as the Share extension's "Save as Task" on iPhone and
///   iPad: the first line is the title, and the rest of the text, line breaks included, goes
///   into the task's notes (``ServiceTaskDraft``). Quick Entry says so under the title and
///   offers to leave the notes out; the task is checked before it is added, as everything
///   Quick Add captures.
@MainActor
final class MacServices: NSObject, NSServicesMenuRequestor {
    static let shared = MacServices()

    /// The commands of the window that appears active: its selection is what Services sends.
    private weak var activeWindow: MacWindowCommands?

    /// Whether the selection may leave the app now (issue #81, ``MacContentExport``): read at
    /// every request, so a restricted session never sends titles or notes to another app.
    var allowsExport: @MainActor () -> Bool = { MacContentExport.isAllowed }

    /// Registers the text the app can send and the provider of New Task in Dayline. At launch.
    func start() {
        NSApp.registerServicesMenuSendTypes([.string], returnTypes: [])
        NSApp.servicesProvider = MacServiceProvider.shared
    }

    /// A window started or stopped appearing active (key or main): only the active one's
    /// selection is offered.
    func window(_ commands: MacWindowCommands, appearsActive: Bool) {
        if appearsActive {
            activeWindow = commands
        } else if activeWindow === commands {
            activeWindow = nil
        }
    }

    /// The requestor for `sendType`: this object while the active window has selected tasks
    /// and nothing is to come back. `nil` lets AppKit dim the text services, also while the
    /// session keeps the content in the windows (issue #81).
    func requestor(sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        guard returnType == nil, sendType == .string, exportableText() != nil else { return nil }
        return self
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard types.contains(.string), let text = exportableText() else { return false }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }

    /// The active window's selection as text, if there is any and it may leave the app.
    private func exportableText() -> String? {
        guard allowsExport(), let text = activeWindow?.servicesText(), !text.isEmpty else { return nil }
        return text
    }
}

/// The object `NSServices` names: "New Task in Dayline" (`NSMessage` newTask).
@MainActor
final class MacServiceProvider: NSObject {
    static let shared = MacServiceProvider { title, notes in
        QuickEntryController.shared.show(from: .service, title: title, notes: notes)
    }

    /// Shows Quick Entry with a title and, when the text had more than its first line, notes.
    private let openQuickEntry: @MainActor (_ title: String, _ notes: QuickAddNotes?) -> Void

    init(openQuickEntry: @escaping @MainActor (_ title: String, _ notes: QuickAddNotes?) -> Void) {
        self.openQuickEntry = openQuickEntry
    }

    /// Opens Quick Entry with the sent text's first line as the title and the rest attached
    /// as the task's notes (``ServiceTaskDraft``); blank text opens nothing and says so.
    @objc func newTask(
        _ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let text = pboard.string(forType: .string), let draft = ServiceTaskDraft(text: text) else {
            error.pointee = String(localized: "There is no text to make a task of.", table: "Mac") as NSString
            return
        }
        openQuickEntry(draft.title, draft.notes.map { QuickAddNotes($0, wasShortened: draft.notesWereShortened) })
    }
}

extension MacAppDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MacServices.shared.start()
        #if DEBUG
        // Model a Services launch after an interrupted save. Never read the user's clipboard.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--quick-add-recovery-service"),
            arguments.contains("--quick-add-recovery=reopen"), QuickAddRecoveryFixture.repository != nil
        {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.setString("about the boiler", forType: .string)
            var error: NSString = ""
            MacServiceProvider.shared.newTask(board, userData: nil, error: &error)
            precondition(error.length == 0)
        }
        #endif
    }

    /// AppKit asks the app's delegate last, after the responder chain: so a text field with
    /// the insertion point sends its own text, and the list's selected tasks go otherwise.
    @objc func validRequestor(
        forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?
    ) -> Any? {
        MacServices.shared.requestor(sendType: sendType, returnType: returnType)
    }
}
#endif
