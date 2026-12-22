import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// "Suggest Subtasks…" of the task detail on iPhone, iPad and Mac (issue #46,
/// docs/subtask-suggestions.md): the text, then the steps suggested for it, to edit and pick
/// from. Nothing is written before **Add**.
struct SubtaskSuggestionsSheet: View {
    @State private var model: SubtaskSuggestionsModel
    /// Counts the times **Add** left something out: each one shows its problem.
    @State private var failedAdds = 0
    @AccessibilityFocusState private var spoken: SubtaskSuggestionsModel.ReviewStart?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    init(lists: TaskLists, detail: TaskDetailModel, task: TaskItem) {
        self.init(model: lists.subtaskSuggestionsModel(for: detail, task: task, generator: .onDevice))
    }

    /// The sheet at the stage `model` is in, for tests.
    init(model: SubtaskSuggestionsModel) {
        _model = State(initialValue: model)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                Form {
                    switch model.stage {
                    case .text: SubtaskSuggestionsText(model: model)
                    case .suggesting: progress
                    case .review, .adding: SubtaskSuggestionsReview(model: model, spoken: $spoken)
                    }
                }
                .formStyle(.grouped)
                // Add is in the bar, so the list can be scrolled past the problem above it.
                .onChange(of: failedAdds) { proxy.scrollTo(SubtaskSuggestionsReview.problemID, anchor: .top) }
            }
            .navigationTitle(Text("Suggest Subtasks", tableName: "SubtaskSuggestions"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        dismiss()
                    } label: {
                        barButtonLabel(Text("Cancel", tableName: "SubtaskSuggestions"), systemImage: "xmark")
                    }
                    .disabled(model.stage == .adding)
                    .accessibilityIdentifier("subtask-suggestions-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    ConfirmingBarButton(title: Text("Add", tableName: "SubtaskSuggestions"), action: add)
                        .disabled(!model.canAdd)
                        .accessibilityIdentifier("subtask-suggestions-add")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 520, minHeight: 440, idealHeight: 560)
        #endif
        // A swipe must not drop edited text or steps, or hide a write that failed.
        .interactiveDismissDisabled(model.hasWork)
        // The button that led to the list is gone, and VoiceOver's place with it.
        .task(id: isReviewing) {
            guard isReviewing else { return }
            // A focus set while the rows come in is overwritten.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            spoken = model.reviewStart
        }
        .onDisappear { model.cancelSuggesting() }
    }

    /// The list is shown; it stays while its steps are added.
    private var isReviewing: Bool { model.stage == .review || model.stage == .adding }

    private var progress: some View {
        Section {
            HStack {
                ProgressView()
                    #if os(macOS)
                    .controlSize(.small)
                    #endif
                Text("Looking for steps…", tableName: "SubtaskSuggestions")
                    .foregroundStyle(.secondaryText)
            }
            .accessibilityElement(children: .combine)
            Button {
                model.cancelSuggesting()
            } label: {
                Text("Stop", tableName: "SubtaskSuggestions")
            }
            .accessibilityIdentifier("subtask-suggestions-stop")
        }
    }

    private func add() {
        let count = model.selectedCount
        Task {
            if await model.add() {
                ActionAnnouncement.success(
                    String(localized: "Subtasks added: \(count)", table: "SubtaskSuggestions", locale: locale)
                ).post()
                dismiss()
            } else if let problem = model.problem {
                failedAdds += 1
                ActionAnnouncement.failure(SubtaskSuggestionsWording.problem(problem, locale: locale)).post()
            }
        }
    }
}

/// The copy of the notes or the title that steps are suggested from.
private struct SubtaskSuggestionsText: View {
    @Bindable var model: SubtaskSuggestionsModel

    @State private var selection: TextSelection?

