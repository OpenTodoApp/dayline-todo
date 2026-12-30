import OpenTodoDesignSystem
import OpenTodoModel
import OpenTodoWatchBridge
import SwiftUI

/// System text input returns a draft. Only the confirmation page queues a command.
///
/// The dictated words are read for a date and a time on the Watch (issue #350,
/// ``WatchDictation``): "Call the plumber tomorrow at 3pm" is reviewed as "Call the
/// plumber" with "Tomorrow, 15:00" below it. The × on the date keeps every word as the
/// title, without a date.
///
/// The sheet closes only once the task is saved on the Watch. When it cannot be saved
/// (audit 3), the review page stays with the words, says so, and offers Try Again, an edit of
/// the words and Cancel. Nothing was queued or sent, and a retry is the same task.
///
/// A task for an encrypted account (issue #81) goes to the iPhone at once and is never kept on
/// the Watch: the sheet waits for the iPhone's answer, and stays with the words without one.
struct WatchCaptureView: View {
    /// Reads the dictated text: the title, and the date and time its words name.
    var read: @MainActor (String) -> WatchDictation = { WatchDictation(line: $0) }
    /// The account's day start, for "Today" and "Tomorrow" on the review page.
    var dayStartMinutes = 0
    /// The task is for no account: the Watch knows none yet, or the iPhone left the one open
    /// when the capture began. It waits on the Watch ("Not assigned yet").
    var isUnassigned = false
    /// For an encrypted account, in place of ``onAdd``: hands the task to the iPhone and waits
    /// until it is stored there, or says why not.
    var onSend: (@MainActor (WatchDictation) async -> WatchCaptureRefusal?)?
    /// Queues the task, or says why not. Then the page stays, with the words and the reason.
    let onAdd: @MainActor (WatchDictation) -> WatchCaptureRefusal?

    @Environment(\.dismiss) private var dismiss
    @State private var path: [WatchDictation] = []
    @State private var refusal: WatchCaptureRefusal?
    /// The last try to add the words under review could not be saved on the Watch.
    @State private var isNotSaved = false
    /// ``onSend`` waits for the iPhone.
    @State private var sending: Task<Void, Never>?

    var body: some View {
        NavigationStack(path: $path) {
            WatchCaptureEntry { text in
                review(text)
            }
            .navigationTitle(Text("New task"))
            .navigationDestination(for: WatchDictation.self) { dictation in
                WatchCaptureConfirmation(
                    dictation: dictation, dayStartMinutes: dayStartMinutes, isUnassigned: isUnassigned,
                    isNotSaved: isNotSaved, isSending: sending != nil,
                    add: { reviewed in add(reviewed) },
                    edit: { text in review(text) },
                    cancel: { dismiss() }
                )
                .navigationTitle(Text("Review task"))
                .alert(
                    Text("Task not added"),
                    isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } }),
                    presenting: refusal
                ) { _ in
                    Button("OK", role: .cancel) {}
                } message: { refusal in
                    Text(Self.reason(refusal))
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
        }
        .onDisappear { sending?.cancel() }
    }

    /// Shows typed or dictated words for review. New words have not been tried yet.
    private func review(_ text: String) {
        let dictation = read(text)
        guard TaskDraft(title: dictation.line).canSave else { return }
        isNotSaved = false
        path = [dictation]
    }

    /// Closes only for a task saved on the Watch. Not saved: the page stays with the words and
    /// offers Try Again, Edit and Cancel; no success, and nothing was sent (audit 3).
    private func add(_ reviewed: WatchDictation) {
        guard sending == nil else { return }
        guard let onSend else { return finish(onAdd(reviewed)) }
        sending = Task {
            let refusal = await onSend(reviewed)
            // Closed meanwhile: a sheet opened since must not close for this answer.
            guard !Task.isCancelled else { return }
            sending = nil
            finish(refusal)
        }
    }

    private func finish(_ result: WatchCaptureRefusal?) {
        switch result {
        case nil:
            dismiss()
        case .notSaved?:
            isNotSaved = true
        case let other?:
            refusal = other
        }
    }

    private static func reason(_ refusal: WatchCaptureRefusal) -> LocalizedStringResource {
        switch refusal {
        case .blank: "The title is empty."
        case .tooLong: "The text is too long for a title. Dictate a shorter one."
        case .signedOut: "Signed out on iPhone"
        case .notSaved: "Try again or edit this draft. Closing may lose it."
        case .notSent:
            LocalizedStringResource(
                "Your iPhone didn't confirm the task. Unlock this account in Dayline on your iPhone, keep it nearby and try again.",
                table: "WatchProtected")
        case .refused:
            LocalizedStringResource("Your iPhone can't add this task. Add it there.", table: "WatchProtected")
        }
    }
}

struct WatchCaptureEntry: View {
    let onSubmit: (String) -> Void

    var body: some View {
        TextFieldLink(prompt: Text("Task title")) {
            WatchButtonLabel("Task title", systemImage: "square.and.pencil")
        } onSubmit: { title in
            onSubmit(title)
        }
        .watchButtonBorder()
    }
}

