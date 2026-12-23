import Accessibility
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#else
import AppKit
#endif

/// "Save as Task" in the share sheet (WP-51; docs/design.md, "Capture"): the title and the
/// notes made from what was shared, both editable, the Inbox as the destination, and Save.
/// The system's share-extension look: a navigation bar with Cancel and Save on iPhone, a
/// small sheet with the buttons at the bottom on the Mac. Glass only where the system puts it
/// (the bar and its buttons); the form sits on the system's grouped background.
///
/// Signed out, it says so and offers only Cancel: nothing is queued for nobody. When the
/// account changed while the sheet was open, Save queued nothing, and the draft stays with
/// Copy Text, so nothing typed is lost (audit G-13). A draft too long to sync stays whole, says
/// which text is too long and offers Shorten to Fit and Copy Text; Save stays off (audit 7).
/// For an encrypted account (issue #81) the footer says that the task is encrypted and when it
/// is added, and a save that failed offers Copy Text too. While the app can't be saved to from
/// here at all there is no Save: the draft is there to copy into a new task in the app.
/// With several accounts the Inbox is picked here (issue #60), starting with the user's default.
struct ShareView: View {
    @Bindable var model: ShareModel

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
                .navigationTitle(Text("Save as Task", tableName: "Share"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) {
                            model.cancel()
                        } label: {
                            Text("Cancel", tableName: "Share")
                        }
                    }
                    if model.phase == .editing {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                model.save()
                            } label: {
                                Text("Save", tableName: "Share")
                            }
                            .disabled(!model.canSave)
                        }
                    }
                }
        }
        #else
        VStack(alignment: .leading, spacing: 0) {
            Text("Save as Task", tableName: "Share")
                .font(.headline)
                .padding([.horizontal, .top])
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Spacer()
                Button(role: .cancel) {
                    model.cancel()
                } label: {
                    Text("Cancel", tableName: "Share")
                }
                .keyboardShortcut(.cancelAction)
                if model.phase == .editing {
                    Button {
                        model.save()
                    } label: {
                        Text("Save", tableName: "Share")
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                }
            }
            .padding()
        }
        .frame(minWidth: 380, idealWidth: 420, minHeight: 280, idealHeight: 320)
        #endif
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .editing, .accountChanged, .appOnly:
            ShareForm(model: model)
        case .signedOut:
            ContentUnavailableView {
                Label {
                    Text("Not Signed In", tableName: "Share")
                } icon: {
                    Image(systemName: "person.crop.circle.badge.questionmark")
                }
            } description: {
                Text("Open OpenTodo and sign in to save tasks from other apps.", tableName: "Share")
            }
        case .openAppFirst:
            ContentUnavailableView {
                Label {
                    Text("Open OpenTodo First", tableName: "Share")
                } icon: {
                    Image(systemName: "arrow.up.forward.app")
                }
            } description: {
                Text("OpenTodo was updated. Open it once, then share again.", tableName: "Share")
            }
        case .nothingToSave:
            ContentUnavailableView {
                Label {
                    Text("Nothing to Save", tableName: "Share")
                } icon: {
                    Image(systemName: "text.badge.xmark")
                }
            } description: {
                Text("OpenTodo can save text and web pages as tasks.", tableName: "Share")
            }
        }
    }
}

/// The draft: title, notes and where it goes.
private struct ShareForm: View {
    @Bindable var model: ShareModel
    @FocusState private var titleFocused: Bool