    var body: some View {
        Section {
            if model.choices.count > 1 {
                Picker(selection: choice) {
                    Text("Notes", tableName: "SubtaskSuggestions").tag(SubtaskSuggestionsModel.TextChoice.notes)
                    Text("Title", tableName: "SubtaskSuggestions").tag(SubtaskSuggestionsModel.TextChoice.title)
                } label: {
                    Text("Text", tableName: "SubtaskSuggestions")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("subtask-suggestions-choice")
            }
            TextEditor(text: $model.text, selection: $selection)
                .frame(minHeight: 120, maxHeight: 280)
                .accessibilityLabel(Text("Text", tableName: "SubtaskSuggestions"))
                .accessibilityIdentifier("subtask-suggestions-text")
            if let selected {
                Button {
                    selection = nil
                    model.text = selected
                } label: {
                    Text("Keep Only Selection", tableName: "SubtaskSuggestions")
                }
                .accessibilityIdentifier("subtask-suggestions-keep-selection")
            }
        } header: {
            Text("Text", tableName: "SubtaskSuggestions")
        } footer: {
            if model.isTextTooLong {
                Text(
                    "The text is too long. Choose a passage of up to \(SubtaskSteps.maximumSourceLength) characters.",
                    tableName: "SubtaskSuggestions")
                .foregroundStyle(StatusTint(.attention))
            } else {
                Text(
                    "Edit this copy to choose what becomes steps. The task itself doesn’t change.",
                    tableName: "SubtaskSuggestions")
            }
        }
        Section {
            Button {
                model.suggest()
            } label: {
                Text("Suggest Steps", tableName: "SubtaskSuggestions")
            }
            .disabled(!model.canSuggest)
            .accessibilityIdentifier("subtask-suggestions-suggest")
            if model.unavailable == nil {
                Button {
                    model.suggest(usingModel: false)
                } label: {
                    Text("Split into Lines and Sentences", tableName: "SubtaskSuggestions")
                }
                .disabled(!model.canSuggest)
                .accessibilityIdentifier("subtask-suggestions-split")
            }
        } footer: {
            if model.unavailable == nil {
                Text(
                    "Apple Intelligence suggests the steps on this device. The text isn’t sent anywhere.",
                    tableName: "SubtaskSuggestions")
            } else {
                Text(
                    "Each line or sentence becomes a step. The text isn’t sent anywhere.",
                    tableName: "SubtaskSuggestions")
            }
        }
    }

    private var choice: Binding<SubtaskSuggestionsModel.TextChoice> {
        Binding {
            model.choice
        } set: { choice in
            selection = nil
            model.choose(choice)
        }
    }

    /// The selected words, when they are less than the whole text.
    private var selected: String? {
        guard let selection, case let .selection(range) = selection.indices, !range.isEmpty,
            // The selection can lag behind the text by an update.
            range.upperBound <= model.text.endIndex
        else { return nil }
        let words = String(model.text[range])
        return words == model.text || SubtaskSteps.normalizedTitle(words).isEmpty ? nil : words
    }
}

/// The steps to edit and pick from, each with the words it comes from. Above them is only what
/// the user has to act on: at the largest text sizes one sentence there fills the screen.
private struct SubtaskSuggestionsReview: View {
    static let problemID = "problem"

    let model: SubtaskSuggestionsModel
    var spoken: AccessibilityFocusState<SubtaskSuggestionsModel.ReviewStart?>.Binding

    /// The step whose words are marked in the text.
    @State private var markedID: TaskID?
    @FocusState private var focusedID: TaskID?
    @Environment(\.locale) private var locale
    @Environment(\.accentColorChoice) private var accent

