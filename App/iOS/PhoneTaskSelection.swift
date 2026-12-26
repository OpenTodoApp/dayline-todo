#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry var phoneTaskSelection: PhoneTaskSelection? = nil
    /// The bottom bar that draws Select mode's bar in place of its Add Task capsule (the
    /// wide layout's, ``SelectionBarSlot``); `nil` where the list draws the bar itself.
    @Entry var selectionBarSlot: SelectionBarSlot? = nil
}

/// How Select mode's bar takes the place of the Add Task bar (WP-18, docs/design.md
/// "Motion").
///
/// Beside the iPad's sidebar the Add Task capsule and the bar's buttons are glass of one
/// `GlassEffectContainer` (``SelectionBarSlot``): the capsule shares its glass with the
/// Schedule button, the one nearest its middle, so its glass splits into the four buttons,
/// and Done melts them back into it. On iPhone the tab bar and its Add Task accessory are the system's glass,
/// which a `glassEffectID` can't reach: the tab bar steps aside in the same animation as
/// the bar's buttons materialize. With Reduce Motion nothing grows or moves: the capsule
/// fades out and the buttons fade in.
enum SelectionBarMotion: Equatable {
    case morph
    case crossFade

    init(reduceMotion: Bool) {
        self = reduceMotion ? .crossFade : .morph
    }

    /// The glass IDs of the bar's buttons: Complete, Schedule, Move to Project and Delete.
    static let buttonGlassIDs = ["batch-complete", "batch-schedule", "batch-move", "batch-delete"]

    /// The Add Task capsule's glass: the Schedule button's when it morphs, one of its own
    /// with Reduce Motion, so the two only fade.
    var captureGlassID: String {
        switch self {
        case .morph: "batch-schedule"
        case .crossFade: "capture"
        }
    }

    var animation: Animation {
        switch self {
        case .morph: .smooth
        case .crossFade: .easeInOut(duration: 0.2)
        }
    }

    /// How a button without a partner comes and goes: out of the glass beside it, or by
    /// materializing in place.
    var glassTransition: GlassEffectTransition {
        switch self {
        case .morph: .matchedGeometry
        case .crossFade: .materialize
        }
    }
}

/// Select mode's bar, held for the bottom bar that draws it: beside the iPad's sidebar the
/// list's Add Task bar (``WideCaptureBar``), where it takes the capsule's place in one
/// glass container (audit E-15/H-6, WP-18). The list registers its selection while it is
/// on screen; the bar shows while that selection is active.
@MainActor
@Observable
final class SelectionBarSlot {
    fileprivate var content: SelectionBarContent?

    /// The bar to draw, while its list is in Select mode.
    var active: SelectionBarContent? {
        guard let content, content.selection.isActive else { return nil }
        return content
    }

    fileprivate func clear(_ selection: PhoneTaskSelection) {
        if content?.selection === selection { content = nil }
    }
}

/// What a ``SelectionBarSlot`` draws the bar from: the list's selection and its actions.
struct SelectionBarContent {
    let selection: PhoneTaskSelection
    let commands: () -> Set<BulkCommand>
    let onDone: () -> Void
    let onAction: (BulkCommand) -> Void
}

/// The glass container the selection bar's buttons join, the caller's: its namespace and
/// how a button comes and goes (``SelectionBarMotion``).
struct SelectionGlass {
    let namespace: Namespace.ID
    let transition: GlassEffectTransition
}

extension SelectionBarContent {
    /// The bar in the host's glass container. Built in the host's body, so the bar that
    /// leaves after Done keeps its last count ("1 selected") while it fades, instead of
    /// following the emptied selection ("Select Tasks").
    @MainActor
    func toolbar(glass: SelectionGlass) -> PhoneSelectionToolbar {
        PhoneSelectionToolbar(
            count: selection.ids.count, commands: commands(), isApplying: selection.isApplying, glass: glass,
            onDone: onDone, onAction: onAction)
    }
}

/// Select mode is on in a list below: the bars around it make way for the selection's own.
struct TaskSelectionActiveKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

extension View {
    /// Installs Select mode on one list with the task rows it currently shows.
    func phoneTaskSelection(lists: TaskLists, rows: [TaskItem]) -> some View {
        modifier(PhoneTaskSelectionModifier(lists: lists, rows: rows))
    }
}

private struct PhoneTaskSelectionModifier: ViewModifier {
    let lists: TaskLists
    let rows: [TaskItem]

