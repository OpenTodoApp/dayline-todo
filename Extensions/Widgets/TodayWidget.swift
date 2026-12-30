import AppIntents
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
import WidgetKit

/// Today on the Home Screen, the Lock Screen (iPhone), the desktop and Notification Center
/// (Mac), with a completion circle per task (WP-51).
///
/// What it shows is ``WidgetTodayContent`` (tested on Linux) from the app's latest state
/// and the completions still queued, planned by ``WidgetTodayTimeline``. The completions are
/// read from their own folder, never from a share (audit R7). A state of an account that
/// signed out on this device, or whose account cannot be verified, reads as signed out: no
/// title of it is drawn, also when the app could not write over it yet
/// (``SharedContainer/readState()``, audit 6). The app reloads the widget whenever its Today
/// list changes; the timeline itself adds an entry at each of the account's next day starts
/// the state covers (a week), when tasks turn overdue and the day's tasks join without new
/// data, and one for the day after, when the widget begins to say that it is too old. What
/// could not be read now (before the first unlock) is read again after a while.
///
/// "Edit Widget" sets each widget to Today, the Inbox or a project, and to smaller text and closer rows
/// (``TodayWidgetConfiguration``, issue #128). The kind is the one the widget had before there was a
/// choice, so one that is already there stays, and shows Today in the standard style.
struct TodayWidget: Widget {
    static let kind = TodayWidgetConfiguration.kind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind, intent: TodayWidgetConfiguration.self, provider: TodayProvider()
        ) { entry in
            TodayWidgetView(entry: entry)
        }
        .configurationDisplayName(Text("Today", tableName: "Widgets"))
        .description(
            Text("Shows today's tasks, the Inbox or a project, and lets you complete tasks.", tableName: "Widgets"))
        .supportedFamilies(Self.families)
    }

    private static var families: [WidgetFamily] {
        #if os(iOS)
        [.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular]
        #else
        [.systemSmall, .systemMedium, .systemLarge]
        #endif
    }
}

struct TodayEntry: TimelineEntry {
    let date: Date
    let content: WidgetTodayContent
    var style = TodayWidgetStyle.standard
}

struct TodayProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> TodayEntry {
        TodayEntry(date: Date(), content: .placeholder)
    }

    func snapshot(for configuration: TodayWidgetConfiguration, in context: Context) async -> TodayEntry {
        if context.isPreview { return TodayEntry(date: Date(), content: .placeholder) }
        let first = Self.timeline(for: configuration, at: Date()).entries[0]
        return TodayEntry(date: first.date, content: first.content, style: configuration.style)
    }

    func timeline(for configuration: TodayWidgetConfiguration, in context: Context) async -> Timeline<TodayEntry> {
        let timeline = Self.timeline(for: configuration, at: Date())
        let style = configuration.style
        let entries = timeline.entries.map { TodayEntry(date: $0.date, content: $0.content, style: style) }
        let policy: TimelineReloadPolicy =
            switch timeline.reload {
            case .atEnd: .atEnd
            // Signed out (also an account that signed out while its state is still stored)
            // or nothing from the app yet: the app reloads the widget when that changes.
            case .never: .never
            // The state or the queue could not be read now (before the first unlock after a
            // restart): read again later, not only when the app writes (audit R7).
            case let .after(date): .after(date)
            }
        return Timeline(entries: entries, policy: policy)
    }

    /// The state, or the list the widget is set to, and the widget's own completions, read once for the
    /// whole timeline. No share is opened for what the widget checked off (audit R7).
    private static func timeline(for configuration: TodayWidgetConfiguration, at now: Date) -> WidgetTodayTimeline {
        let calendar = Calendar.autoupdatingCurrent
        switch configuration.chosen {
        case .today: return .read(from: AppGroup.container, now: now, calendar: calendar)
        case let .list(id): return .read(list: id, from: AppGroup.container, now: now, calendar: calendar)
        case .unknown: return .unreadableList(at: now)
        }
    }
}