    var body: some View {
        let issues = model.issues
        let failure = model.notice.flatMap { $0.canRetry ? $0 : nil }
        let explanation = model.notice.flatMap { $0.canRetry ? nil : $0 }
        if model.problem != nil || failure != nil {
            Section {
                if let problem = model.problem {
                    notice(SubtaskSuggestionsWording.problem(problem, locale: locale), isProblem: true)
                        .id(Self.problemID)
                        .accessibilityIdentifier("subtask-suggestions-problem")
                }
                if let failure {
                    notice(SubtaskSuggestionsWording.notice(failure, locale: locale), isProblem: false)
                        .accessibilityFocused(spoken, equals: .failure)
                        .accessibilityIdentifier("subtask-suggestions-notice")
                    Button {
                        model.suggest()
                    } label: {
                        Text("Try Again", tableName: "SubtaskSuggestions")
                    }
                    .accessibilityIdentifier("subtask-suggestions-again")
                }
            }
            .disabled(model.stage == .adding)
        }
        Section {
            if model.proposals.isEmpty {
                Text("No steps found. Add your own or choose other text.", tableName: "SubtaskSuggestions")
                    .foregroundStyle(.secondaryText)
                    .accessibilityFocused(spoken, equals: .noSteps)
            }
            ForEach(model.proposals) { proposal in
                SubtaskProposalRow(
                    proposal: proposal, issue: issues[proposal.id], isMarked: markedID == proposal.id,
                    model: model, focusedID: $focusedID, spoken: spoken
                ) {
                    markedID = markedID == proposal.id ? nil : proposal.id
                }
            }
            if model.canAddStep {
                Button {
                    focusedID = model.addStep()
                } label: {
                    Label {
                        Text("Add Step", tableName: "SubtaskSuggestions")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
                .accessibilityIdentifier("subtask-suggestions-add-step")
            }
        } header: {
            Text("Steps", tableName: "SubtaskSuggestions")
        } footer: {
            if model.isShortened || explanation != nil {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    if model.isShortened {
                        Text("Only the first \(SubtaskSteps.limit) steps are shown.", tableName: "SubtaskSuggestions")
                    }
                    if let explanation {
                        Text(verbatim: SubtaskSuggestionsWording.notice(explanation, locale: locale))
                            .foregroundStyle(.secondaryText)
                            .accessibilityIdentifier("subtask-suggestions-notice")
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(model.stage == .adding)
        Section {
            Text(markedText)
                .textSelection(.enabled)
                .accessibilityIdentifier("subtask-suggestions-source")
            Button {
                model.changeText()
            } label: {
                Text("Change Text", tableName: "SubtaskSuggestions")
            }
            .disabled(model.stage == .adding)
            .accessibilityIdentifier("subtask-suggestions-change-text")
        } header: {
            Text("Text", tableName: "SubtaskSuggestions")
        }
    }

    /// The text, with the marked step's words on a tint and underlined, so colour isn't the
    /// only sign.
    private var markedText: AttributedString {
        var text = AttributedString(model.reviewedText)
        if let source = model.proposals.first(where: { $0.id == markedID })?.source,
            let range = Range(source.range, in: text)
        {
            text[range].backgroundColor = accent.dynamicColor.opacity(0.2)
            text[range].underlineStyle = .single
        }
        return text
    }

    private func notice(_ words: String, isProblem: Bool) -> some View {
        Label {
            Text(verbatim: words)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: isProblem ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(isProblem ? AnyShapeStyle(StatusTint(.attention)) : AnyShapeStyle(.secondaryText))
                .accessibilityHidden(true)
        }
    }
}

private struct SubtaskProposalRow: View {
    let proposal: SubtaskProposal
    let issue: SubtaskProposalIssue?
    let isMarked: Bool
    let model: SubtaskSuggestionsModel
    var focusedID: FocusState<TaskID?>.Binding
    var spoken: AccessibilityFocusState<SubtaskSuggestionsModel.ReviewStart?>.Binding
    let onMark: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button {
                model.setSelected(!proposal.isSelected, of: proposal.id)
            } label: {
                Image(systemName: proposal.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(proposal.isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondaryText))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Include step: \(proposal.title)", tableName: "SubtaskSuggestions"))
            .accessibilityAddTraits(proposal.isSelected ? .isSelected : [])
            .accessibilityFocused(spoken, equals: .step(proposal.id))
            .accessibilityIdentifier("subtask-suggestions-include")

            VStack(alignment: .leading, spacing: 4) {
                TextField(
                    text: title, prompt: Text("Step", tableName: "SubtaskSuggestions").foregroundColor(.readablePrompt),
                    axis: .vertical
                ) {
                    Text("Step", tableName: "SubtaskSuggestions")
                }
                .labelsHidden()
                .focused(focusedID, equals: proposal.id)
                .onSubmit { focusedID.wrappedValue = nil }
                .accessibilityIdentifier("subtask-suggestions-step")

                if let issue {
                    Text(verbatim: SubtaskSuggestionsWording.issue(issue, locale: locale))
                        .font(.footnote)
                        .foregroundStyle(
                            proposal.isSelected ? AnyShapeStyle(StatusTint(.attention)) : AnyShapeStyle(.secondaryText))
                }
                if let source = proposal.source {
                    Button(action: onMark) {
                        Text("From “\(source.text)”", tableName: "SubtaskSuggestions")
                            .font(.footnote)
                            .foregroundStyle(.secondaryText)
                            .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityAddTraits(isMarked ? .isSelected : [])
                    .accessibilityHint(Text("Marks these words in the text", tableName: "SubtaskSuggestions"))
                    .accessibilityIdentifier("subtask-suggestions-from")
                }
            }
        }
    }

    private var title: Binding<String> {
        Binding {
            proposal.title
        } set: { title in
            model.setTitle(title, of: proposal.id)
        }
    }
}

/// The sheet's sentences for what the model reports.
enum SubtaskSuggestionsWording {
    // Select the catalog with the view's language, including when it differs from the app's.
    // The formatting locale alone only selects how numbers are rendered.
    private static func wording(_ key: String, _ locale: Locale) -> String {
        Bundle.main.localizedString(
            forKey: key, value: nil, table: "SubtaskSuggestions", localizations: [locale.language])
    }

    static func notice(_ notice: SubtaskSuggestionsModel.Notice, locale: Locale) -> String {
        switch notice {
        case .unavailable(.notEnabled):
            wording("Apple Intelligence is turned off. The steps are the lines and sentences of the text.", locale)
        case .unavailable(.notReady):
            wording("Apple Intelligence isn’t ready yet. The steps are the lines and sentences of the text.", locale)
        case .unavailable(.notSupported):
            wording(
                "Apple Intelligence isn’t available for this device or language. The steps are the lines and sentences of the text.",
                locale)
        case .failed:
            wording("Apple Intelligence couldn’t suggest steps. These are the lines and sentences of the text.", locale)
        }
    }

    static func issue(_ issue: SubtaskProposalIssue, locale: Locale) -> String {
        switch issue {
        case .empty:
            wording("Enter a step or deselect it.", locale)
        case .tooLong:
            String(
                format: wording("Too long. Use up to %lld characters.", locale), locale: locale,
                SubtaskSteps.maximumTitleLength)
        case .notAllowed:
            wording("This text can’t be used as a title.", locale)
        case .duplicate:
            wording("Same as another step.", locale)
        case .alreadySubtask:
            wording("Already a subtask.", locale)
        }
    }

    static func problem(_ problem: SubtaskSuggestionsModel.Problem, locale: Locale) -> String {
        switch problem {
        case .taskGone:
            wording("This task is no longer available. Nothing was added.", locale)
        case .taskCompleted:
            wording("This task is completed. Nothing was added.", locale)
        case .readOnly:
            wording("This project is read-only for you. Nothing was added.", locale)
        case .taskMoved:
            wording("This task is in another project now. Check the steps, then add them again.", locale)
        case .stepsChanged:
            wording("The subtasks have changed. Check the marked steps. Nothing was added.", locale)
        case .notChecked:
            wording("The task couldn’t be checked. Nothing was added. Try again.", locale)
        case let .notStored(added, failed):
            String(
                format: wording("Added: %lld. Not added: %lld. The steps that are missing are still here.", locale),
                locale: locale, added, failed)
        }
    }
}

/// The row under "Add subtask" that opens the sheet.
struct SuggestSubtasksButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: CompletionButton.titleSpacing) {
                Image(systemName: "sparkles")
                    .font(.body.weight(.medium))
                    .frame(width: CompletionButton.circleSize)
                    .accessibilityHidden(true)
                Text("Suggest Subtasks…", tableName: "SubtaskSuggestions")
            }
            .foregroundStyle(.tint)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("task-detail-suggest-subtasks")
    }
}
