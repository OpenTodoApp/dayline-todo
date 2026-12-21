#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The subtasks as a checklist (docs/ux-concept.md §3.2): the circle completes or
/// reopens a subtask; one completed here stays, struck through, until the screen
/// closes. VoiceOver reads each as its title, priority and state; activating it toggles it.
///
/// Below them, on an open task, the "Add subtask" field: Return adds the subtask at the
/// end and keeps the field open for the next one; leaving the field adds what was typed.
struct TaskDetailSubtasks: View {
    let subtasks: [TaskItem]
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
            ForEach(subtasks) { subtask in
                let presentation = CompletionPresentation(
                    isCompleted: subtask.isCompleted, priority: subtask.priority, locale: locale)
                HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
                    CompletionButton(isCompleted: subtask.isCompleted, priority: subtask.priority) {
                        onToggle(subtask)
                    }
                    Text(taskTitle: subtask.title, locale: locale)
                        .strikethrough(subtask.isCompleted)
                        .foregroundStyle(subtask.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.primary))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    PriorityCue(priority: subtask.priority, isCompleted: subtask.isCompleted)
                        .font(.subheadline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: TaskTitlePresentation.text(subtask.title, locale: locale)))
                .accessibilityValue(Text(verbatim: Self.spokenValue(of: subtask, locale: locale)))
                .accessibilityHint(Text(verbatim: presentation.actionName))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { onToggle(subtask) }
                // The same under its name in VoiceOver's actions; the hint alone named it.
                .accessibilityAction(named: Text(verbatim: presentation.actionName)) { onToggle(subtask) }
                .accessibilityIdentifier("task-detail-subtask-\(subtask.id.rawValue)")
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