    var body: some View {
        let tooLong = model.fieldsTooLong
        Form {
            Section {
                TextField(text: $model.title, axis: .vertical) {
                    Text("Title", tableName: "Share")
                }
                .focused($titleFocused)
                .lineLimit(1...4)
                TextField(text: $model.notes, axis: .vertical) {
                    Text("Notes", tableName: "Share")
                }
                .lineLimit(2...6)
                .foregroundStyle(.secondary)
            } footer: {
                // Under the fields it is about; in words, not only in color.
                if !tooLong.isEmpty {
                    Text(verbatim: TooLong.message(tooLong))
                        .foregroundStyle(ErrorText())
                }
            }
            if model.canShorten {
                TooLongSection(model: model)
            }
            if model.phase != .editing {
                NotSavedSection(model: model)
            } else {
                Section {
                    if model.options.isEmpty {
                        LabeledContent {
                            Text("Inbox", tableName: "Share")
                        } label: {
                            Label {
                                Text("Save to", tableName: "Share")
                            } icon: {
                                Image(systemName: "tray")
                            }
                        }
                    } else {
                        DestinationPicker(model: model)
                    }
                } footer: {
                    if model.saveFailed {
                        Text("The task could not be saved. Try again.", tableName: "Share")
                            .foregroundStyle(ErrorText())
                    } else if model.needsDestination {
                        if model.destinationLost {
                            Text(verbatim: DestinationPicker.lostMessage)
                                .foregroundStyle(ErrorText())
                        }
                    } else if case .inbox = model.selection {
                        Text(
                            "Dayline adds it to this Inbox and syncs it the next time it runs with this server selected.",
                            tableName: "Share")
                    } else if model.isSealed {
                        Text(
                            "Dayline encrypts it on this device and adds it to your Inbox the next time the app is open and unlocked.",
                            tableName: "Share")
                    } else {
                        Text("OpenTodo adds it to your Inbox and syncs it when it next runs.", tableName: "Share")
                    }
                }
                if model.offersCopyAfterFailure {
                    CopyAfterFailureSection(model: model)
                }
            }
        }
        .formStyle(.grouped)
        // Saved: an edit made while the sheet closes would be lost.
        .disabled(model.isSaved)
        // Only a draft to save is typed into: the keyboard would cover Copy Text.
        .onAppear { titleFocused = model.phase == .editing }
        // VoiceOver hears that Save saved nothing: the picked Inbox is gone.
        .onChange(of: model.destinationLost) { _, isLost in
            guard isLost else { return }
            AccessibilityNotification.Announcement(DestinationPicker.lostMessage).post()
        }
        // VoiceOver hears why Save went off: when the sheet opens with a draft too long, and
        // when an edit makes it so. Not again while it stays the same.
        .onChange(of: tooLong, initial: true) { _, fields in
            guard !fields.isEmpty, model.phase == .editing else { return }
            AccessibilityNotification.Announcement(TooLong.message(fields)).post()
        }
    }
}

/// Where the task goes when several accounts are enrolled (issue #60): an account's Inbox, with
/// its workspace, or the open encrypted account's, which is not named here.
private struct DestinationPicker: View {
    let model: ShareModel
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var typeSize
    #endif

    static var lostMessage: String {
        String(localized: "This destination is no longer available. Choose another one.", table: "Share")
    }

