#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Edit › Command Palette… (⌘K): a sheet that schedules, prioritizes or moves the window's
/// selected tasks, or searches, with the keyboard only. Type to filter, ↑/↓ to pick, Return
/// or a click to run, Esc to cancel. Nothing is picked until the user types or presses an
/// arrow key, so ⌘K and Return alone change no task. Every command is the Task menu's, so
/// Edit › Undo names it. The keyboard stays in the filter field, as in ``MacMoveToProjectSheet``.
struct MacCommandPalette: View {
    let state: MacCommandPaletteState
    /// Runs a command with what was typed; `false` when the window's state no longer allows it.
    let run: (MacPaletteCommand, String) -> Bool

    @State private var query = ""
    @State private var highlighted: MacPaletteCommand?
    @State private var hasCommitted = false
    @State private var returnKey = MacPaletteReturnKey()
    @State private var announcer = MacPaletteAnnouncer()
    @FocusState private var isFilterFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 12) {
            header

            TextField(text: $query) {
                Text("Type a command", tableName: "MacCommandPalette")
            }
            .textFieldStyle(.roundedBorder)
            .focused($isFilterFocused)
            .onKeyPress(.downArrow) { moveHighlight(by: 1) }
            .onKeyPress(.upArrow) { moveHighlight(by: -1) }
            .onKeyPress(.return) {
                // Only noted here: the input method, the field or Run handles the key.
                returnKey.willHandle(press: keyPress, isComposing: composingText != nil)
                return .ignored
            }
            .onSubmit(commitHighlighted)
            .accessibilityIdentifier("palette-filter")

            ScrollViewReader { proxy in
                List(selection: $highlighted) {
                    ForEach(MacPaletteEntry.Group.allCases, id: \.self) { group in
                        let rows = entries.filter { $0.group == group }
                        if !rows.isEmpty {
                            Section {
                                ForEach(rows) { row(for: $0) }
                            } header: {
                                if group != .search { Text(verbatim: group.title(locale: locale)) }
                            }
                        }
                    }
                }
                .onChange(of: highlighted) { _, command in
                    if let command { proxy.scrollTo(command) }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 300)
            .accessibilityIdentifier("palette-commands")

            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", tableName: "Mac")
                }
                .keyboardShortcut(.cancelAction)
                Button(action: commitHighlighted) {
                    Text("Run", tableName: "MacCommandPalette")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(highlighted == nil)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear { isFilterFocused = true }
        .onDisappear { announcer.cancel() }
        .onChange(of: query) { highlightMatch() }
        .onChange(of: state) { old, new in
            // A row that can no longer run is not left highlighted.
            let entries = self.entries
            let kept = MacPaletteEntry.highlight(afterUpdateOf: highlighted, for: query, in: entries)
            if kept != highlighted { highlight(entries.first { $0.id == kept }) }
            if new.status != old.status, new.status == .selectionChanged {
                announcer.cancel()
                ActionAnnouncement.failure(
                    String(
                        localized: "The selection changed. Close the palette and open it again.",
                        table: "MacCommandPalette", locale: locale)
                ).post()
            }
        }
    }

    private var entries: [MacPaletteEntry] {
        MacPaletteEntry.entries(for: state, query: query, locale: locale)
    }

    // MARK: - Header

    /// What the commands act on, and why some are unavailable.
    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            target
                .font(.headline)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("palette-target")
            if let explanation {
                explanation
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("palette-explanation")
            }
        }
    }

    private var target: Text {
        switch state.tasks.count {
        case 0: Text("No Task Selected", tableName: "Mac")
        case 1:
            Text(
                "Applies to “\(TaskTitlePresentation.text(state.tasks[0].title, locale: locale))”",
                tableName: "MacCommandPalette")
        default: Text("\(state.tasks.count) Tasks Selected", tableName: "Selection")
        }
    }

    private var explanation: Text? {
        switch state.status {
        case .noSelection:
            Text("Select a task in the list first, or type to search.", tableName: "MacCommandPalette")
        case .readOnly:
            Text("You can't change the selected tasks here.", tableName: "MacCommandPalette")
        case .selectionChanged:
            Text("The selection changed. Close the palette and open it again.", tableName: "MacCommandPalette")
        case .ready where state.menu?.offersSchedule == false && state.menu?.offersWhenChoices == false:
            Text("Only open tasks can be scheduled.", tableName: "MacCommandPalette")
        case .ready: nil
        }
    }

    // MARK: - Rows

    /// A button, so a click and VoiceOver's press run it at once.
    private func row(for entry: MacPaletteEntry) -> some View {
        Button {
            commit(entry.id)
        } label: {
            HStack(spacing: 8) {
                icon(of: entry)
                    .padding(.leading, query.isEmpty ? CGFloat(min(entry.project?.depth ?? 0, 4)) * 14 : 0)
                Text(verbatim: entry.title)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if entry.isCurrent {
                    Image(systemName: "checkmark")
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!entry.isEnabled)
        .selectionDisabled(!entry.isEnabled)
        .accessibilityLabel(Text(verbatim: spokenTitle(of: entry)))
        .accessibilityValue(entry.isCurrent ? Text("Current", tableName: "MacCommandPalette") : Text(verbatim: ""))
        // The keyboard stays in the filter field: VoiceOver hears which row Return runs.
        .accessibilityAddTraits(highlighted == entry.id ? .isSelected : [])
    }

    @ViewBuilder
    private func icon(of entry: MacPaletteEntry) -> some View {
        if let project = entry.project {
            ProjectColorDot(project.project.color)
        } else {
            Image(systemName: symbol(of: entry.group))
                .foregroundStyle(.secondary)
        }
    }

    private func symbol(of group: MacPaletteEntry.Group) -> String {
        switch group {
        case .schedule: "calendar"
        case .priority: "flag"
        case .move: "tray"
        case .search: "magnifyingglass"
        }
    }

    /// "Schedule, Today": the heading isn't near when a row is read on its own.
    private func spokenTitle(of entry: MacPaletteEntry) -> String {
        let group = entry.group.title(locale: locale)
        return group.isEmpty ? entry.title : "\(group), \(entry.title)"
    }

    // MARK: - Keys

    /// Picks the first match of what was typed, and nothing while the filter is empty.
    /// VoiceOver hears the picked row once typing pauses.
    private func highlightMatch() {
        highlight(MacPaletteEntry.firstMatch(for: query, in: entries))
    }

    private func highlight(_ entry: MacPaletteEntry?) {
        highlighted = entry?.id
        announcer.announceAfterPause(entry.map { spokenTitle(of: $0) })
    }

    private func moveHighlight(by offset: Int) -> KeyPress.Result {
        // While an input method composes text, the arrow keys choose among its candidates.
        guard composingText == nil else { return .ignored }
        let entries = entries
        guard let next = MacPaletteEntry.highlight(after: highlighted, by: offset, in: entries) else { return .ignored }
        highlighted = next
        announcer.cancel()
        if let entry = entries.first(where: { $0.id == next }) {
            ActionAnnouncement.success(spokenTitle(of: entry)).post()
        }
        return .handled
    }

    /// Return or Run: runs the picked row, unless this Return belongs to an input method.
    private func commitHighlighted() {
        let composingText = composingText
        guard returnKey.runsCommand(press: keyPress, isComposing: composingText != nil) else {
            // Run's shortcut got the key before the input method did: accept the text, as
            // Return would have.
            composingText?.unmarkText()
            composingText?.inputContext?.discardMarkedText()
            return
        }
        if let highlighted { commit(highlighted) }
    }

    /// The text view with the keyboard while an input method composes text in it.
    private var composingText: NSTextView? {
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.hasMarkedText() else { return nil }
        return text
    }

    /// When the key being handled was pressed; `nil` for a click or VoiceOver's press.
    private var keyPress: TimeInterval? {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return nil }
        return event.timestamp
    }

    /// Runs `command` once and closes. Refused, the palette stays open and says why.
    private func commit(_ command: MacPaletteCommand) {
        guard !hasCommitted, entries.contains(where: { $0.id == command && $0.isEnabled }),
            run(command, query.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return }
        hasCommitted = true
        announcer.cancel()
        dismiss()
    }
}
#endif
