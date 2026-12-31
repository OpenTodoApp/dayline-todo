import SwiftUI
import os

/// The signpost of opening Quick Add, for Instruments and the performance tests
/// (docs/workflow.md, "Performance"), in the subsystem and category of ``LaunchSignpost``.
///
/// One interval, `QuickAddToEditor`, for the iPhone's sheet and the Mac's popover: from
/// the moment Quick Add is asked for (the model's `isPresented` turns `true`: the Add Task
/// control, ⌘N, a day's Add button) until its title field has the keyboard focus, so that
/// typed text arrives. A Quick Add that closes before it was focused ends the interval
/// too. The Mac's Quick Entry panel is its own window and is not measured.
///
/// On the Mac the popover's text view does not always report its focus
/// (``QuickAddTitleFocus``); the interval then ends only when Quick Add closes, and that
/// run is not a measurement. `PerformanceTests.testOpenQuickAdd` measures the iPhone.
///
/// The name carries no data: nothing about the account or the draft is logged.
@MainActor
final class QuickAddSignpost {
    static let shared = QuickAddSignpost()

    enum Outcome {
        case focused
        case dismissed
    }

    /// Also in Tests/OpenTodoUITests/PerformanceTests.swift (`PerformanceRun`).
    static let name: StaticString = "QuickAddToEditor"

    private static let signposter = OSSignposter(
        subsystem: LaunchSignpost.subsystem, category: LaunchSignpost.category)
    private var opening: OSSignpostIntervalState?

    /// Quick Add was asked for. A second call before the first ended keeps the first.
    func requested() {
        guard opening == nil else { return }
        opening = Self.signposter.beginInterval(Self.name)
    }

    /// The title field has the keyboard focus, or Quick Add closed without it.
    @discardableResult
    func finished(_ outcome: Outcome) -> Outcome? {
        guard let state = opening else { return nil }
        opening = nil
        switch outcome {
        case .focused:
            Self.signposter.endInterval(Self.name, state, "outcome=focused")
        case .dismissed:
            Self.signposter.endInterval(Self.name, state, "outcome=dismissed")
        }
        return outcome
    }
}

extension View {
    /// Begins ``QuickAddSignpost`` when `isPresented` turns `true` and ends it when it
    /// turns `false` before the title field was focused.
    func quickAddSignpost(isPresented: Bool) -> some View {
        onChange(of: isPresented) { _, isPresented in
            if isPresented {
                QuickAddSignpost.shared.requested()
            } else {
                QuickAddSignpost.shared.finished(.dismissed)
            }
        }
    }
}