    var body: some View {
        let picker = Picker(selection: Binding(get: { model.selection }, set: { model.choose($0) })) {
            if model.selection == nil { choose.tag(ShareOption?.none) }
            ForEach(model.options) { option in
                Self.name(of: option).tag(Optional(option))
            }
        } label: {
            title
        }
        // As in the app's combined lists: the menu picker cuts the picked name off at large text
        // sizes on iPhone and iPad, so the row shows it and wraps.
        #if os(iOS)
        let current = model.selection.map { Self.name(of: $0) } ?? choose
        Menu {
            picker.pickerStyle(.inline)
        } label: {
            let layout =
                typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
            layout {
                title.foregroundStyle(.primary)
                if !typeSize.isAccessibilitySize { Spacer() }
                HStack {
                    current
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small).accessibilityHidden(true)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Save to", tableName: "Share"))
        .accessibilityValue(current)
        .accessibilityIdentifier("share-destination")
        #else
        picker.pickerStyle(.menu)
            .accessibilityIdentifier("share-destination")
        #endif
    }

    private var title: some View {
        Label {
            Text("Save to", tableName: "Share")
        } icon: {
            Image(systemName: "tray")
        }
    }

    private var choose: Text { Text("Choose Destination", tableName: "Share") }

    /// "Account · Workspace", as in the app; the account alone on a server without workspaces.
    private static func name(of option: ShareOption) -> Text {
        switch option {
        case .sealed: return Text("Encrypted Account", tableName: "Share")
        case let .inbox(choice):
            let workspace =
                choice.isUntouchedPersonal ? String(localized: "Personal", table: "Share") : choice.workspaceName
            return Text(verbatim: [choice.accountName, workspace].compactMap(\.self).joined(separator: " · "))
        }
    }
}

/// What says that a draft is too long to sync (audit 7).
private enum TooLong {
    static func message(_ fields: [TaskTextField]) -> String {
        switch (fields.contains(.title), fields.contains(.notes)) {
        case (true, true): String(localized: "The title and notes are too long to sync.", table: "Share")
        case (true, false): String(localized: "The title is too long to sync.", table: "Share")
        default: String(localized: "The notes are too long to sync.", table: "Share")
        }
    }
}

/// The draft is too long to sync (audit 7): Shorten to Fit, which the user sees and can edit
/// before Save, and Copy Text for all of it. Nothing is cut without the user.
private struct TooLongSection: View {
    let model: ShareModel

    var body: some View {
        Section {
            Button {
                model.shortenToFit()
                AccessibilityNotification.Announcement(
                    String(localized: "The text was shortened.", table: "Share")
                ).post()
            } label: {
                Label {
                    Text("Shorten to Fit", tableName: "Share")
                } icon: {
                    Image(systemName: "scissors")
                }
            }
            CopyTextButton(text: model.draftText, localOnly: model.copiesOnThisDeviceOnly)
        } footer: {
            Text("Shortening keeps the beginning of the text. Copy it first to keep all of it.", tableName: "Share")
        }
    }
}

/// Why nothing was saved after the account changed, or can be saved from here (issue #81), and
/// Copy Text for the draft: the title and the notes stay above it, so the user can also select
/// a part of them.
private struct NotSavedSection: View {
    let model: ShareModel

    var body: some View {
        Section {
            CopyTextButton(text: model.draftText, localOnly: model.copiesOnThisDeviceOnly) { model.draftCopied() }
        } header: {
            Text("Not Saved", tableName: "Share")
        } footer: {
            if model.phase == .appOnly {
                Text(
                    "Dayline can't add this from here right now. Copy the text, then open Dayline and paste it into a new task.",
                    tableName: "Share")
            } else {
                Text(
                    "The signed-in account changed while this was open, so nothing was saved. Copy the text, then share again.",
                    tableName: "Share")
            }
        }
    }
}

/// Copy Text for an encrypted account's share that could not be sealed or written (issue #81):
/// the way that needs neither a key nor the shared folder.
private struct CopyAfterFailureSection: View {
    let model: ShareModel

    var body: some View {
        Section {
            CopyTextButton(text: model.draftText, localOnly: true) { model.draftCopied() }
        } footer: {
            Text("If this keeps failing, copy the text and paste it into a new task in Dayline.", tableName: "Share")
        }
    }
}

/// Copy Text: the title and the notes on the clipboard, then Copied until the text changes.
private struct CopyTextButton: View {
    let text: String
    var localOnly = false
    var onCopy: () -> Void = {}

    @State private var isCopied = false
    @State private var copyFailed = false

    var body: some View {
        Button {
            copy()
        } label: {
            Label {
                if isCopied {
                    Text("Copied", tableName: "Share")
                } else {
                    Text("Copy Text", tableName: "Share")
                }
            } icon: {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
            }
        }
        .disabled(text.isEmpty)
        .onChange(of: text) {
            isCopied = false
            copyFailed = false
        }
        if copyFailed {
            Text("Couldn’t copy the text. Try again.", tableName: "Share")
        }
    }

    private func copy() {
        #if os(iOS)
        if localOnly {
            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
        } else {
            UIPasteboard.general.string = text
        }
        #else
        if localOnly {
            NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
        } else {
            NSPasteboard.general.clearContents()
        }
        guard NSPasteboard.general.setString(text, forType: .string) else {
            isCopied = false
            copyFailed = true
            AccessibilityNotification.Announcement(
                String(localized: "Couldn’t copy the text. Try again.", table: "Share")
            ).post()
            return
        }
        #endif
        copyFailed = false
        isCopied = true
        onCopy()
        AccessibilityNotification.Announcement(String(localized: "Copied", table: "Share")).post()
    }
}

/// An error in red at 4.5:1 or more in light and dark mode, where system red is 3.6:1 on
/// white and 4.06:1 on the sheet's dark rows (#2C2C2E): the design system's
/// `StatusTint(.error)` (`StatusPalette`), which this extension does not link.
private struct ErrorText: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        let increased = environment.colorSchemeContrast == .increased
        guard environment.colorScheme == .light else {
            return increased
                ? Color(.sRGB, red: 1, green: 0x99 / 255, blue: 0x99 / 255)
                : Color(.sRGB, red: 1, green: 0x80 / 255, blue: 0x80 / 255)
        }
        return increased
            ? Color(.sRGB, red: 0xB0 / 255, green: 0, blue: 0x0D / 255)
            : Color(.sRGB, red: 0xD7 / 255, green: 0, blue: 0x15 / 255)
    }
}