    @State private var selection = PhoneTaskSelection()
    @State private var picker: Picker?
    @Namespace private var glass
    @Environment(\.calendar) private var calendar
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.selectionBarSlot) private var slot
    @AppStorage(WhenPreferences.weekendDayKey) private var weekend = WhenWeekendDay.default

    private enum Picker: Identifiable {
        case schedule
        /// With the projects from when it was opened, which a choice in it is about (issue #81).
        case project(ShownProjects)

        var id: BulkCommand {
            switch self {
            case .schedule: .when
            case .project: .move
            }
        }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.phoneTaskSelection, selection)
            .safeAreaBar(edge: .bottom, spacing: 0) {
                // Beside the iPad's sidebar the Add Task bar draws this bar (SelectionBarSlot).
                if slot == nil {
                    GlassEffectContainer(spacing: 8) {
                        if selection.isActive {
                            PhoneSelectionToolbar(
                                count: selection.ids.count, commands: selection.commands(in: lists.team.team),
                                isApplying: selection.isApplying,
                                glass: SelectionGlass(namespace: glass, transition: .materialize),
                                onDone: endSelection, onAction: choose)
                        }
                    }
                }
            }
            // One bar while selecting, its own: the tab bar and its Add Task accessory step
            // aside (audit E-15/H-6); beside the iPad's sidebar the Add Task bar draws this
            // bar in its capsule's place (SelectionBarSlot).
            .toolbarVisibility(selection.isActive ? .hidden : .automatic, for: .tabBar)
            .preference(key: TaskSelectionActiveKey.self, value: selection.isActive)
            .sheet(item: $picker, content: pickerView)
            .coversWindow(while: picker != nil)
            .onChange(of: rows, initial: true) { _, rows in selection.updateRows(rows) }
            .onChange(of: selection.isActive && !selection.isApplying ? selection.ids.count : nil) { _, count in
                if voiceOverEnabled, let count {
                    // Entered from the "…" menu, nothing is selected yet.
                    let text =
                        count == 0
                        ? String(localized: "Select Tasks", table: "PhoneSelection")
                        : String(localized: "\(count) selected", table: "PhoneSelection")
                    AccessibilityNotification.Announcement(text).post()
                }
            }
            .onAppear {
                slot?.content = SelectionBarContent(
                    selection: selection, commands: { selection.commands(in: lists.team.team) },
                    onDone: endSelection, onAction: choose)
            }
            .onDisappear {
                selection.end()
                slot?.clear(selection)
                picker = nil
            }
    }

    private var motion: SelectionBarMotion {
        SelectionBarMotion(reduceMotion: reduceMotion)
    }

    /// Done: the bar goes as it came (``SelectionBarMotion``).
    private func endSelection() {
        withAnimation(motion.animation) { selection.end() }
    }

    private func choose(_ command: BulkCommand) {
        guard selection.commands(in: lists.team.team).contains(command) else { return }
        switch command {
        case .complete:
            perform(.complete) { await lists.completeAll($0) }
        case .when:
            picker = .schedule
        case .move:
            picker = .project(lists.projects.shownNow)
        case .delete:
            perform(.delete) { await lists.deleteAll($0) }
        case .reopen, .priority:
            break
        }
    }

    @ViewBuilder
    private func pickerView(_ item: Picker) -> some View {
        switch item {
        case .schedule:
            WhenPickerView(mode: .tasks(selection.selection.openTasks), style: .sheet) { choice, time in
                picker = nil
                perform(.when) {
                    await lists.applyWhenToAll(choice, time: time, to: $0, calendar: calendar, weekend: weekend)
                }
            } onCancel: {
                picker = nil
            }
            .whenSheetPresentation()
        case let .project(shown):
            TaskRowMoveSheet(
                lists: lists, shown: shown, current: selection.selection.sharedProject,
                canMoveTo: lists.acceptsDrop(in:)
            ) { target in
                picker = nil
                guard lists.acceptsDrop(in: target?.id) else { return }
                perform(.move) { await lists.moveAll($0, to: target) }
            } onCancel: {
                picker = nil
            }
        }
    }

    private func perform(_ command: BulkCommand, action: @escaping @MainActor ([TaskItem]) async -> BulkOutcome) {
        guard let batch = selection.start(command, in: lists.team.team) else { return }
        Task {
            _ = await action(batch.tasks)
            withAnimation(motion.animation) { selection.finish() }
        }
    }
}

