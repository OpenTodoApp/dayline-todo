// Apple platforms only: the package's Mac tests compile this file too (ShareModelTests), and
// Linux has no share sheet.
#if os(iOS) || os(macOS)
import Foundation
import Observation
import OpenTodoExtensionBridge
import OpenTodoModel
import UniformTypeIdentifiers

/// The Share extension's state ("Save as task", WP-51): reads what the share sheet hands
/// over, offers it as an Inbox task to confirm, and queues it in the App Group folder for the
/// app (``SharedContainer/queueSharedTask(_:at:shownFor:taskID:commandID:)``). The app stores it in the
/// account's Inbox and sends it, like a widget completion; the extension holds no
/// credentials, uses no network and opens no database.
///
/// What becomes the title and the notes is ``SharedTaskDraft`` (tested on Linux). A draft too
/// long to sync, as shared or as edited, stays whole on screen and cannot be saved until it is
/// shortened, on purpose or by editing; it can always be copied (audit 7).
@Observable
@MainActor
final class ShareModel {
    enum Phase: Hashable {
        case loading
        /// The draft is shown for the user to confirm.
        case editing
        /// No account is signed in on this device: nothing can be saved.
        case signedOut
        /// The app's state is of another build: open the app once.
        case openAppFirst
        /// The signed-in account's content stays in the app (issue #81): nothing shared may be
        /// written to the shared folder. The draft is on screen to copy into the app.
        case appOnly
        /// Neither text nor a web address was shared.
        case nothingToSave
        /// Save found another account signed in than the one the sheet opened for, or none:
        /// nothing was queued, and the draft stays on screen to copy (audit G-13).
        case accountChanged
    }

    private(set) var phase: Phase = .loading
    var title = ""
    var notes = ""
    /// The last save could not be written into the App Group folder.
    private(set) var saveFailed = false
    /// The task is queued and the sheet is closing. It stays on screen and takes taps for a
    /// moment, so from here on neither Save nor Cancel does anything.
    private(set) var isSaved = false

    private let context: NSExtensionContext?
    private let container: SharedContainer?
    /// The account the sheet opened for (``load()``); the task is queued only for it.
    @ObservationIgnored private var destination: SharedAccount?
    /// The web addresses that were shared: Shorten to Fit keeps them in the notes.
    @ObservationIgnored private var addresses: [URL] = []
    /// One sheet saves one task: every attempt uses the same IDs, so a retry replaces what a
    /// failed attempt may have left in the queue instead of adding a second task.
    private let taskID = TaskID.generate()
    private let commandID = CommandID.generate()

    init(context: NSExtensionContext?, container: SharedContainer? = AppGroup.container) {
        self.context = context
        self.container = container
    }

    /// The draft as the user edited it.
    var draft: SharedTaskDraft {
        SharedTaskDraft(title: title, notes: notes, addresses: addresses)
    }

    /// The fields too long to sync as they read now, title first: what was shared, then every
    /// edit. Save stays off while there are any.
    var fieldsTooLong: [TaskTextField] {
        draft.fieldsTooLongToSync
    }

    /// The draft can be shortened to fit: it is being edited and is too long.
    var canShorten: Bool {
        phase == .editing && !isSaved && !fieldsTooLong.isEmpty
    }

    /// The title and the notes as one text, for Copy once nothing can be saved.
    var draftText: String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? title : title + "\n\n" + notes
    }

    var canSave: Bool {
        phase == .editing && !isSaved && draft.canSave
    }

    /// Checks the account first (a signed-out device says so at once), then reads the items.
    func load() async {
        guard phase == .loading else { return }
        let shown: Phase
        // A build without the App Group (unsigned) cannot reach the app: as signed out.
        switch container?.shareDestination() ?? .signedOut {
        case .signedOut:
            phase = .signedOut
            return
        case .openAppFirst:
            phase = .openAppFirst
            return
        case .appOnly:
            shown = .appOnly
        case let .inbox(account):
            // The sheet is for this account: a save after another one signed in queues
            // nothing (issue #60).
            destination = account
            shown = .editing
        }
        let items = await Self.read(context?.inputItems ?? [])
        guard let draft = SharedTaskDraft(items: items) else {
            phase = .nothingToSave
            return
        }
        title = draft.title
        notes = draft.notes ?? ""
        addresses = draft.addresses
        phase = shown
    }

    /// The draft was copied. Where only the app can make the task of it, it opens with Quick
    /// Add when the user opens it within a minute (``SharedOpenRequest``), once its account is
    /// unlocked. The request names neither the text nor an account; without it the user opens
    /// Quick Add.
    func draftCopied() {
        guard phase == .appOnly else { return }
        try? container?.requestOpen(.quickAdd, at: Date())
    }

    /// Shortens each text that is too long to sync so it fits (``SharedTaskDraft/shortenedToFit()``),
    /// when the user chooses to. The result stays on screen to check and edit before Save.
    func shortenToFit() {
        guard canShorten else { return }
        let shortened = draft.shortenedToFit()
        title = shortened.title
        notes = shortened.notes ?? ""
    }

    /// Queues the task and closes the share sheet; tells a running app to take it in at once.
    /// Only the first successful save counts; after a failed one Save works again.
    func save() {
        guard canSave, let container else { return }
        saveFailed = false
        do {
            switch try container.queueSharedTask(
                draft, at: Date(), shownFor: destination, taskID: taskID, commandID: commandID)
            {
            case .queued:
                isSaved = true
                AppGroup.notifyApp()
                context?.completeRequest(returningItems: nil, completionHandler: nil)
            // The account the sheet opened for signed out, or another one signed in: the task
            // goes to nobody's Inbox, and what was typed stays on screen to copy.
            case .notSignedIn, .accountChanged:
                phase = .accountChanged
            case .openAppFirst:
                phase = .openAppFirst
            // The app withheld the account's content while the sheet was open.
            case .appOnly:
                phase = .appOnly
            // Save is off for these, so only a draft changed in between gets here: it stays on
            // screen, saying why.
            case .titleMissing, .tooLong:
                break
            }
        } catch {
            saveFailed = true
        }
    }

    func cancel() {
        guard !isSaved else { return }
        context?.cancelRequest(withError: CocoaError(.userCancelled))
    }

    // MARK: - Reading the share sheet's items

    /// The texts, web addresses and title of the share sheet's items. An item's content text
    /// comes first (Safari puts the page title there), then its attachments in order.
    private static func read(_ inputItems: [Any]) async -> SharedItems {
        var items = SharedItems()
        for case let item as NSExtensionItem in inputItems {
            if items.title == nil, let title = item.attributedTitle?.string, !title.isEmpty {
                items.title = title
            }
            if let text = item.attributedContentText?.string, !text.isEmpty {
                items.texts.append(text)
            }
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let url = await loadURL(provider) { items.urls.append(url) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let text = await loadText(provider) { items.texts.append(text) }
                }
            }
        }
        return items
    }

    // The completion handlers are `@Sendable`: the item provider calls them on a queue of its
    // own, and a handler made on the main actor would be checked to run there.
    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        guard provider.canLoadObject(ofClass: URL.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { @Sendable url, _ in
                continuation.resume(returning: url)
            }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        guard provider.canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { @Sendable text, _ in
                continuation.resume(returning: text)
            }
        }
    }
}
#endif
