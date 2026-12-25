#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The subtasks as a checklist (docs/ux-concept.md §3.2): the circle completes or
/// reopens a subtask; one completed here stays, struck through, until the screen
/// closes. VoiceOver reads each as its title, priority and state; activating it toggles it.
/// Under a completed task they are everything below it, indented, and an open one opens with a
/// tap on its title, because no list shows it (issue #136).
///
/// Below them, on an open task, the "Add subtask" field: Return adds the subtask at the
/// end and keeps the field open for the next one; leaving the field adds what was typed.
struct TaskDetailSubtasks: View {
    let rows: [SubtaskChecklist.Row]
    /// Whether the user may complete or reopen a row's task (``TaskDetailModel/canChange(_:)``).
    let canChange: (TaskItem) -> Bool
    /// Opens a task that no list shows (``SubtaskChecklist/Row/isKept``); `nil` where nothing can.
    let onOpen: ((TaskID) -> Void)?
    /// Shows the "Add subtask" field.
    let canAdd: Bool
    @Binding var draft: String
    var focusedField: FocusState<TaskDetailScreen.Field?>.Binding
    let onToggle: (TaskItem) -> Void
    let onAdd: () -> Void
    /// Suggest Subtasks… under the field (issue #46).
    let onSuggest: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        Section {
            ForEach(rows) { row in
                let subtask = row.task
                let canToggle = canChange(subtask)
                let open = row.isKept ? onOpen : nil
                let presentation = CompletionPresentation(
                    isCompleted: subtask.isCompleted, priority: subtask.priority, locale: locale)
                HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
                    CompletionButton(isCompleted: subtask.isCompleted, priority: subtask.priority) {
                        onToggle(subtask)
                    }
                    .disabled(!canToggle)
                    if let open {
                        // No list shows this task, so its row opens it (issue #136).
                        Button {
                            open(subtask.id)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                                title(subtask)
                                Image(systemName: "chevron.forward")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.secondaryText)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        title(subtask)
                    }
                    PriorityCue(priority: subtask.priority, isCompleted: subtask.isCompleted)
                        .font(.subheadline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: TaskTitlePresentation.text(subtask.title, locale: locale)))
                .accessibilityValue(Text(verbatim: Self.spokenValue(of: subtask, locale: locale)))
                .accessibilityHint(canToggle ? Text(verbatim: presentation.actionName) : Text(verbatim: ""))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                    if canToggle { onToggle(subtask) } else { open?(subtask.id) }
                }
                // The same under its name in VoiceOver's actions; the hint alone named it.
                .accessibilityAction(named: Text(verbatim: presentation.actionName)) {
                    if canToggle { onToggle(subtask) }
                }
                .accessibilityActions {
                    if let open {
                        Button {
                            open(subtask.id)
                        } label: {
                            Text("Open Task", tableName: "TaskDetail")
                        }
                    }
                }
                .accessibilityIdentifier("task-detail-subtask-\(subtask.id.rawValue)")
                .disabled(!canToggle && open == nil)
                .padding(.leading, CGFloat(min(row.depth, 6)) * 16)
            }
            if canAdd {
                addField
                SuggestSubtasksButton(action: onSuggest)
            }
        } header: {
            // One word, wider than the screen in German at the largest text size
            // ("Unteraufgaben"): a text size smaller instead of broken (issue #268). The
            // font is the header's own, set here so the word is measured in it.
            Text("Subtasks", tableName: "TaskDetail")
                .keepsWordsWhole(String(localized: "Subtasks", table: "TaskDetail"))
                .font(.headline)
        }
    }

    private func title(_ subtask: TaskItem) -> some View {
        Text(taskTitle: subtask.title, locale: locale)
            .strikethrough(subtask.isCompleted)
            .foregroundStyle(subtask.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What VoiceOver reads after the title: the priority, which the circle shows as a
    /// colour only, then the state ("Priority 1, Completed").
    static func spokenValue(of subtask: TaskItem, locale: Locale) -> String {
        [
            PriorityPresentation(priority: subtask.priority, locale: locale)?.accessibilityLabel,
            CompletionPresentation(isCompleted: subtask.isCompleted, locale: locale).statusText,
        ]
        .compactMap { $0 }.joined(separator: ", ")
    }

    /// A plus where the checklist has its circles, then the field.
    private var addField: some View {
        HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
            Image(systemName: "plus")
                .font(.body.weight(.medium))
                .foregroundStyle(.tint)
                .frame(width: CompletionButton.circleSize)
                .accessibilityHidden(true)
            TextField(text: $draft, prompt: Text("Add subtask", tableName: "TaskDetail").foregroundColor(.readablePrompt)) {
                Text("Add subtask", tableName: "TaskDetail")
            }
            .focused(focusedField, equals: .subtask)
            .submitLabel(.next)
            .onSubmit {
                onAdd()
                // Stay in the field for the next subtask.
                focusedField.wrappedValue = .subtask
            }
            .accessibilityHint(Text("Adds a subtask to the end of the checklist", tableName: "TaskDetail"))
            .accessibilityIdentifier("task-detail-add-subtask")
        }
    }
}
#endif