/// A row's long-press menu and VoiceOver actions use the same entry into Select mode.
struct PhoneSelectTaskButton: View {
    let taskID: TaskID
    @Environment(\.phoneTaskSelection) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let selection {
            Button {
                withAnimation(SelectionBarMotion(reduceMotion: reduceMotion).animation) {
                    selection.begin()
                    selection.toggle(taskID)
                }
            } label: {
                Label {
                    Text("Select", tableName: "PhoneSelection")
                } icon: {
                    Image(systemName: "checkmark.circle")
                }
            }
            .disabled(selection.isApplying)
            .accessibilityIdentifier("batch-select")
        }
    }
}

/// Select in a list's "…" menu, as in Mail and Reminders: Select mode with nothing
/// selected yet. Off while the list shows no task and while Select mode is on.
struct PhoneSelectTasksButton: View {
    @Environment(\.phoneTaskSelection) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(SelectionBarMotion(reduceMotion: reduceMotion).animation) {
                selection?.begin()
            }
        } label: {
            Label {
                Text("Select", tableName: "PhoneSelection")
            } icon: {
                Image(systemName: "checkmark.circle")
            }
        }
        .disabled(selection?.canBegin != true)
        .accessibilityIdentifier("list-select")
    }
}

/// A separate bottom bar keeps the actions reachable as the list scrolls. Its symbols
/// stay compact at AX5 and each has a title in the large content viewer and VoiceOver.
/// With nothing selected (Select from the "…" menu) the count reads "Select Tasks".
///
/// With `glass` its buttons are glass of the caller's container, where they come and go
/// with the bar they replace (``SelectionBarMotion``); without, of a container of its own.
struct PhoneSelectionToolbar: View {
    let count: Int
    let commands: Set<BulkCommand>
    var isApplying = false
    var glass: SelectionGlass?
    let onDone: () -> Void
    let onAction: (BulkCommand) -> Void

    var body: some View {
        VStack(spacing: 4) {
            // One line when the count and Done fit side by side; otherwise the count takes
            // its own line, so a word isn't broken to make room for Done ("ausge-wählt"
            // at the largest text sizes, docs/design.md "Whole words").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityIdentifier("batch-selection-count")
                    done
                }
                VStack(spacing: 0) {
                    Text(verbatim: title)
                        .keepsWordsWhole(title)
                        .font(.subheadline.weight(.semibold))
                        .accessibilityIdentifier("batch-selection-count")
                    done
                }
            }
            if glass != nil {
                actions
            } else {
                GlassEffectContainer(spacing: 8) { actions }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            action(.complete, Text("Complete", tableName: "RowActions"), "checkmark", id: "complete")
            action(.when, Text("Schedule", tableName: "RowActions"), "calendar", id: "schedule")
            action(.move, Text("Move to Project", tableName: "RowActions"), "folder", id: "move")
            action(.delete, Text("Delete", tableName: "TaskTrees"), "trash", id: "delete", role: .destructive)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// "3 selected", or "Select Tasks" while nothing is selected yet (entered from the "…" menu).
    private var title: String {
        count == 0
            ? String(localized: "Select Tasks", table: "PhoneSelection")
            : String(localized: "\(count) selected", table: "PhoneSelection")
    }

    private var done: some View {
        Button(action: onDone) {
            Text("Done", tableName: "PhoneSelection")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
                .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(isApplying)
        .accessibilityIdentifier("batch-done")
    }

    private func action(
        _ command: BulkCommand, _ title: Text, _ symbol: String, id: String, role: ButtonRole? = nil
    ) -> some View {
        Button(role: role) {
            onAction(command)
        } label: {
            Label {
                title
            } icon: {
                Image(systemName: symbol)
            }
            .labelStyle(.iconOnly)
            .frame(minWidth: CompletionButton.minimumHitSize, minHeight: CompletionButton.minimumHitSize)
        }
        .buttonStyle(.glass)
        .modifier(SelectionButtonGlass(id: "batch-\(id)", glass: glass))
        .disabled(!commands.contains(command))
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer {
            Label {
                title
            } icon: {
                Image(systemName: symbol)
            }
        }
        .accessibilityIdentifier("batch-\(id)")
    }
}

/// A selection bar button's place in the caller's glass container (``SelectionGlass``).
private struct SelectionButtonGlass: ViewModifier {
    let id: String
    let glass: SelectionGlass?

    func body(content: Content) -> some View {
        if let glass {
            content
                .glassEffectID(id, in: glass.namespace)
                .glassEffectTransition(glass.transition)
        } else {
            content
        }
    }
}
#endif
