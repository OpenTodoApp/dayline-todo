import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

#if canImport(Darwin)
import Darwin
#endif

// Audit R7: what the Today widget's timeline costs with an empty queue and with 500 large
// shares waiting. In the normal suite a handful of shares checks that the measured paths agree;
// with DAYLINE_R7_BENCH=1 the audit workload runs and prints its numbers ("R7 widget …").
// Run one scenario per process (`--filter`), so the peak of one does not hide another's:
//
//     DAYLINE_R7_BENCH=1 swift test --package-path Packages/OpenTodoKit -j 2 \
//         --filter 'WidgetFootprintBenchmarks/timelineLargeShares\b'
//
// The "before" scenarios run what the widget did before R7 on the queue as a build before R7
// left it (every command in `queue/`); the others run ``WidgetTodayTimeline/read(from:now:calendar:)``.
//
// Synthetic data only. SwiftPM Debug on a Mac: compare runs of the same machine, never with a
// device or a Release build.

/// Increase in the process's resident high-water mark, in bytes on Darwin. An earlier
/// peak (including test setup) can mask allocations. Run each scenario in a fresh process.
private struct FootprintProbe {
    private var start: UInt64 = 0

    private static func maximumRSS() -> UInt64 {
        #if canImport(Darwin)
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        return UInt64(max(0, usage.ru_maxrss))
        #else
        return 0
        #endif
    }

    mutating func reset() { start = Self.maximumRSS() }

    var peakIncrease: UInt64 {
        let peak = Self.maximumRSS()
        return peak > start ? peak - start : 0
    }
}

/// Elapsed times of repeated runs.
struct Timings {
    var samples: [Duration] = []

    var median: Duration {
        let sorted = samples.sorted()
        return sorted.isEmpty ? .zero : sorted[sorted.count / 2]
    }

    static func milliseconds(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        let value = Double(seconds) * 1_000 + Double(attoseconds) / 1e15
        return String(format: "%.2f ms", value)
    }

    var summary: String {
        "first \(Self.milliseconds(samples.first ?? .zero)), median \(Self.milliseconds(median)) of \(samples.count)"
    }
}

func megabytes(_ bytes: UInt64) -> String {
    String(format: "%.1f MB", Double(bytes) / 1_048_576)
}

@Suite("Widget timeline cost (audit R7)", .serialized)
struct WidgetFootprintBenchmarks {
    static let isBenchmark = ProcessInfo.processInfo.environment["DAYLINE_R7_BENCH"] == "1"
    static let account = "bench-account"
    /// The audit workload: 500 shares of the largest note a share keeps
    /// (``SharedTaskDraft/maximumNotesBytes``), and a full title.
    static let shareCount = isBenchmark ? 500 : 6
    static let repetitions = isBenchmark ? 5 : 1

    /// Where the widget's completions are.
    enum Layout {
        /// In `queue/` with the shares, as a build before R7 queued them.
        case earlierBuild
        /// In `widget-changes/`, and `queue/` recorded as free of them
        /// (``SharedContainer/moveLegacyCompletions()``).
        case moved
    }