struct WatchCaptureConfirmation: View {
    let dictation: WatchDictation
    var dayStartMinutes = 0
    var isUnassigned = false
    /// The last try to add these words could not be saved on the Watch (audit 3).
    var isNotSaved = false
    /// The iPhone is storing it (issue #81).
    var isSending = false
    /// Adds what is on the page: with the date, or with every word as the title.
    let add: (WatchDictation) -> Void
    /// Edited words, to review; offered after a failed save.
    var edit: (String) -> Void = { _ in }
    /// Closes capture; offered after a failed save, when nothing was saved or sent.
    var cancel: () -> Void = {}

    /// The user removed the recognised date: its words stay in the title.
    @State private var keepsWordsAsText = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isLuminanceReduced) private var isLuminanceReduced

    private var reviewed: WatchDictation {
        keepsWordsAsText ? dictation.keepingWordsAsText : dictation
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                WatchCaptureConfirmationContent(
                    title: reviewed.title, due: reviewed.due, dayStartMinutes: dayStartMinutes,
                    isUnassigned: isUnassigned, isSending: isSending,
                    recovery: isNotSaved ? WatchCaptureRecovery(line: dictation.line, edit: edit, cancel: cancel) : nil,
                    removeDate: isSending ? nil : { keepsWordsAsText = true },
                    add: { add(reviewed) })
            }
            .onChange(of: isNotSaved) { _, notSaved in
                // A long title can fill the screen, all the more at the accessibility sizes, and
                // Add works from there with the primary-action gesture: "Not saved" comes to the
                // top of the screen, Try Again under it (audit U5). The words stay on the page,
                // above it and in the edit field.
                guard notSaved else { return }
                withAnimation(reduceMotion || isLuminanceReduced ? nil : .default) {
                    proxy.scrollTo(WatchCaptureNotSavedNotice.scrollID, anchor: .top)
                }
            }
        }
    }
}

/// What the review page offers once the Watch could not save the task (audit 3): the words
/// stay, to try again, edit or cancel. Nothing promises them after the app stops.
struct WatchCaptureRecovery {
    /// Every word as reviewed, for the edit field.
    let line: String
    /// Edited words, to review.
    let edit: (String) -> Void
    /// Closes capture.
    let cancel: () -> Void
}

