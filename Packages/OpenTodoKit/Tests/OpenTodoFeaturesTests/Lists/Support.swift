import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

typealias T = Fixtures.SampleTask
typealias P = Fixtures.SampleProject

/// The English sample dataset at the reference date, or an empty repository.
func makeRepository(empty: Bool = false) -> FixtureRepository {
    let data = empty ? FixtureDataset(projects: [], tasks: []) : Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects,
        tasks: data.tasks,
        calendar: Fixtures.referenceCalendar,
        now: { Fixtures.referenceDate }
    )
}

/// The models of one window on `repository`, already observing. Cancel the returned
/// task at the end of the test.
@MainActor
func makeLists(
    _ repository: FixtureRepository,
    toastDuration: Duration = .seconds(60)
) -> (TaskLists, Task<Void, Never>) {
    let lists = TaskLists(
        repository: repository, toastDuration: toastDuration, now: { Fixtures.referenceDate },
        calendar: Fixtures.referenceCalendar)
    let task = Task { await lists.run() }
    return (lists, task)
}

/// Waits until `condition` holds, polling, for at most `timeout`. Returns whether it held.
///
/// It returns as soon as the condition holds, so the limit only matters when a test fails.
/// It was 5 seconds until 2026-12-10, when a loaded CI Mac (both runners busy) missed it in
/// about 15 tests across unrelated suites at once (docs/workflow.md, "Step time limits").
@MainActor
func eventually(timeout: Duration = .seconds(20), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// Returns once the main actor answers promptly, or after a minute.
///
/// Testing starts all tests of the bundle together, and most of them run on the main actor. In that
/// rush every step of a test waits for a step of all the others. A window with a task detail needs
/// several steps until the task is there and more for its sections. On a busy CI Mac (2026-12-27)
/// that took longer than ``eventually(timeout:_:)`` allows, for the tests that had started first.
/// A suite that awaits this in its `init` opens its windows after the rush.
@MainActor
func rushIsOver() async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(60))
    var promptAnswers = 0
    while promptAnswers < 5, clock.now < deadline {
        let due = clock.now.advanced(by: .milliseconds(20))
        try? await Task.sleep(until: due, clock: clock)
        promptAnswers = clock.now - due < .milliseconds(100) ? promptAnswers + 1 : 0
    }
}

/// Lets pending stream deliveries run, then checks that `condition` still holds.
@MainActor
func staysTrue(for duration: Duration = .milliseconds(100), _ condition: @MainActor () -> Bool) async -> Bool {
    try? await Task.sleep(for: duration)
    return condition()
}

extension T {
    var en: TaskID { id(.english) }
}

extension P {
    var en: ProjectID { id(.english) }
}