extension WidgetTodayContent {
    /// The gallery's and the system's placeholder (the system draws it redacted): invented
    /// rows in the widget's language (December 2026 audit, G-4), the first two with a
    /// priority, as the circles show it.
    static var placeholder: WidgetTodayContent {
        let samples: [(title: String, priority: Int)] = [
            (String(localized: "Plan the week", table: "Widgets", comment: "An invented task in the widget gallery."), 1),
            (String(localized: "Call the plumber", table: "Widgets", comment: "An invented task in the widget gallery."), 2),
            (String(localized: "Buy milk", table: "Widgets", comment: "An invented task in the widget gallery."), TaskItem.defaultPriority),
            (String(localized: "Water the plants", table: "Widgets", comment: "An invented task in the widget gallery."), TaskItem.defaultPriority),
        ]
        let rows = samples.enumerated().map { index, sample in
            Row(
                id: TaskID("placeholder-\(index)"), title: sample.title, due: nil, deadline: nil, isOverdue: false,
                isEvening: false, priority: sample.priority, isCompleted: false, canComplete: true)
        }
        return WidgetTodayContent(status: .ready, rows: rows, openCount: rows.count, updatedAt: nil)
    }
}

// MARK: - Views

struct TodayWidgetView: View {
    let entry: TodayEntry

    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.widgetFamily) private var family
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            switch family {
            #if os(iOS)
            case .accessoryRectangular:
                TodayAccessoryView(content: entry.content, date: entry.date)
            #endif
            default:
                TodayWidgetContentView(
                    content: entry.content, date: entry.date, size: size, style: entry.style
                ) { row, circle in
                    // Only a task the widget can complete gets here, or one completed here
                    // that the app has not taken in yet. The account the row was drawn for
                    // goes with it (issue #60). Never the stored value of an encrypted title
                    // (``TaskTitlePresentation``).
                    if row.isCompleted {
                        Button(intent: ReopenTaskWidgetIntent(row: row, account: entry.content.account)) {
                            circle
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(actionLabel(row))
                    } else {
                        Button(intent: CompleteTaskWidgetIntent(row: row, account: entry.content.account)) {
                            circle
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(actionLabel(row))
                    }
                }
            }
        }
        // The extension has no accent colour of its own, so the tint was the system's blue. The one
        // chosen in the app's settings stays in the app: the widget has the default, Iris.
        .tint(AccentColorChoice.default.textDynamicColor)
        .widgetURL(entry.content.link.url)
        .containerBackground(.background, for: .widget)
    }

    /// What VoiceOver says for a row's circle: without the title while the system hides
    /// private content, and never the stored value of an encrypted one
    /// (``TaskTitlePresentation``).
    private func actionLabel(_ row: WidgetTodayContent.Row) -> Text {
        if row.isCompleted {
            if redactionReasons.contains(.privacy) { return Text("Reopen Task", tableName: "Widgets") }
            let title = TaskTitlePresentation.text(row.title, locale: locale)
            return Text("Mark “\(title)” as not done", tableName: "Widgets")
        }
        if redactionReasons.contains(.privacy) { return Text("Complete Task", tableName: "Widgets") }
        return Text(
            "Complete “\(TaskTitlePresentation.text(row.title, locale: locale))”", tableName: "Widgets")
    }

    /// The Home Screen, desktop and Notification Center sizes.
    private var size: TodayWidgetSize {
        switch family {
        case .systemSmall: .small
        case .systemLarge: .large
        default: .medium
        }
    }
}

#if os(iOS)
/// The Lock Screen: Today's count, or that of the list the widget is set to, and the first open task.
private struct TodayAccessoryView: View {
    let content: WidgetTodayContent
    let date: Date

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: content.source.symbolName)
                TodayWidgetName(source: content.source)
                    .lineLimit(content.source == .today ? nil : 1)
                    // A list's own name hides with private content, "Today" never does.
                    .privacySensitive(content.source != .today)
                if let count = content.headingCount {
                    Text(count, format: .number)
                        .layoutPriority(1)
                        .privacySensitive(content.status == .withheld)
                }
            }
            .font(.headline)
            .widgetAccentable()
            switch content.status {
            case .ready:
                // Three lines in all: the age takes one of the title's.
                if let first = content.rows.first(where: { !$0.isCompleted }) {
                    Text(taskTitle: first.title, locale: locale)
                        .lineLimit(content.freshness == .current ? 2 : 1)
                        .privacySensitive()
                } else if content.freshness != .outdated {
                    Text(verbatim: content.source.emptyTitle(locale: locale))
                        .lineLimit(content.freshness == .current ? 2 : 1)
                }
                TodayWidgetAge(content: content, date: date)
            // Withheld too (issue #81): an account is signed in, but its tasks stay in the app.
            case .signedOut, .withheld, .notReady, .otherAccount, .gone:
                // Whole, in smaller text styles where it takes them: the end says what to do.
                let message = TodayWidgetWords(content.message() ?? "").fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .vertical) {
                    message
                    message.font(.footnote)
                    message.font(.caption2)
                    Text(verbatim: content.message() ?? "").font(.caption2).lineLimit(3)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