/// What the review page scrolls: the title, the date and time its words named (issue
/// #350), and Add to Inbox; after a failed save, why, with Try Again, Edit and Cancel
/// (audit 3). A view of its own because the Watch snapshot tests draw it with
/// `ImageRenderer`, which draws nothing for a `ScrollView`.
struct WatchCaptureConfirmationContent: View {
    let title: String
    /// The recognised due date; `nil` for none.
    var due: Due?
    var dayStartMinutes = 0
    /// There is no Inbox to name yet: the button only says that the task is saved.
    var isUnassigned = false
    /// The iPhone is storing it (issue #81): says so in place of the button.
    var isSending = false
    /// The last try could not be saved on the Watch: what the page offers instead.
    var recovery: WatchCaptureRecovery?
    /// The × on the date; `nil` for none.
    var removeDate: (() -> Void)?
    let add: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title)
                .watchKeepsWordsWhole(title)
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)
                // The dictated words: hidden in Always On (audit G-5).
                .privacySensitive()
            if let due {
                WatchCaptureDueRow(due: due, dayStartMinutes: dayStartMinutes, remove: removeDate)
            }
            if let recovery {
                WatchCaptureNotSavedNotice(retry: add)
                    .id(WatchCaptureNotSavedNotice.scrollID)
                WatchCaptureEditField(line: recovery.line, edit: recovery.edit)
                Button(role: .cancel, action: recovery.cancel) {
                    WatchButtonLabel("Cancel", systemImage: "xmark")
                }
                .watchButtonBorder()
            } else if isSending {
                HStack(spacing: 8) {
                    ProgressView()
                        .fixedSize()
                        .accessibilityHidden(true)
                    WatchText(LocalizedStringResource("Sending to your iPhone…", table: "WatchProtected"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                addButton
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var addButton: some View {
        Button(action: add) {
            Group {
                if isUnassigned {
                    WatchButtonLabel("Save on Watch", systemImage: "applewatch")
                } else {
                    WatchButtonLabel("Add to Inbox", systemImage: "tray.and.arrow.down")
                }
            }
            // On the accent fill (audit H-10): black where white is too faint.
            .onAccentLabel()
        }
        .buttonStyle(.borderedProminent)
        // At the accessibility sizes the label takes several lines (the symbol, then
        // "Zum Eingang / hinzufügen"), and a whole word on the last one runs into the
        // capsule's round corner and out of the button. A rounded rectangle keeps every
        // line inside (issue #371).
        .watchButtonBorder()
        .handGestureShortcut(.primaryAction)
    }
}

/// The Watch could not save the task (audit 3): nothing was queued or sent, and the words are
/// still on the page. VoiceOver also hears it at once (``WatchTodayModel/notSavedAnnouncement``).
/// Scrolled to the top of the review page when it appears (audit U5).
struct WatchCaptureNotSavedNotice: View {
    /// Its ID in the review page's scroll view.
    static let scrollID = "notSaved"

    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WatchLabel("Not saved", systemImage: "exclamationmark.triangle")
                .font(.headline)
            // Keep the action in reach even when the explanation takes a screen of its own.
            tryAgainButton
            WatchText("Try again or edit this draft. Closing may lose it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The same task again, under the same IDs; no other button is the primary action then.
    private var tryAgainButton: some View {
        Button(action: retry) {
            WatchButtonLabel("Try Again", systemImage: "arrow.clockwise")
                .onAccentLabel()
        }
        .buttonStyle(.borderedProminent)
        .watchButtonBorder()
        .handGestureShortcut(.primaryAction)
    }
}

/// The words of a task that could not be saved, to edit (audit 3): the system's text input
/// opens with them. Edited words are reviewed again, for their date and time; blank ones are
/// not taken.
struct WatchCaptureEditField: View {
    let line: String
    let edit: (String) -> Void

    /// Seeded once from `line`: other words are another review page, with a field of its own.
    @State private var text: String

    init(line: String, edit: @escaping (String) -> Void) {
        self.line = line
        self.edit = edit
        _text = State(initialValue: line)
    }

    var body: some View {
        TextField("Edit task", text: $text)
            // The dictated words: hidden in Always On (audit G-5).
            .privacySensitive()
            .onSubmit {
                if TaskDraft(title: text).canSave {
                    edit(text)
                } else {
                    text = line
                }
            }
    }
}

/// The date and time a dictated task gets, in the words the iPhone's rows use
/// (``DuePresentation``: "Tomorrow, 15:00"), with a × that keeps the words as text.
///
/// At the accessibility text sizes a date that does not fit on one line beside the symbol gets
/// the row's whole width: the calendar symbol and the × move above it, as the buttons' symbols
/// do (``WatchButtonLabel``). "Tomorrow, 3:00 PM" then breaks between its words on 40 mm
/// instead of hyphenating "Tomor-row" (audit G-20, step 6).
struct WatchCaptureDueRow: View {
    let due: Due
    var dayStartMinutes = 0
    let remove: (() -> Void)?

    /// The side of the ×'s tap area, the size of a standard watchOS control.
    private static let tapTarget: CGFloat = 44

    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.watchReferenceTime) private var referenceTime
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let presentation = DuePresentation(
            due: due, now: referenceTime ?? Date(), calendar: calendar, locale: locale,
            dayStartMinutes: dayStartMinutes)
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    // Fits only when the whole date fits on one line beside the symbol.
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        dateLabel(presentation, onOneLine: true)
                        Spacer(minLength: 0)
                        removeButton
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .center, spacing: 6) {
                            Image(systemName: "calendar")
                                .foregroundStyle(.tint)
                                .accessibilityHidden(true)
                            Spacer(minLength: 0)
                            removeButton
                        }
                        dateText(presentation)
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
                            // VoiceOver reads the date before the ×, as beside the symbol.
                            .accessibilitySortPriority(1)
                    }
                    .accessibilityElement(children: .contain)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    dateLabel(presentation, onOneLine: false)
                    Spacer(minLength: 0)
                    removeButton
                }
                // With the page's spacing, keeps the ×'s tap area off the button below.
                .frame(minHeight: 24)
            }
        }
        .font(.subheadline)
    }

    private func dateText(_ presentation: DuePresentation) -> some View {
        Text(verbatim: presentation.displayText)
            .watchKeepsWordsWhole(presentation.displayText)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The calendar symbol and the date beside it. `onOneLine`: a plain text, whose ideal
    /// width is the whole line's, for the layout that fits only when all of it does (the text
    /// that keeps its words whole is only as wide as its widest word).
    private func dateLabel(_ presentation: DuePresentation, onOneLine: Bool) -> some View {
        Label {
            if onOneLine {
                Text(verbatim: presentation.displayText)
                    .lineLimit(1)
            } else {
                dateText(presentation)
            }
        } icon: {
            Image(systemName: "calendar")
        }
        .foregroundStyle(.tint)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: presentation.accessibilityLabel))
    }

    /// Draws the × at its own size, so the date keeps its width, and takes taps on 44 × 44 pt
    /// around it. The area grows towards the date: past the × there is only the screen's edge.
    @ViewBuilder
    private var removeButton: some View {
        if let remove {
            removeSymbol
                .hidden()
                .overlay(alignment: .trailing) {
                    Button(action: remove) {
                        removeSymbol
                            .frame(minWidth: Self.tapTarget, minHeight: Self.tapTarget, alignment: .trailing)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Remove date"))
                    .accessibilityHint(Text("Its words stay in the title"))
                }
        }
    }

    private var removeSymbol: some View {
        Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
    }
}

#Preview {
    WatchCaptureView(read: { WatchDictation($0, now: Date(), calendar: .current) }, onAdd: { _ in nil })
}

#Preview("Not saved") {
    ScrollView {
        WatchCaptureConfirmationContent(
            title: "Buy stamps",
            recovery: WatchCaptureRecovery(line: "Buy stamps", edit: { _ in }, cancel: {}),
            add: {})
    }
}
