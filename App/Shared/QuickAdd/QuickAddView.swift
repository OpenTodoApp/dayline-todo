import Accessibility
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Quick Add, the same on iPhone and Mac (docs/design.md, "Capture"; docs/ux-concept.md
/// §3.2): a focused one-line title, chips for Date, Priority and Repeat (and Ramble when
/// it is available) that wrap instead of being clipped, then a row with Cancel, the target
/// menu (Inbox or a project) and Add. When the target's name doesn't fit in that row
/// (accessibility text sizes, a long project name), the sheet gives the target a row of
/// its own above Cancel and Add, so the name is never cut (issue #270). Return saves and
/// closes; a blank title can't be saved. Cancel on an edited draft asks "Discard this
/// task?".
///
/// The title is a `TextEditor` on an `AttributedString`, so words that parsing
/// recognised can be highlighted; their chips get a × that keeps the words as text.
/// The app recognises them through ``QuickAddRecognition``, using the server or the device.
///
/// On iPhone (``Style/sheet``) the sheet is exactly as tall as its content and sits on
/// the keyboard; when the content is taller than the room above the keyboard (largest
/// text sizes, smallest iPhones, a long title) the title and chips scroll while Cancel,
/// the target and Add stay put. Cancel and Add are glass circles there. In the Mac popover
/// (``Style/popover``) they are text buttons with Esc and Return as their keys. The
/// title sits on the sheet's or popover's own material; only controls use Liquid Glass.
struct QuickAddView: View {
    enum Style {
        case sheet
        case popover
        case inline
    }

    @Bindable var model: QuickAddModel
    let style: Style
    #if os(macOS)
    // Keep the outgoing row's value intact when save/discard clears the model.
    // Replacing an active field's string during removal re-enters AppKit accessibility.
    @State private var inlineTitle: String
    #endif

    init(model: QuickAddModel, style: Style = .sheet) {
        self.model = model
        self.style = style
        #if os(macOS)
        _inlineTitle = State(initialValue: style == .inline ? model.title : "")
        #endif
    }

    @AppStorage(QuickAddRecognitionMode.key) private var recognitionMode = QuickAddRecognitionMode.defaultValue
    @AppStorage(QuickAddRecognitionPreference.key)
    private var recognitionEnabled = QuickAddRecognitionPreference.defaultValue
    @FocusState private var isTitleFocused: Bool
    /// Whether focus may still be asked for again (``QuickAddTitleFocus``, issue #191).
    @State private var titleFocus = QuickAddTitleFocus()
    @State private var isPickingDate = false
    @State private var isPickingDeadline = false
    /// The Repeat chip's Custom… editor (issue #312).
    @State private var isEditingCustomRepeat = false
    /// "Discard the earlier draft?" (issue #39).
    @State private var isConfirmingEarlierDiscard = false
    /// The editor's text: ``QuickAddModel/title`` with the recognised words highlighted.
    @State private var text = AttributedString()
    /// The editor's insertion point or selection, kept when ``restyle()`` replaces the
    /// text.
    @State private var selection = AttributedTextSelection()
    /// The highlighted suggestion while an `@label` or `#project` is typed.
    @State private var completionIndex = 0
    /// The typed reference whose suggestions Escape closed; they stay closed while the
    /// insertion point is in it.
    @State private var dismissedCompletion: Range<Int>?
    @State private var fieldsHeight: CGFloat = 0
    @State private var barHeight: CGFloat = 0
    @ScaledMetric(relativeTo: .title3) private var titleLineHeight: CGFloat = 36
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// `false` only in the screen snapshot tests (issue #252).
    @Environment(\.quickAddFocusesTitle) private var focusesTitle
    /// The accent the user chose; recognised words are highlighted in it.
    @Environment(\.accentColorChoice) private var accent
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.serverNavigation) private var serverNavigation
    @Environment(\.serverAccounts) private var serverAccounts

    @AppStorage(FeedbackPreference.haptics) private var haptics = true

    // A switch can start here or in a different window. The draft belongs to the old
    // repository until this form is replaced, even after its last flush.
    private var changingServer: Bool {
        serverNavigation?.isOpeningServer == true || serverAccounts?.session?.isChangingServer == true
    }

    var body: some View {
        layout
            .disabled(changingServer)
            .onAppear {
                restyle()
                if focusesTitle { isTitleFocused = true }
            }
            .task {
                guard focusesTitle else { return }
                // Focus again once the presentation has settled; some transitions drop
                // the first request. Never after focus was seen or the user typed: on
                // macOS the popover's text view may never report focus, and asking again
                // moves the insertion point to the start (issue #191).
                for _ in 0..<QuickAddTitleFocus.retries {
                    try? await Task.sleep(for: QuickAddTitleFocus.retryInterval)
                    guard !Task.isCancelled else { return }
                    let retries = titleFocus.shouldRetry(
                        isFocused: isTitleFocused,
                        isShowingOtherUI: model.isConfirmingDiscard || isPickingDate || isPickingDeadline
                            || isEditingCustomRepeat || isConfirmingEarlierDiscard)
                    if titleFocus.isSettled { return }
                    if retries { isTitleFocused = true }
                }
            }
            // For Instruments and the performance tests: typed text arrives from here on.
            .onChange(of: isTitleFocused) { _, isFocused in
                if isFocused { QuickAddSignpost.shared.finished(.focused) }
            }
            .onChange(of: recognitionMode) { _, _ in model.recognitionPreferenceChanged() }
            .onChange(of: recognitionEnabled, initial: true) { _, _ in model.recognitionPreferenceChanged() }
            .onChange(of: model.title) { _, _ in
                // Read the current draft. More typing may have arrived since this change.
                if String(text.characters) != model.title { restyle() }
            }
            .onChange(of: model.tokens) { _, _ in restyle() }
            // Also when the form opens with one: a draft whose inline editor lost its heading.
            .onChange(of: model.failure, initial: true) { _, failure in
                guard let failure else { return }
                AccessibilityNotification.Announcement(failureText(failure)).post()
            }
            .onChange(of: model.draftProblem, initial: true) { _, problem in
                guard let problem else { return }
                // After whatever is being read: the notice never interrupts typing.
                var announcement = AttributedString(draftProblemText(problem))
                announcement.accessibilitySpeechAnnouncementPriority = .low
                AccessibilityNotification.Announcement(announcement).post()
            }
            .sensoryFeedback(.selection, trigger: model.due) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.draft.deadline) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.priority) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.projectID) { _, _ in haptics }
            .sensoryFeedback(.selection, trigger: model.recurrence) { _, _ in haptics }
            .confirmationDialog(
                Text("Discard this task?", tableName: "QuickAdd"),
                isPresented: $model.isConfirmingDiscard,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    model.discard()
                } label: {
                    Text("Discard", tableName: "QuickAdd")
                }
                Button(role: .cancel) {
                    model.keepEditing()
                } label: {
                    Text("Keep Editing", tableName: "QuickAdd")
                }
            }
    }

    // MARK: - Layout

    @ViewBuilder
    private var layout: some View {
        switch style {
        case .sheet:
            VStack(spacing: 0) {
                ScrollView {
                    fields
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                        .padding(.bottom, 12)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { fieldsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.automatic)
                bottomBar
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { barHeight = $0 }
            }
            .presentationDetents([.height(sheetHeight)])
            .presentationDragIndicator(.hidden)
        case .inline:
            VStack(alignment: .leading, spacing: 10) {
                fields
                bottomBar
            }
        case .popover:
            VStack(alignment: .leading, spacing: 16) {
                fields
                bottomBar
            }
            .padding(20)
        }
    }

    /// The sheet's height: its content, no more (finding F2). The system keeps it
    /// above the keyboard and shrinks it when there isn't room.
    private var sheetHeight: CGFloat {
        let measured = fieldsHeight + barHeight
        return measured > 0 ? measured.rounded(.up) : 220
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            if style != .inline { CaptureDestinationMenu(model: model) }
            titleEditor
            if let completion {
                completionList(completion)
            }
            if let notes = model.attachedNotes {
                attachedNotesMessage(notes)
            }
            if let failure = model.failure ?? model.workspaceFailure {
                failureMessage(failure)
                if failure.isAboutWorkspace {
                    DraftWorkspaceActions(model: model)
                }
            }
            if let problem = model.draftProblem {
                draftProblemMessage(problem)
            }
            if let hint = model.projectHint {
                projectHintMessage(hint)
            }
            if let hint = model.labelHint {
                projectHintMessage(hint)
            }
            chips
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Always as tall as its rows, as in the sheet's scroll view. A project's list row and
        // the popover pass their own height down, and the stack divided that between the title
        // and the chips: at the largest text sizes a title that wrapped squeezed the chips and
        // moved down by half of the height they lost.
        .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Title

    // Commit each edit before a delayed draft or highlighting callback can replace
    // the editor's newer text. Styling writes to local state do not count as keystrokes.
    private var editorText: Binding<AttributedString> {
        Binding(
            get: { text },
            set: { edited in
                text = edited
                textChanged(String(edited.characters))
            })
    }

    @ViewBuilder
    private var titleEditor: some View {
        #if os(macOS)
        if style == .inline {
            // In a selectable NSTableView row, updating an attributed TextEditor's
            // selection can re-enter layout through the table's accessibility children.
            // Keep the native field's caret independent of recognition updates.
            TextField(
                QuickAddPresentation(locale: locale).placeholder,
                text: Binding(
                    get: { inlineTitle },
                    set: { value in
                        guard model.inlineHeading != nil else { return }
                        textChanged(value)
                        inlineTitle = model.title
                    })
            )
            .onChange(of: model.title) { _, title in
                if model.inlineHeading != nil, inlineTitle != title { inlineTitle = title }
            }
            .textFieldStyle(.plain)
            .font(.title3.weight(.medium))
            .focused($isTitleFocused)
            .onSubmit { submit() }
            .onExitCommand { model.cancel() }
            .accessibilityLabel(Text("Task name", tableName: "QuickAdd"))
            .accessibilityIdentifier("quick-add-title")
        } else {
            attributedTitleEditor
        }
        #else
        attributedTitleEditor
        #endif
    }

    private var attributedTitleEditor: some View {
        TextEditor(text: editorText, selection: $selection)
            .font(.title3.weight(.medium))
            // Typed characters without attributes of their own take this colour.
            .foregroundStyle(Self.titleColor)
            .scrollContentBackground(.hidden)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            // On the text view's own frame, before the minimum height below: the
            // placeholder starts where the text view draws its first character (issue #310).
            .overlay(alignment: .topLeading) {
                if text.characters.isEmpty {
                    Text(verbatim: QuickAddPresentation(locale: locale).placeholder)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(Color.readablePrompt)
                        .padding(.top, Self.placeholderInsets.top)
                        .padding(.leading, Self.placeholderInsets.leading)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            // At the top of the line's minimum height, never centred in it: a text view
            // shorter than the minimum (the Mac's, and the iPhone's at the largest text
            // sizes) was centred while the placeholder sat at the top, so the insertion
            // point and the typed text were lower than "New task" (issue #310).
            .frame(minHeight: titleLineHeight, alignment: .topLeading)
            .focused($isTitleFocused)
            .submitLabel(.done)
            .onKeyPress(.downArrow) { moveCompletion(by: 1) }
            .onKeyPress(.upArrow) { moveCompletion(by: -1) }
            .onKeyPress(.return) { acceptHighlightedCompletion() }
            .onAppear { model.refreshLabels() }
            #if os(macOS)
            .onKeyPress(keys: QuickAddTabKey.keys) { tabPressed($0) }
            .onKeyPress(.escape) {
                if let completion {
                    dismissedCompletion = completion.range
                    return .handled
                }
                model.cancel()
                return .handled
            }
            #else
            .onKeyPress(.tab) { acceptHighlightedCompletion() }
            #endif
            .accessibilityLabel(Text("Task name", tableName: "QuickAdd"))
            .accessibilityIdentifier("quick-add-title")
    }

    /// Where the text view draws its first character, so the placeholder sits there: the
    /// text container's inset and the line fragment padding of `UITextView` (8 and 5) and
    /// of the Mac's `NSTextView` (0 and 5). `QuickAddTitleLayoutTests` checks them against
    /// the text view the title editor makes.
    static var placeholderInsets: EdgeInsets {
        #if os(iOS)
        EdgeInsets(top: 8, leading: 5, bottom: 0, trailing: 0)
        #else
        EdgeInsets(top: 0, leading: 5, bottom: 0, trailing: 0)
        #endif
    }

    /// The editor's text changed: keep the line in the model, one line only, and save on
    /// Return (``QuickAddLine/input(old:new:)``).
    private func textChanged(_ typed: String) {
        guard typed != model.title else { return }
        // Return or Tab while names are suggested chooses the highlighted one, when the
        // key reached the text view before ``acceptHighlightedCompletion()``.
        if let (caret, key) = Self.insertedKey(old: model.title, new: typed), key == "\n" || key == "\t",
            let completion = model.completion(caret: caret), completion.range != dismissedCompletion
        {
            let index = min(completionIndex, completion.items.count - 1)
            accept(completion.items[index], of: completion)
            return
        }
        #if os(macOS)
        // Tab reached the text view before ``tabPressed(_:)``: take the character out again.
        if let tab = QuickAddTabKey(NSApp.currentEvent),
            Self.insertedKey(old: model.title, new: typed)?.1 == "\t",
            let editor = NSApp.keyWindow?.firstResponder as? NSTextView
        {
            restyle()
            leaveTitle(editor, with: tab)
            return
        }
        #endif
        // The user typed: focus is where it belongs, never ask for it again.
        titleFocus.userTyped()
        let hadHighlight = !model.tokens.isEmpty
        let input = QuickAddLine.input(old: model.title, new: typed)
        model.title = input.line
        if input.line != typed || hadHighlight || !model.tokens.isEmpty {
            restyle()
        }
        if input.submits { submit() }
    }

    // MARK: - Suggestions

    /// What to suggest for the `@label` or `#project` under the insertion point; never in
    /// the Mac list's inline row, whose plain field has no insertion point to read.
    private var completion: QuickAddCompletion? {
        #if os(macOS)
        guard style != .inline else { return nil }
        #endif
        guard isTitleFocused, let caret = caretOffset(),
            let completion = model.completion(caret: caret), completion.range != dismissedCompletion
        else { return nil }
        return completion
    }

    /// The names that fit, below the line: a click or Return/Tab chooses one, ↑ and ↓
    /// move the highlight, Escape closes the list.
    private func completionList(_ completion: QuickAddCompletion) -> some View {
        let highlighted = min(completionIndex, completion.items.count - 1)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(completion.items.enumerated()), id: \.element.id) { index, item in
                Button {
                    accept(item, of: completion)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: completion.kind == .label ? "tag" : "folder")
                            .foregroundStyle(.secondary)
                        Text(verbatim: item.name)
                            .foregroundStyle(.primary)
                        if let detail = item.detail {
                            Text(verbatim: detail)
                                .foregroundStyle(.secondaryText)
                        }
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 8)
                    .frame(minHeight: ControlMetrics.height)
                    .background(
                        index == highlighted ? accent.dynamicColor(opacity: AccentSubtle.opacity) : Color.clear,
                        in: .rect(cornerRadius: 6)
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: item.detail.map { "\(item.name), \($0)" } ?? item.name))
                .accessibilityAddTraits(index == highlighted ? .isSelected : [])
                .accessibilityIdentifier("quick-add-suggestion-\(item.text)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("quick-add-suggestions")
        .onChange(of: completion.range) { _, _ in completionIndex = 0 }
    }

    private func moveCompletion(by step: Int) -> KeyPress.Result {
        guard let completion else { return .ignored }
        let count = completion.items.count
        completionIndex = (min(completionIndex, count - 1) + step + count) % count
        return .handled
    }

    private func acceptHighlightedCompletion() -> KeyPress.Result {
        guard let completion else { return .ignored }
        accept(completion.items[min(completionIndex, completion.items.count - 1)], of: completion)
        return .handled
    }

    #if os(macOS)
    /// Tab chooses the highlighted name. Without one, Tab and Shift-Tab leave the title.
    private func tabPressed(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .tab, acceptHighlightedCompletion() == .handled { return .handled }
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView,
            let tab = QuickAddTabKey(press.key, modifiers: press.modifiers, isComposing: editor.hasMarkedText())
        else { return .ignored }
        leaveTitle(editor, with: tab)
        return .handled
    }

    private func leaveTitle(_ editor: NSTextView, with tab: QuickAddTabKey) {
        // The keyboard leaves on purpose: never ask for it again.
        titleFocus.userTyped()
        tab.move(from: editor)
    }
    #endif

    /// Writes `item` in place of the typed reference and puts the insertion point after it.
    private func accept(_ item: QuickAddCompletion.Item, of completion: QuickAddCompletion) {
        titleFocus.userTyped()
        let end = model.accept(item, of: completion)
        let styled = styledLine(QuickAddEditorText(line: model.title, tokens: model.tokens))
        text = styled
        let caret = min(max(end, 0), styled.characters.count)
        selection = AttributedTextSelection(insertionPoint: styled.characters.index(styled.startIndex, offsetBy: caret))
        completionIndex = 0
        dismissedCompletion = nil
        isTitleFocused = true
    }

    /// The one character a keystroke inserted into `old` to make `new`, and where.
    private static func insertedKey(old: String, new: String) -> (Int, Character)? {
        let before = Array(old)
        let after = Array(new)
        guard after.count == before.count + 1 else { return nil }
        var index = 0
        while index < before.count, before[index] == after[index] { index += 1 }
        guard Array(after[(index + 1)...]) == Array(before[index...]) else { return nil }
        return (index, after[index])
    }

    /// Sets the editor's text from the model, with recognised words highlighted, when its
    /// characters or highlighted words differ (``QuickAddEditorText``). Other attributes
    /// don't count: on macOS the text view adds its typing attributes to typed text, and
    /// replacing the text because of them would lose the insertion point (issue #191).
    /// When the text is replaced, the insertion point keeps its place in the line. When only
    /// the highlights differ, the text is restyled in place and the whole selection stays:
    /// collapsed to its end, the next word was added to the selected text instead of replacing it.
    private func restyle() {
        #if os(macOS)
        guard style != .inline else { return }
        #endif
        let wanted = QuickAddEditorText(line: model.title, tokens: model.tokens)
        let shownLine = String(text.characters)
        let shown = QuickAddEditorText(line: shownLine, highlights: highlightedRanges(in: text))
        guard wanted.needsUpdate(from: shown) else { return }
        let offset = caretOffset()
        // Without an offset the selection is an empty set of ranges, and `transform` traps on that.
        if wanted.line == shownLine, offset != nil {
            text.transform(updating: &selection) { applyStyle(to: &$0, highlights: wanted.highlights) }
            return
        }
        let caret = QuickAddEditorText.caret(offset ?? shownLine.count, from: shownLine, to: wanted.line)
        let styled = styledLine(wanted)
        text = styled
        let index = styled.characters.index(
            styled.startIndex, offsetBy: min(max(caret, 0), styled.characters.count))
        selection = AttributedTextSelection(insertionPoint: index)
    }

    /// The title's colour: the platform's dynamic label colour, not a resolved one.
    private static var titleColor: Color {
        #if os(iOS)
        Color(uiColor: .label)
        #else
        Color(nsColor: .labelColor)
        #endif
    }

    /// The line as the editor shows it. Every character gets a foreground colour: the
    /// text view turns an `AttributedString` into attributed text in which characters
    /// without one are drawn black, whatever the appearance, so a title set by the model
    /// (a restored draft, a prefilled title) was black on the dark sheet (issue #269).
    /// The colour is the system's dynamic label colour (``titleColor``), which the text
    /// view resolves for the appearance and Increase Contrast as it draws; SwiftUI's
    /// `.primary` was resolved once without the dark appearance and drew typed titles
    /// black on the dark sheet too (iPhone Duo, build 20261210.433). Recognised words
    /// keep that colour on a background of the chosen accent at 14 %, a dynamic platform
    /// colour for the same reason, with the opacity in that colour (issue #291; design
    /// review Q-4): `.accentColor` is the asset catalog's system blue, not the chosen
    /// accent, and a colour made with `opacity(_:)` is SwiftUI's own again.
    private func styledLine(_ wanted: QuickAddEditorText) -> AttributedString {
        var line = AttributedString(wanted.line)
        applyStyle(to: &line, highlights: wanted.highlights)
        return line
    }

    /// Gives `line` the attributes of ``styledLine(_:)`` and no others. Keeps its characters.
    private func applyStyle(to line: inout AttributedString, highlights: [Range<Int>]) {
        line.setAttributes(AttributeContainer())
        line[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = Self.titleColor
        for range in highlights {
            let lower = line.characters.index(line.startIndex, offsetBy: range.lowerBound)
            let upper = line.characters.index(line.startIndex, offsetBy: range.upperBound)
            // The words keep the title's colour on the accent at 14 % (`accentSubtle`):
            // accent text on its own tint fell below 4.5:1 in dark mode (design review Q-4).
            line[lower..<upper][AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] =
                accent.dynamicColor(opacity: AccentSubtle.opacity)
        }
    }

    /// The characters of `text` that carry the highlight's background, counted in
    /// `Character`s.
    private func highlightedRanges(in text: AttributedString) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for (color, range) in text.runs[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self]
        where color != nil {
            let lower = text.characters.distance(from: text.startIndex, to: range.lowerBound)
            ranges.append(lower..<(lower + text.characters[range].count))
        }
        return ranges
    }

    /// Where the insertion point is in the line, counted in `Character`s; the end of
    /// the last selected range when text is selected.
    private func caretOffset() -> Int? {
        let index: AttributedString.Index
        switch selection.indices(in: text) {
        case let .insertionPoint(point):
            index = point
        case let .ranges(ranges):
            guard let last = ranges.ranges.last else { return nil }
            index = last.upperBound
        @unknown default:
            return nil
        }
        guard index >= text.startIndex, index <= text.endIndex else { return nil }
        return text.characters.distance(from: text.startIndex, to: index)
    }

    private func submit() {
        guard !changingServer else { return }
        guard model.canSave else {
            isTitleFocused = true
            return
        }
        Task {
            guard !changingServer else { return }
            // The model moves the new row in its own window only (`QuickAddModel.arrival`).
            if await model.save(), model.lastSaved != nil {
                TaskSounds.shared.play(.plus)
            }
        }
    }

    // MARK: - Cancel, target and Add

    @ViewBuilder
    private var bottomBar: some View {
        switch style {
        case .sheet:
            // Cancel and Add are two pieces of glass on one row, so they share a container.
            GlassEffectContainer(spacing: 12) { compactBottomBar }
        case .inline:
            compactBottomBar
        case .popover:
            HStack(spacing: 12) {
                targetMenu(wraps: false)
                Spacer(minLength: 8)
                cancelButton
                saveButton
            }
        }
    }

    /// Cancel, the target and Add, for the sheet and the inline form.
    private var compactBottomBar: some View {
        // One row while the target's whole name fits in it; otherwise (accessibility
        // text sizes, a long project name) the target gets a row of its own above
        // Cancel and Add, so its name is never cut (issue #270). VoiceOver reads the
        // rows top to bottom: target, Cancel, Add.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                cancelButton
                targetMenu(wraps: false)
                Spacer(minLength: 8)
                saveButton
            }
            VStack(alignment: .leading, spacing: 8) {
                targetMenu(wraps: true)
                HStack(spacing: 12) {
                    cancelButton
                    Spacer(minLength: 8)
                    saveButton
                }
            }
        }
    }

    @ViewBuilder
    private var cancelButton: some View {
        let button = Button(role: .cancel) {
            model.cancel()
        } label: {
            Label {
                Text("Cancel", tableName: "QuickAdd")
            } icon: {
                Image(systemName: "xmark")
            }
        }
        .keyboardShortcut(.cancelAction)
        .disabled(model.isSaving)
        .accessibilityIdentifier("quick-add-cancel")
        switch style {
        case .sheet:
            // The system's close look: a neutral × on glass, not the accent, which marks
            // Add as the one primary action (design review Q-5).
            button
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(Color.primary)
                .modifier(BarGlyphSize())
                // A symbol only (iPad pointer): the tooltip names it (audit F-20).
                .help(Text("Cancel", tableName: "QuickAdd"))
        case .popover, .inline:
            button
                .labelStyle(.titleOnly)
                .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var saveButton: some View {
        let button = Button(role: .confirm, action: submit) {
            Label {
                Text("Add", tableName: "QuickAdd")
            } icon: {
                if model.isSaving {
                    ProgressView()
                } else {
                    Image(systemName: "arrow.up")
                        .fontWeight(.semibold)
                }
            }
            .onAccentLabel()
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!model.canSave)
        .accessibilityIdentifier("quick-add-save")
        #if os(macOS)
        .background { commandReturn }
        #endif
        switch style {
        case .sheet:
            button
                .labelStyle(.iconOnly)
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .modifier(BarGlyphSize())
                .help(Text("Add", tableName: "QuickAdd"))
        case .popover, .inline:
            button
                .labelStyle(.titleOnly)
                .buttonStyle(.borderedProminent)
        }
    }

    #if os(macOS)
    /// ⌘↩ adds the task too, as it sends or saves a form in other Mac apps; it never reaches
    /// Task › Complete from here. A button has one shortcut and Add has Return, so this one
    /// has no picture and no accessibility element. With a blank title it puts the insertion
    /// point there. Between the rows of a project (``Style/inline``) only while its title has
    /// the keyboard: the list is in view then and can have it instead.
    private var commandReturn: some View {
        Button(action: submit) { Color.clear }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.isSaving || (style == .inline && !isTitleFocused))
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
    #endif

    /// Where the task goes: the Inbox or a project.
    /// `wraps`: the name may take as many lines as it needs, for the sheet's row of its
    /// own; otherwise it shares the bottom row and keeps to one line (two at
    /// accessibility sizes, in the Mac popover).
    private func targetMenu(wraps: Bool) -> some View {
        Menu {
            Picker(selection: $model.shownProject) {
                Label {
                    Text(verbatim: projectFallbackName)
                } icon: {
                    Image(systemName: "tray")
                }
                .tag(ShownProject?.none)
                ForEach(model.projectOptions) { row in
                    Label {
                        Text(verbatim: StructureNamePresentation.text(.project, row.project.name, locale: locale))
                    } icon: {
                        Image(systemName: row.depth == 0 ? "folder" : "folder.badge.minus")
                    }
                    // The project as this item shows it: the menu can be older than the last restore (issue #81).
                    .tag(ShownProject?.some(row.shown))
                }
            } label: {
                Text("Add to", tableName: "QuickAdd")
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.projectID == nil ? "tray" : "folder")
                    .foregroundStyle(.secondaryTextOnFill)
                Text(verbatim: targetName)
                    .foregroundStyle(.primary)
                    .lineLimit(wraps ? nil : (dynamicTypeSize.isAccessibilitySize ? 2 : 1))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: wraps)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(.secondaryTextOnFill)
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: ControlMetrics.height)
            .contentShape(.rect)
            #if os(macOS)
            // Otherwise the Mac makes a menu button of the symbol, the name and the chevron each.
            .accessibilityElement(children: .ignore)
            #endif
        }
        .menuStyle(.button)
        #if os(macOS)
        // Not borderless, which makes an `NSPopUpButton` of the menu. That one loses the label
        // below, for example when the form is enabled again after a change of server. VoiceOver
        // then read its own title and symbol, "Launch, move", without "Add to" (issue #59).
        .buttonStyle(.plain)
        #else
        .buttonStyle(.borderless)
        #endif
        .tint(Color.primary)
        .accessibilityLabel(Text("Add to: \(targetName)", tableName: "QuickAdd"))
        // Voice Control: the name as shown ("Inbox"), then the menu's title (issue #413).
        .accessibilityInputLabels([Text(verbatim: targetName), Text("Add to", tableName: "QuickAdd")])
        .accessibilityIdentifier("quick-add-target")
        // SwiftUI updates this menu while it is open, like the one above an open task
        // (`TaskDetailBreadcrumbMenu`). After a server restore a project in it would be the next owner's, and
        // look the same (issue #81). With other projects it is another menu, so an open one never offers
        // them: on the Mac it keeps the projects it was opened with, and on iPhone and iPad it closes.
        .id(model.projectOptions.map(\.shown))
    }

    /// The chosen project's name, or "Inbox". An encrypted name is its placeholder (issue #32).
    private var targetName: String {
        // A project that is gone (deleted, or no longer shared) is not the Inbox.
        // One that only the server's reading names may still arrive with the next sync.
        let isGone =
            model.projectID != nil && model.projectName == nil && model.projects.hasLoaded
            && !model.isRecognised(.project)
        guard !isGone else { return String(localized: "Project unavailable", table: "QuickAdd", locale: locale) }
        let project = StructureNamePresentation.text(.project, model.projectName, locale: locale) ?? projectFallbackName
        guard let section = model.draft.section else { return project }
        return project + " › " + StructureNamePresentation.text(.section, section.name, locale: locale)
    }

    /// "Inbox" for a task without a project, with or without a date, as the task detail's
    /// breadcrumb and the tray symbol say (design review Q-2; it said "No Project" with a
    /// date).
    private var projectFallbackName: String {
        String(localized: "Inbox", table: "QuickAdd", locale: locale)
    }

    // MARK: - Failure

    private func failureMessage(_ failure: QuickAddModel.Failure) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                if failure.needsAnotherTarget {
                    // Also shown before any save, so it doesn't say that one failed.
                    Text(verbatim: failureDetail(failure))
                        .font(.subheadline.weight(.semibold))
                    Text("Your text is kept.", tableName: "QuickAdd")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                } else {
                    Text("Couldn't save the task", tableName: "QuickAdd")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: failureDetail(failure))
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                    Text("Your text is kept. Add tries again.", tableName: "QuickAdd")
                        .font(.subheadline)
                        .foregroundStyle(.secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(StatusTint(.attention))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("quick-add-error")
    }

    // MARK: - The stored draft

    /// What is wrong with the draft kept on the device (issue #39): a quiet line below the
    /// title with Retry and, for a draft that can't be read, Discard. Typing and Add
    /// keep working.
    private func draftProblemMessage(_ problem: QuickAddDraftProblem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: draftProblemText(problem))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(StatusTint(.attention))
            }
            .font(.footnote)
            .foregroundStyle(.secondaryText)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("quick-add-draft-problem")
            // Side by side, or below each other when the text is large.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { draftProblemActions(problem) }
                VStack(alignment: .leading, spacing: 0) { draftProblemActions(problem) }
            }
            .font(.footnote.weight(.semibold))
            .buttonStyle(.borderless)
        }
        .confirmationDialog(
            Text("Discard the earlier draft?", tableName: "QuickAdd"),
            isPresented: $isConfirmingEarlierDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                model.discardEarlierDraft()
            } label: {
                Text("Discard", tableName: "QuickAdd")
            }
            Button(role: .cancel) {
            } label: {
                Text("Cancel", tableName: "QuickAdd")
            }
        }
    }

    @ViewBuilder
    private func draftProblemActions(_ problem: QuickAddDraftProblem) -> some View {
        // A draft that only waits for its turn needs no retry.
        if problem != .earlierWaiting && problem != .sessionOnly {
            Button {
                model.retryDraft()
            } label: {
                Text("Retry", tableName: "QuickAdd")
                    .frame(minHeight: ControlMetrics.height)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("quick-add-draft-retry")
        }
        if problem == .unreadable || problem == .earlierWaiting {
            Button(role: .destructive) {
                isConfirmingEarlierDiscard = true
            } label: {
                Text("Discard Earlier Draft", tableName: "QuickAdd")
                    .frame(minHeight: ControlMetrics.height)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("quick-add-draft-discard")
        }
    }

    private func draftProblemText(_ problem: QuickAddDraftProblem) -> String {
        switch problem {
        case .unreadable:
            String(
                localized: "An earlier draft can't be read. It's kept until you discard it.", table: "QuickAdd",
                locale: locale)
        case .earlierWaiting:
            String(
                localized: "Your earlier draft can be read again. It opens after this task.", table: "QuickAdd",
                locale: locale)
        case .sessionOnly:
            String(localized: "This draft will be lost when your session ends.", table: "QuickAdd", locale: locale)
        case .notStored:
            String(
                localized: "This draft couldn't be stored on the device. Your text stays here while Dayline is open.",
                table: "QuickAdd", locale: locale)
        case .notRemoved:
            String(
                localized: "A finished draft couldn't be removed. It may appear again after a restart.",
                table: "QuickAdd", locale: locale)
        }
    }

    // MARK: - Attached notes

    /// Text for the task's notes that came with the title (the Mac's Services › New Task in
    /// Dayline, ``QuickAddModel/attachedNotes``): a quiet line under the title says where it
    /// goes, since Quick Add has no notes field, with a × that leaves it out.
    private func attachedNotesMessage(_ notes: QuickAddNotes) -> some View {
        let model = model
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Label {
                Text(verbatim: attachedNotesText(notes))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "note.text")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("quick-add-attached-notes")
            Button {
                model.removeAttachedNotes()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .frame(minWidth: ChipMetrics.clearWidth, minHeight: ChipMetrics.height)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Remove notes", tableName: "QuickAdd"))
            // A symbol only: the pointer's tooltip names it, as VoiceOver does (audit F-20).
            .help(Text("Remove notes", tableName: "QuickAdd"))
            .accessibilityIdentifier("quick-add-remove-attached-notes")
        }
        .font(.footnote)
        // 4.5:1 in both appearances, as the hints below it.
        .foregroundStyle(.secondaryText)
    }

    private func attachedNotesText(_ notes: QuickAddNotes) -> String {
        guard notes.wasShortened else {
            return String(localized: "The selected text goes into the task's notes.", table: "QuickAdd", locale: locale)
        }
        return String(
            localized: "The selected text goes into the task's notes, shortened: a note holds at most 64 KB.",
            table: "QuickAdd", locale: locale)
    }

    // MARK: - Project hint

    /// Why the line's `#name` set no project (issue #427); the words stay in the title.
    private func projectHintMessage(_ hint: QuickAddHint) -> some View {
        Label {
            Text(verbatim: projectHintText(hint))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: hint.reason.isAboutLabel ? "tag" : "number")
        }
        .font(.footnote)
        // 4.5:1 in both appearances, as the failure message above it.
        .foregroundStyle(.secondaryText)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(hint.reason.isAboutLabel ? "quick-add-label-hint" : "quick-add-project-hint")
    }

    private func projectHintText(_ hint: QuickAddHint) -> String {
        switch hint.reason {
        case .noProject:
            return String(localized: "No project matches “\(hint.text)”.", table: "QuickAdd", locale: locale)
        case let .severalProjects(names):
            let list = names.formatted(.list(type: .and).locale(locale))
            return String(
                localized: "“\(hint.text)” matches several projects: \(list).", table: "QuickAdd", locale: locale)
        case .severalReferences:
            return String(localized: "A task can be in one project only.", table: "QuickAdd", locale: locale)
        case let .viewOnly(name):
            let shown = StructureNamePresentation.text(.project, name, locale: locale)
            return String(
                localized: "You can only view “\(shown)”, not add tasks to it.", table: "QuickAdd", locale: locale)
        case .noLabel:
            return String(localized: "No label matches “\(hint.text)”.", table: "QuickAdd", locale: locale)
        case let .severalLabels(names):
            let list = names.formatted(.list(type: .and).locale(locale))
            return String(
                localized: "“\(hint.text)” matches several labels: \(list).", table: "QuickAdd", locale: locale)
        }
    }

    private func failureDetail(_ failure: QuickAddModel.Failure) -> String {
        switch failure {
        case let .error(error):
            ErrorPresentation(error, locale: locale).title
        case .otherWorkspace:
            String(localized: "This draft belongs to another workspace.", table: "Servers", locale: locale)
        case .workspaceUnavailable:
            String(localized: "Workspace no longer available", table: "Servers", locale: locale)
        case .sectionUnavailable:
            String(localized: "This section is unavailable. Choose another project or Inbox.", table: "QuickAdd", locale: locale)
        case .projectUnavailable:
            String(localized: "This project is unavailable. Choose another project or Inbox.", table: "QuickAdd", locale: locale)
        case .storage:
            StorageFailurePresentation.detail(locale: locale)
        case .conflict:
            String(localized: "The task can't be saved as it is.", table: "QuickAdd", locale: locale)
        }
    }

    private func failureText(_ failure: QuickAddModel.Failure) -> String {
        guard !failure.needsAnotherTarget else { return failureDetail(failure) }
        return String(localized: "Couldn't save the task", table: "QuickAdd", locale: locale) + ". "
            + failureDetail(failure)
    }

    // MARK: - Chips

    /// Date, Priority and Repeat, a recognised project, and Ramble when available, in rows
    /// that wrap: nothing is clipped at any text size. At accessibility text sizes they stand
    /// in one leading-aligned column, also where two narrow ones would fit side by side
    /// (audit AX5). `AnyLayout` switches between the two and keeps the chips' identity and
    /// state when the text size changes; `ViewThatFits` would build them twice.
    private var chips: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(QuickAddChipLayout(spacing: 8))
        return layout {
            dateChip
            if let deadline = model.draft.deadline {
                deadlineChip(deadline)
            }
            priorityChip
            repeatChip
            if model.isRecognised(.project) {
                recognisedProjectChip
            }
            if !model.labels.isEmpty {
                labelsChip
            }
            if model.showsRambleButton {
                rambleChip
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // The Deadline chip can go while its picker is open: No Deadline removes it, and so
        // does a server answer that reads the words otherwise.
        #if os(iOS)
        // On all chips, so the picker stays open then and gives the keyboard back.
        .sheet(
            isPresented: $isPickingDeadline, onDismiss: { isTitleFocused = true },
            content: {
                TaskDetailDeadlineSheet(deadline: model.draft.deadline, onPick: pickDeadline) {
                    isPickingDeadline = false
                }
            })
        #else
        // The popover goes with its chip. It must not open by itself with the next deadline.
        .onChange(of: model.draft.deadline == nil) { _, isGone in
            if isGone { isPickingDeadline = false }
        }
        #endif
    }

    /// A chip (``Chip`` of the design system, shared with the task detail, issue #318): a
    /// tinted capsule around `content`, never glass, with a × that clears `clearing`.
    private func chip<Content: View>(
        clearing option: QuickAddOption? = nil,
        tint: Color? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let model = model
        let clear = option.map { option in
            ChipClear(
                label: clearLabel(option), identifier: "quick-add-clear-\(option.rawValue)",
                action: { model.clear(option) })
        }
        return Chip(tint: tint, clear: clear, content: content)
    }

    /// The × button's VoiceOver label: "Keep “tomorrow” as text" for recognised words,
    /// otherwise what it removes.
    private func clearLabel(_ option: QuickAddOption) -> Text {
        if let words = model.recognisedWords(for: option) {
            return Text("Keep “\(words)” as text", tableName: "QuickAdd")
        }
        switch option {
        case .deadline:
            let name = String(localized: "Deadline", table: "TaskDetail", locale: locale)
            return Text("Remove \(name)", tableName: "TaskDetail")
        case .due: return Text("Remove due date", tableName: "QuickAdd")
        case .priority: return Text("Remove priority", tableName: "QuickAdd")
        case .project: return Text("Remove project", tableName: "QuickAdd")
        case .labels: return Text("Remove labels", tableName: "QuickAdd")
        case .recurrence: return Text("Remove repetition", tableName: "Repeat")
        }
    }

    /// VoiceOver: the chip's × as an action of the chip itself, as on the task detail's
    /// chips, so clearing needs no second stop (issue #413). The × stays a button too.
    @ViewBuilder
    private func clearActionButton(_ option: QuickAddOption?) -> some View {
        if let option {
            let model = model
            Button {
                model.clear(option)
            } label: {
                clearLabel(option)
            }
        }
    }

    /// Says which words set the option, for VoiceOver; the highlight shows it on screen.
    private func recognisedHint(_ option: QuickAddOption) -> Text {
        guard let words = model.recognisedWords(for: option) else { return Text(verbatim: "") }
        return Text("Recognised from “\(words)”", tableName: "QuickAdd")
    }

    private func chipLabel(_ title: Text, symbol: String, symbolStyle: some ShapeStyle) -> some View {
        ChipLabel(title: title, symbol: symbol, symbolStyle: symbolStyle)
    }

    /// `true` when the draft has a plan: a due date or Someday.
    private var hasPlan: Bool { model.due != nil || model.isSomeday }

    private var dateChip: some View {
        chip(clearing: hasPlan ? .due : nil, tint: hasPlan ? accent.dynamicColor : nil) {
            // The When picker (WP-37b, issue #121): Today, This Evening, Tomorrow, Weekend,
            // Next Week, Someday, a calendar, an optional time and No Date.
            Button {
                isPickingDate = true
            } label: {
                chipLabel(
                    dueText.map { Text(verbatim: $0) } ?? Text("Date", tableName: "QuickAdd"),
                    symbol: planSymbol,
                    symbolStyle: hasPlan ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondaryTextOnFill))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                dueText.map { Text("Due date: \($0)", tableName: "QuickAdd") }
                    ?? Text("Due date: none", tableName: "QuickAdd")
            )
            // Voice Control: the chip's text as shown ("Tomorrow"), or "Date" (issue #413).
            .accessibilityInputLabels(
                dueText.map { [Text(verbatim: $0), Text("Date", tableName: "QuickAdd")] }
                    ?? [Text("Date", tableName: "QuickAdd")]
            )
            .accessibilityHint(recognisedHint(.due))
            .accessibilityActions { clearActionButton(hasPlan ? .due : nil) }
            .accessibilityIdentifier("quick-add-date")
            .whenDraftPicker(isPresented: $isPickingDate, model: model)
        }
    }

    /// The plan as the task row would show it ("Today", "Tomorrow", a date), or the When
    /// choice's name for Someday and This Evening (issue #121). Today is the model's, from
    /// the account's day start on (issue #139).
    private var dueText: String? {
        if model.isSomeday { return WhenChoice.someday.localizedTitle(locale: locale) }
        guard let due = model.due else { return nil }
        if model.evening, due.local(in: calendar).date == model.today {
            return WhenChoice.thisEvening.localizedTitle(locale: locale)
        }
        return DuePresentation(due: due, now: model.dayNow, calendar: calendar, locale: locale).text
    }

    /// The chip's symbol: Someday's and This Evening's, else a calendar.
    private var planSymbol: String {
        if model.isSomeday { return WhenChoice.someday.symbolName }
        if model.evening { return WhenChoice.thisEvening.symbolName }
        return "calendar"
    }

    private func deadlineChip(_ day: CalendarDay) -> some View {
        let date = DuePresentation(due: .allDay(day), now: model.dayNow, calendar: calendar, locale: locale).text
        return chip(clearing: .deadline, tint: accent.dynamicColor) {
            Button {
                isPickingDeadline = true
            } label: {
                chipLabel(
                    Text("Deadline \(date)", tableName: "Timeline"),
                    symbol: DeadlinePresentation.symbolName, symbolStyle: .accentText)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Deadline \(date)", tableName: "Timeline"))
            .accessibilityHint(
                model.recognisedWords(for: .deadline) == nil
                    ? Text("Opens the deadline picker", tableName: "TaskDetail")
                    : recognisedHint(.deadline)
            )
            .accessibilityActions { clearActionButton(.deadline) }
            .accessibilityIdentifier("quick-add-deadline")
            #if os(macOS)
            .popover(isPresented: $isPickingDeadline, arrowEdge: .bottom) {
                DeadlinePopover(deadline: day, onPick: pickDeadline)
            }
            #endif
        }
    }

    private func pickDeadline(_ day: CalendarDay?) {
        isPickingDeadline = false
        model.setDeadline(day)
    }

    private var priorityChip: some View {
        let hasPriority = model.showsPriorityValue
        return chip(clearing: hasPriority ? .priority : nil, tint: hasPriority ? priorityColor : nil) {
            Menu {
                Picker(selection: $model.priority) {
                    ForEach(1...3, id: \.self) { level in
                        Label {
                            priorityName(level)
                        } icon: {
                            Image(systemName: "flag.fill")
                        }
                        .tag(level)
                    }
                    Label {
                        Text("No Priority", tableName: "QuickAdd")
                    } icon: {
                        Image(systemName: "flag.slash")
                    }
                    .tag(TaskItem.defaultPriority)
                } label: {
                    Text("Priority", tableName: "QuickAdd")
                }
                .pickerStyle(.inline)
            } label: {
                chipLabel(
                    hasPriority ? priorityName(model.priority) : Text("Priority", tableName: "QuickAdd"),
                    symbol: hasPriority ? "flag.fill" : "flag",
                    symbolStyle: hasPriority ? prioritySymbolStyle : AnyShapeStyle(.secondaryTextOnFill))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(hasPriority ? priorityName(model.priority) : Text("No Priority", tableName: "QuickAdd"))
            // Voice Control: the chip's text as shown, "Priority" while none is set (issue #413).
            .accessibilityInputLabels([
                hasPriority ? priorityName(model.priority) : Text("Priority", tableName: "QuickAdd")
            ])
            .accessibilityHint(recognisedHint(.priority))
            .accessibilityActions { clearActionButton(hasPriority ? .priority : nil) }
            .accessibilityIdentifier("quick-add-priority")
        }
    }

    /// P1 red, P2 orange (docs/ux-concept.md §4.4), P3 the accent the user chose. Always
    /// with words.
    private var priorityColor: Color {
        switch model.priority {
        case 1: .red
        case 2: PriorityTint.color(.orange, colorScheme: colorScheme)
        default: accent.dynamicColor
        }
    }

    /// The flag's colour: ``priorityColor``, with the accent in its text colour
    /// (`.accentText`, issue #413).
    private var prioritySymbolStyle: AnyShapeStyle {
        switch model.priority {
        case 1, 2: AnyShapeStyle(priorityColor)
        default: AnyShapeStyle(.accentText)
        }
    }

    /// "Priority 1" … "Priority 4" (docs/design.md: the server's own level names are
    /// unknown until the server answers).
    private func priorityName(_ level: Int) -> Text {
        Text("Priority \(level)", tableName: "QuickAdd")
    }

    private var hasRepeat: Bool { model.recurrence != nil }

    /// The Repeat chip (issue #312): the web app's presets from the due date (today without
    /// one), Custom… and Stop Repeating. A rule on an undated draft gives it the rule's
    /// first date; typed rules ("every Monday") set it as well.
    private var repeatChip: some View {
        let choices = model.repeatChoices
        let words = choices.words?.localizedText(locale: locale) ?? choices.stored ?? ""
        return chip(clearing: hasRepeat ? .recurrence : nil, tint: hasRepeat ? accent.dynamicColor : nil) {
            Menu {
                RepeatMenuItems(
                    choices: choices, onChoose: { model.setRepeat($0) }, onCustom: { isEditingCustomRepeat = true })
            } label: {
                chipLabel(
                    hasRepeat ? choices.valueText(locale: locale) : Text("Repeat", tableName: "Repeat"),
                    symbol: "repeat",
                    symbolStyle: hasRepeat ? AnyShapeStyle(.accentText) : AnyShapeStyle(.secondaryTextOnFill))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(
                hasRepeat ? Text("Repeat: \(words)", tableName: "Repeat") : Text("Repeat", tableName: "Repeat"))
            // Voice Control: the chip's text as shown ("Every week"), then "Repeat" (issue #413).
            .accessibilityInputLabels(
                hasRepeat
                    ? [choices.valueText(locale: locale), Text("Repeat", tableName: "Repeat")]
                    : [Text("Repeat", tableName: "Repeat")]
            )
            .accessibilityHint(recognisedHint(.recurrence))
            .accessibilityActions { clearActionButton(hasRepeat ? .recurrence : nil) }
            .accessibilityIdentifier("quick-add-repeat")
        }
        .sheet(isPresented: $isEditingCustomRepeat) {
            RepeatCustomEditor(initial: model.recurrence) { rule in
                isEditingCustomRepeat = false
                model.setRepeat(rule)
            } onCancel: {
                isEditingCustomRepeat = false
            }
        }
    }

    /// Shown only for a project that recognised words chose, so its × can keep the
    /// words as text; the target menu is where the project is picked by hand.
    private var recognisedProjectChip: some View {
        chip(clearing: .project, tint: accent.dynamicColor) {
            chipLabel(Text(verbatim: targetName), symbol: "folder", symbolStyle: .accentText)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Project: \(targetName)", tableName: "QuickAdd"))
                .accessibilityHint(recognisedHint(.project))
                .accessibilityIdentifier("quick-add-project")
        }
    }

    /// The labels the line's `@name` words set, by name.
    private var labelsChip: some View {
        let names = model.labels.map(\.name).formatted(.list(type: .and).locale(locale))
        return chip(clearing: .labels, tint: accent.dynamicColor) {
            chipLabel(Text(verbatim: names), symbol: "tag", symbolStyle: .accentText)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("Labels: \(names)", tableName: "QuickAdd"))
                .accessibilityHint(recognisedHint(.labels))
                .accessibilityIdentifier("quick-add-labels")
        }
    }

    /// Switches to Ramble: several tasks from one spoken or typed note (issue #11).
    private var rambleChip: some View {
        chip {
            Button {
                model.startRamble()
            } label: {
                chipLabel(Text("Ramble", tableName: "QuickAdd"), symbol: "waveform", symbolStyle: .secondary)
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text("Finds several tasks in one spoken or typed note", tableName: "Ramble"))
            .accessibilityIdentifier("quick-add-ramble")
        }
    }
}

/// The height of the target menu (docs/design.md, "Quick Add"; the chips' own sizes are
/// the design system's `ChipMetrics`): a 44 pt touch target on iPhone, a Mac-sized
/// control (about 28 pt, like a regular bordered button) in the Mac popover and the Quick
/// Entry panel (issue #191). A minimum, so larger text still grows it.
private enum ControlMetrics {
    #if os(macOS)
    static let height: CGFloat = 28
    #else
    static let height: CGFloat = 44
    #endif
}

/// The sheet's Cancel and Add circles stop growing at the largest non-accessibility text
/// size, as bar buttons do, so the target keeps room at AX5; VoiceOver and the Large
/// Content Viewer (long press) still name them.
private struct BarGlyphSize: ViewModifier {
    func body(content: Content) -> some View {
        content
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityShowsLargeContentViewer()
    }
}