    /// A Today of 50 tasks for ``account``, three of them completed in the widget.
    static func fill(_ container: SharedContainer, shares: Int, layout: Layout) throws -> [TaskID] {
        let items = (0..<TodaySnapshot.maximumItemCount).map { index in
            item(TaskID("bench-task-\(index)"), due: CalendarDay(referenceNow, in: utcCalendar))
        }
        let today = TodaySnapshot(generatedAt: referenceNow, items: items, totalCount: items.count + 12)
        try container.writeState(SharedTodayState(account: SharedAccount(id: account), today: today))
        func add(_ command: ExtensionCommand) throws {
            switch layout {
            case .earlierBuild: try container.write(ExtensionCoder.encode(command), to: container.queueFile(command.id))
            case .moved: try container.enqueue(command)
            }
        }
        let completed = items.prefix(3).map(\.id)
        for (index, task) in completed.enumerated() {
            let command = ExtensionCommand(
                id: CommandID("bench-complete-\(index)"), accountID: account, action: .complete(task),
                issuedAt: referenceNow.addingTimeInterval(Double(index)), source: .widget)
            try add(command)
        }
        // One note shared by every share in memory, so filling the queue does not itself
        // raise the footprint the timeline is measured against.
        let notes = String(repeating: "Synthetic shared text. ", count: SharedTaskDraft.maximumNotesBytes / 23)
        let title = String(repeating: "T", count: SharedTaskDraft.maximumTitleLength)
        for index in 0..<shares {
            try add(
                ExtensionCommand(
                    id: CommandID("bench-share-\(index)"), accountID: account,
                    action: .create(taskID: TaskID("bench-shared-\(index)"), title: title, notes: notes),
                    issuedAt: referenceNow.addingTimeInterval(Double(10 + index)), source: .share))
        }
        if layout == .moved { #expect(container.moveLegacyCompletions()) }
        return completed
    }

    /// What `TodayProvider.getTimeline` did before R7: the state, every queued command, an
    /// entry per day.
    static func timelineBefore(_ container: SharedContainer) -> [WidgetTodayContent] {
        let state = container.readState()
        let dates = WidgetTodayContent.timelineDates(state: state, now: referenceNow, calendar: utcCalendar)
        let queued = container.queuedCommands()
        return dates.map { WidgetTodayContent.make(state: state, queued: queued, now: $0, calendar: utcCalendar) }
    }

    /// What `TodayProvider.getTimeline` does since R7.
    static func timeline(_ container: SharedContainer) -> [WidgetTodayContent] {
        let timeline = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: utcCalendar)
        #expect(timeline.reload == .atEnd)
        return timeline.entries.map(\.content)
    }

    static func measure(
        _ label: String, shares: Int, layout: Layout, _ timeline: (SharedContainer) -> [WidgetTodayContent]
    ) throws -> [WidgetTodayContent] {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let completed = try fill(temporary.container, shares: shares, layout: layout)
        var probe = FootprintProbe()
        var timings = Timings()
        var peak: UInt64 = 0
        var result: [WidgetTodayContent] = []
        for run in 0..<repetitions {
            if run == 0 { probe.reset() }
            let started = ContinuousClock.now
            result = timeline(temporary.container)
            timings.samples.append(ContinuousClock.now - started)
            if run == 0 { peak = probe.peakIncrease }
        }
        let checked = result.first?.rows.filter(\.isCompleted).map(\.id) ?? []
        #expect(checked == completed, "The widget's completions are shown in every scenario")
        if isBenchmark {
            print(
                "R7 widget \(label): shares \(shares), entries \(result.count), \(timings.summary), "
                    + "RSS high-water increase \(megabytes(peak))")
        }
        return result
    }

    @Test("Before R7, empty queue: the timeline reads the state and the queue")
    func timelineBeforeEmptyQueue() throws {
        _ = try Self.measure("before, empty queue", shares: 0, layout: .earlierBuild, Self.timelineBefore)
    }

    @Test("Before R7, large shares: every share is decoded for the completion overlay")
    func timelineBeforeLargeShares() throws {
        _ = try Self.measure(
            "before, large shares", shares: Self.shareCount, layout: .earlierBuild, Self.timelineBefore)
    }

    @Test("Empty queue: the state and the widget's completions")
    func timelineEmptyQueue() throws {
        let after = try Self.measure("after, empty queue", shares: 0, layout: .moved, Self.timeline)
        #expect(try after == Self.contents(shares: 0))
    }

    @Test("Large shares: no share is opened")
    func timelineLargeShares() throws {
        let after = try Self.measure("after, large shares", shares: Self.shareCount, layout: .moved, Self.timeline)
        #expect(try after == Self.contents(shares: Self.shareCount))
    }

    @Test("Large shares, before the app moved an earlier build's completions: shares are skipped by size")
    func timelineLargeSharesBeforeMove() throws {
        let after = try Self.measure(
            "after, large shares, not moved yet", shares: Self.shareCount, layout: .earlierBuild, Self.timeline)
        #expect(try after == Self.contents(shares: Self.shareCount))
    }

    /// What the widget showed before R7 for the same queue.
    static func contents(shares: Int) throws -> [WidgetTodayContent] {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        _ = try fill(temporary.container, shares: min(shares, 6), layout: .earlierBuild)
        return timelineBefore(temporary.container)
    }
}
