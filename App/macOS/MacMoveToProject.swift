#if os(macOS)
import AppKit
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Task › Move to Project… (⇧⌘M): a sheet to move the selected task, or the selected
/// tasks (issue #194), with the keyboard only. Type to filter the projects, ↑/↓ or a click to
/// pick, Return to move, Esc to cancel. Nothing is picked until then, so ⇧⌘M and Return alone
/// move no task (issue #47). The move is the same undoable command as the Move to Project
/// submenu (``TaskLists``'s `move(_:to:)`), so Edit › Undo names it.
struct MacMoveToProjectSheet: View {
    typealias Choice = MacMoveChoices.Choice

    /// The tasks to move: one, or several (one undo step).
    let tasks: [TaskItem]
    /// Every project the tasks can move to, depth-first, in display order: not the ones the
    /// user may only view (``TaskLists/moveTargets``).
    let projects: [ProjectRow]
    let onMove: (ShownProject?) -> Void

    @State private var query = ""
    @State private var highlighted: Choice?
    @State private var hasCommitted = false
    @State private var returnKey = MacPaletteReturnKey()
    @State private var announcer = MacPaletteAnnouncer()
    @FocusState private var isFilterFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let choices = choices
        VStack(alignment: .leading, spacing: 12) {
            title
                .font(.headline)
                .fixedSize(horizontal: false, vertical: true)

            TextField(text: $query) {
                Text("Filter Projects", tableName: "Mac")
            }
            .textFieldStyle(.roundedBorder)
            .focused($isFilterFocused)
            .onKeyPress(.downArrow) { moveHighlight(by: 1) }
            .onKeyPress(.upArrow) { moveHighlight(by: -1) }
            .onKeyPress(.return) {
                // Only noted here: the input method, the field or Move handles the key.
                returnKey.willHandle(press: keyPress, isComposing: composingText != nil)
                return .ignored
            }
            .onSubmit(commit)
            .accessibilityIdentifier("move-filter")

            ScrollViewReader { proxy in
                List(selection: $highlighted) {
                    ForEach(choices.rows) { row in
                        choiceRow(row, isFiltered: choices.isFiltered)
                    }
                }
                // ↑ and ↓ in the filter field move the highlight; the list follows it, also
                // to a project below the fold (audit F-15).
                .onChange(of: highlighted) { _, choice in
                    if let choice { proxy.scrollTo(choice) }
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 220)
            .overlay {
                if choices.rows.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .accessibilityIdentifier("move-choices")

            HStack {
                Spacer()
                Button(role: .cancel) {
                    dismiss()
                } label: {
                    Text("Cancel", tableName: "Mac")
                }
                .keyboardShortcut(.cancelAction)
                Button(action: commit) {
                    Text("Move", tableName: "Mac")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!choices.offers(highlighted))
                .accessibilityIdentifier("move-confirm")
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { isFilterFocused = true }
        .onDisappear { announcer.cancel() }
        .onChange(of: query) { highlightMatch() }
        .onChange(of: projects) {
            // A project that is no longer offered is not left highlighted, and no other one
            // takes its place: Return would move to a project the user didn't pick.
            guard highlighted != nil, !self.choices.offers(highlighted) else { return }
            highlighted = nil
            announcer.cancel()
        }
    }

    private var choices: MacMoveChoices {
        MacMoveChoices(projects: projects, query: query, locale: locale)
    }

    private var title: Text {
        if tasks.count == 1, let task = tasks.first {
            return Text("Move “\(TaskTitlePresentation.text(task.title))” to", tableName: "Mac")
        }
        return Text("Move \(tasks.count) tasks to", tableName: "Selection")
    }

    // MARK: - Choices

    /// The project every task is in is checked; none when they are in different ones.
    private func isCurrent(_ choice: Choice) -> Bool {
        guard let first = tasks.first, tasks.allSatisfy({ $0.projectID == first.projectID }) else { return false }
        switch choice {
        case .noProject: return first.projectID == nil
        case let .project(target): return first.projectID == target.id
        }
    }

    private func choiceRow(_ row: MacMoveChoices.Row, isFiltered: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if let project = row.project {
                    ProjectColorDot(project.project.color)
                } else {
                    Image(systemName: "tray")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, isFiltered ? 0 : CGFloat(min(row.project?.depth ?? 0, 4)) * 14)
            Group {
                if let project = row.project {
                    Text(projectName: project.project.name, locale: locale)
                } else {
                    Text(verbatim: row.title)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isCurrent(row.id) {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(isCurrent(row.id) ? Text("Current project", tableName: "Mac") : Text(verbatim: ""))
        // The keyboard stays in the filter field: VoiceOver hears which project Return picks.
        .accessibilityAddTraits(highlighted == row.id ? .isSelected : [])
        // VoiceOver's press picks the row, as a click does; Return or Move then moves.
        .accessibilityAction { highlighted = row.id }
    }

    // MARK: - Keys

    /// Picks the first project that matches what was typed, and nothing while the filter is
    /// empty. VoiceOver hears the picked row once typing pauses.
    private func highlightMatch() {
        let match = choices.typedMatch
        highlighted = match?.id
        announcer.announceAfterPause(match?.title)
    }

    private func moveHighlight(by offset: Int) -> KeyPress.Result {
        // While an input method composes text, the arrow keys choose among its candidates.
        guard composingText == nil, let next = choices.row(after: highlighted, by: offset) else { return .ignored }
        highlighted = next.id
        announcer.cancel()
        ActionAnnouncement.success(next.title).post()
        return .handled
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

    /// Return or Move: moves to the picked row once and closes, unless nothing is picked, the
    /// project is no longer offered or this Return belongs to an input method.
    private func commit() {
        let composingText = composingText
        guard returnKey.runsCommand(press: keyPress, isComposing: composingText != nil) else {
            // Move's shortcut got the key before the input method did: accept the text, as
            // Return would have.
            composingText?.unmarkText()
            composingText?.inputContext?.discardMarkedText()
            return
        }
        guard !hasCommitted, let highlighted, choices.offers(highlighted) else { return }
        hasCommitted = true
        announcer.cancel()
        switch highlighted {
        case .noProject: onMove(nil)
        case let .project(target): onMove(target)
        }
        dismiss()
    }
}
#endif
