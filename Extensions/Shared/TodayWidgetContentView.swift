import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
import WidgetKit

/// The Today widget's Home Screen, desktop and Notification Center sizes.
enum TodayWidgetSize: String, CaseIterable, Sendable {
    case small, medium, large

    /// The most rows the size ever lists; fewer when they do not fit
    /// (``TodayWidgetContentView``).
    var mostRows: Int {
        switch self {
        case .small, .medium: 3
        case .large: 8
        }
    }
}

/// What the Today widget draws in its Home Screen, desktop and Notification Center sizes:
/// "Today" with the open count, the rows and "N more" (WP-51).
///
/// It lists as many rows as fit the widget's height at the current text size (issue #392):
/// the header shows the count. When at least one row fits, the remaining rows are
/// left out and counted in "N more". Before, a fixed number of rows per size could be
/// taller than the widget, which then cut off the header at the top and "N more" at the
/// bottom.
///
/// Text is never shrunk to fit (December 2026 audit, H-4): every line keeps its text size
/// and the lines it needs (`fixedSize(horizontal: false, vertical: true)`), and the layout
/// leaves out what does not fit instead, the least needed first: rows, the empty state's
/// symbol and words, the age, until only the header is left, which always fits
/// (``TodayWidgetHeader``). So what a candidate measures is what it draws, and nothing is
/// cut off at the widget's edges (TestFlight report TF-7, issue #38; `TodayWidgetLayoutTests`).
/// Only the sign-in and not-ready messages, which no smaller layout can say, end with as
/// much of their words as fits at the largest text sizes; VoiceOver reads them whole.
///
/// Withheld (issue #81) an account is signed in whose tasks stay in the app: Today's number
/// when the app may count (``WidgetTodayContent/withheldCount``), the way into the app, and
/// Add. Where the words do not fit beside a number, the header with the number stays.
///
/// A widget set to the Inbox or a project (issue #128) draws that list the same way, under its name.
/// When the list can't be shown, the widget says why and never draws another one.
///
/// Compiled into the widget extension, which draws it, and into the app, whose screen
/// snapshot tests draw it at the widget sizes (the extension itself hosts no tests). The
/// completion circle's button belongs to the extension (`CompleteTaskWidgetIntent`), so the
/// extension passes it in.
struct TodayWidgetContentView<CompleteButton: View>: View {
    let content: WidgetTodayContent
    let date: Date
    let size: TodayWidgetSize
    /// Where the "Widgets" strings are: the widget extension, which is the main bundle
    /// there.
    var bundle: Bundle = .main
    var calendar: Calendar = .autoupdatingCurrent
    /// The button around the circle of a task the widget can complete, or reopen while the
    /// app has not taken the completion in.
    @ViewBuilder let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    var body: some View {
        Group {
            switch content.status {
            case .withheld, .notReady, .signedOut, .otherAccount, .gone:
                message(content.message(bundle: bundle) ?? "", keepsHeader: content.shownCount != nil)
            case .ready where content.rows.isEmpty:
                ViewThatFits(in: .vertical) {
                    empty(showsSymbol: true)
                    empty(showsSymbol: false)
                    VStack(alignment: .leading, spacing: 6) {
                        header
                        age
                    }
                    header
                }
            case .ready:
                // The first list that fits the height: the most rows first, then one row
                // fewer each time, then the header alone, which already reports the full
                // count (#38).
                ViewThatFits(in: .vertical) {
                    ForEach(rowCounts, id: \.self) { count in
                        list(rows: count)
                    }
                    header
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The numbers of rows to try, the most first.
    private var rowCounts: [Int] {
        Array((0...min(size.mostRows, content.rows.count)).reversed())
    }

    private var header: some View {
        TodayWidgetHeader(content: content, showsAdd: size != .small, bundle: bundle)
    }

    private var age: some View {
        TodayWidgetAge(content: content, date: date, bundle: bundle, calendar: calendar, wraps: true)
    }

    /// The header, the first `count` rows and, when tasks are left out, "N more".
    private func list(rows count: Int) -> some View {
        let more = content.rows.count - count + max(0, content.openCount - openRows)
        return VStack(alignment: .leading, spacing: 6) {
            header
            age
            ForEach(content.rows.prefix(count)) { row in
                TodayWidgetRow(
                    row: row, content: content, date: date, compact: size == .small, bundle: bundle,
                    calendar: calendar, completeButton: completeButton)
            }
            if count > 0 && more > 0 {
                TodayWidgetWords(String(localized: "\(more) more", table: "Widgets", bundle: bundle))
                    .font(.caption)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Nothing left for today or in the list, or a list too old to know (then not "nothing planned").
    private func empty(showsSymbol: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            age
            if content.freshness != .outdated {
                TodayWidgetEmpty(source: content.source, showsSymbol: showsSymbol, bundle: bundle)
            }
        }
    }

    /// Why there are no tasks (``WidgetTodayContent/message(bundle:)``) below the header, or
    /// without it when both do not fit, or as much of it as fits. With `keepsHeader` the header
    /// stays instead: it has a number to show.
    private func message(_ text: String, keepsHeader: Bool = false) -> some View {
        let words = TodayWidgetWords(text).font(.subheadline).foregroundStyle(.secondaryText)
        return ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 6) {
                header
                Spacer(minLength: 0)
                words.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if keepsHeader {
                header
            } else {
                words.fixedSize(horizontal: false, vertical: true)
                words
            }
        }
    }

    /// Open rows the widget has (the count can include tasks the app did not send).
    private var openRows: Int {
        content.rows.count { !$0.isCompleted }
    }
}

extension WidgetTodayContent {
    /// The due line of `row` at `date`: overdue in words, otherwise the day and time, with
    /// the day left out when it is the list's own, which is the account's day
    /// (``today(at:calendar:)``, December 2026 audit G-2). With a 04:00 day start, at 00:30
    /// a task due the evening before is still today's, so it reads "18:00", not "Overdue
    /// since yesterday". `nil` without a due, or for an all-day due today (the list says
    /// it). The Inbox and a project have no day of their own, so there "Today" is said.
    func dueLine(for row: Row, at date: Date, calendar: Calendar, locale: Locale) -> DuePresentation? {
        guard let due = row.due else { return nil }
        let presentation = DuePresentation(
            due: due, now: date, calendar: calendar, locale: locale, isCompleted: row.isCompleted,
            omittingDay: source == .today ? today(at: date, calendar: calendar) : nil,
            dayStartMinutes: dayStart.minutes)
        return presentation.isImpliedByContext ? nil : presentation
    }

    /// Why the widget shows no tasks, and what to do about it; `nil` when it shows them.
    func message(bundle: Bundle = .main) -> String? {
        switch (status, source) {
        case (.ready, _): nil
        case (.notReady, .today):
            String(localized: "Open OpenTodo to show Today here.", table: "Widgets", bundle: bundle)
        case (.signedOut, .today):
            String(localized: "Sign in to OpenTodo to see Today.", table: "Widgets", bundle: bundle)
        case (.withheld, _), (.notReady, .list):
            String(localized: "Open Dayline to see your tasks.", table: "Widgets", bundle: bundle)
        case (.signedOut, .list):
            String(localized: "Sign in to Dayline to see your tasks.", table: "Widgets", bundle: bundle)
        case (.otherAccount, _):
            String(
                localized: "This list is in another account. Open that account in Dayline to see it.",
                table: "Widgets", bundle: bundle)
        case (.gone, _):
            String(
                localized: "This list is no longer available. Edit the widget to choose another one.",
                table: "Widgets", bundle: bundle)
        }
    }
}

extension WidgetTodayContent.Source {
    var symbolName: String {
        switch self {
        case .today: "sun.max"
        case .list(_, .inbox): "tray"
        case .list(_, .project): "folder"
        }
    }

    /// The words for a list without open tasks.
    func emptyTitle(locale: Locale, bundle: Bundle = .main) -> String {
        switch self {
        case .today: EmptyStatePresentation(.today, locale: locale).title
        case .list(_, .inbox): EmptyStatePresentation(.inbox, locale: locale).title
        case .list(_, .project): String(localized: "No open tasks", table: "Widgets", bundle: bundle)
        }
    }
}

/// "Today", or what the list the widget is set to is called. With several workspaces the Inbox says
/// which one's it is.
struct TodayWidgetName: View {
    let source: WidgetTodayContent.Source
    var bundle: Bundle = .main

    var body: some View { text }

    var text: Text {
        switch source {
        case .today: Text("Today", tableName: "Widgets", bundle: bundle)
        case let .list(_, .inbox(workspace?)):
            Text("Inbox · \(workspace)", tableName: "Widgets", bundle: bundle)
        case .list(_, .inbox(nil)): Text("Inbox", tableName: "Widgets", bundle: bundle)
        case let .list(_, .project(name?)): Text(verbatim: name)
        case .list(_, .project(nil)): Text("Project", tableName: "Widgets", bundle: bundle)
        }
    }
}

/// How old the list is, when it is not of today: "As of …" while it still covers today, or
/// the request to open the app. Nothing otherwise.
struct TodayWidgetAge: View {
    let content: WidgetTodayContent
    let date: Date
    var bundle: Bundle = .main
    var calendar: Calendar = .autoupdatingCurrent
    /// On the Home Screen and the desktop the line wraps and the layout makes room for it.
    /// The Lock Screen keeps it to its line or two.
    var wraps = false

    @Environment(\.locale) private var locale
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch content.freshness {
        case .current: EmptyView()
        case .earlierDay:
            if let time = content.updatedText(at: date, locale: locale, calendar: calendar) {
                line(String(localized: "As of \(time)", table: "Widgets", bundle: bundle))
            }
        case .outdated:
            line(String(localized: "Open the app to update Today.", table: "Widgets", bundle: bundle), lines: 2)
        }
    }

    /// Never shrunk, and in full colour a grey of at least 4.5:1 (``SecondaryText``): the
    /// system's secondary style was 3.44:1 (December 2026 audit, H-4). Tinted, clear and the
    /// Lock Screen draw the line in the system's own levels, which the hierarchical style
    /// asks for.
    private func line(_ text: String, lines: Int = 1) -> some View {
        Group {
            if wraps {
                TodayWidgetWords(text)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(verbatim: text)
                    .lineLimit(lines)
            }
        }
        .font(.caption2)
        .foregroundStyle(renderingMode == .fullColor ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(.secondary))
    }
}

/// "Today" with the number of open tasks, and an Add button on the larger sizes.
///
/// Never shrunk and never cut short (H-4, #38): the day and the count on one line, else the
/// count below the day, else, where "Today" itself is wider than the widget (a small
/// widget at the largest text sizes), Today's symbol in its place. VoiceOver reads
/// "Today" in every form.
///
/// A list's name can be of any length (issue #128): one that does not fit on the line ends with "…",
/// and the count always stays. VoiceOver reads it whole.
private struct TodayWidgetHeader: View {
    let content: WidgetTodayContent
    let showsAdd: Bool
    let bundle: Bundle

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            // Measure the words and digits together, leaving Add its own target.
            Group {
                if content.source == .today {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) { heading(symbol: false) }
                        VStack(alignment: .leading, spacing: 0) { heading(symbol: false) }
                        HStack(alignment: .firstTextBaseline) { heading(symbol: true) }
                        VStack(alignment: .leading, spacing: 0) { heading(symbol: true) }
                    }
                } else {
                    HStack(alignment: .firstTextBaseline) {
                        name
                            .lineLimit(1)
                            // Hidden where the system hides private content, like the titles.
                            .privacySensitive()
                        count
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if showsAdd || !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            // Withheld too: Quick Add opens in the app, once its account is unlocked.
            if showsAdd, content.status == .ready || content.status == .withheld {
                Link(destination: ExtensionLink.quickAdd.url) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .widgetAccentable()
                }
                .accessibilityLabel(Text("Add Task", tableName: "Widgets", bundle: bundle))
            }
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func heading(symbol: Bool) -> some View {
        Group {
            if symbol {
                Image(systemName: content.source.symbolName)
                    .accessibilityLabel(TodayWidgetName(source: content.source, bundle: bundle).text)
                    .font(.headline)
                    .foregroundStyle(.tint)
                    .widgetAccentable()
            } else {
                name
            }
        }
        .fixedSize()
        count
    }

    private var name: some View {
        TodayWidgetName(source: content.source, bundle: bundle)
            .font(.headline)
            .foregroundStyle(.tint)
            .widgetAccentable()
    }

    @ViewBuilder private var count: some View {
        if let count = content.shownCount {
            Text(count, format: .number)
                .font(.headline)
                .foregroundStyle(.secondaryText)
                .fixedSize()
                .contentTransition(.numericText())
                // An encrypted account's number hides with private content (a locked device).
                .privacySensitive(content.status == .withheld)
        }
    }
}

/// One task: the completion circle (a button) and the title with its due line (a link to
/// the task).
private struct TodayWidgetRow<CompleteButton: View>: View {
    let row: WidgetTodayContent.Row
    /// The list the row is in: its account (``WidgetTodayContent/link(to:)``) and its day
    /// (``WidgetTodayContent/dueLine(for:at:calendar:locale:)``).
    let content: WidgetTodayContent
    let date: Date
    let compact: Bool
    let bundle: Bundle
    let calendar: Calendar
    let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    @Environment(\.locale) private var locale
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            circle
                // Tinted and clear Home Screens draw in two colours: the circle is the
                // row's control, so it takes the accent.
                .widgetAccentable()
            Link(destination: content.link(to: row).url) {
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .font(compact ? .caption : .subheadline)
                        .lineLimit(compact ? 1 : 2)
                        .strikethrough(row.isCompleted)
                        // Colours, not the hierarchical styles: inside a Link those resolve
                        // to levels of the tint where the link is styled (the app's snapshots).
                        .foregroundStyle(
                            row.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(Color.primary))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if !compact, let due = content.dueLine(for: row, at: date, calendar: calendar, locale: locale) {
                        TodayWidgetDueLine(due: due)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Hidden where the system hides private content (a locked device).
                .privacySensitive()
            }
            // The circle shows the priority as a colour only.
            .accessibilityValue(Text(verbatim: spokenPriority))
            if let cue = priorityCue {
                Label(cue, systemImage: "flag")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2)
                    .foregroundStyle(.secondaryText)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
        }
    }

    /// The title, its words kept whole; never the stored value of an encrypted title
    /// (``TaskTitlePresentation``).
    @ViewBuilder private var title: some View {
        let presentation = TaskTitlePresentation(title: row.title, locale: locale)
        if presentation.isEncrypted {
            Text(taskTitle: row.title, locale: locale)
        } else {
            TodayWidgetWords(presentation.text)
        }
    }

    /// "P1" or "P2" beside the circle where its colour cannot say the priority: with
    /// Differentiate Without Color, as ``PriorityCue`` shows it, and on tinted and clear
    /// Home Screens and in the desktop's accented style, which draw every circle in the
    /// one accent colour (December 2026 audit, H-9). Nothing for priority 3 and 4 and once
    /// the task is done, when no circle has a priority colour either.
    private var priorityCue: String? {
        guard !row.isCompleted else { return nil }
        return PriorityPresentation(priority: row.priority, locale: locale)?
            .cueText(differentiateWithoutColor: differentiateWithoutColor || renderingMode != .fullColor)
    }

    /// "Priority 1" for an open task that has one, otherwise empty.
    private var spokenPriority: String {
        guard !row.isCompleted else { return "" }
        return PriorityPresentation(priority: row.priority, locale: locale)?.accessibilityLabel ?? ""
    }

    /// How far the circle's tap area reaches beyond the symbol: up to the title on one side
    /// and into the widget's margin on the other, and no further up and down than half the
    /// space to the next row's. The layout does not change.
    private static var hitInsets: EdgeInsets { EdgeInsets(top: 3, leading: 12, bottom: 3, trailing: 8) }

    @ViewBuilder private var circle: some View {
        let presentation = CompletionPresentation(isCompleted: row.isCompleted, priority: row.priority, locale: locale)
        let image = Image(systemName: row.canComplete ? presentation.symbolName : "repeat.circle")
            .font(compact ? .body : .title3)
            .foregroundStyle(Self.style(tint: presentation.tint, isCompleted: row.isCompleted))
        if row.canComplete {
            let insets = Self.hitInsets
            completeButton(row, AnyView(image.padding(insets).contentShape(.rect)))
                .padding(
                    EdgeInsets(
                        top: -insets.top, leading: -insets.leading, bottom: -insets.bottom, trailing: -insets.trailing))
        } else if row.isCompleted {
            image.accessibilityLabel(Text("Completed", tableName: "Widgets", bundle: bundle))
        } else {
            image.accessibilityLabel(Text("Repeats", tableName: "Widgets", bundle: bundle))
        }
    }

    /// The iPhone's `CompletionButton` colours: the priority colour when tinted, otherwise
    /// neutral when open and the accent colour when done.
    private static func style(tint: PriorityPresentation.Tint?, isCompleted: Bool) -> AnyShapeStyle {
        if let tint { return AnyShapeStyle(PriorityTint(tint)) }
        return isCompleted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
    }
}

/// A row's due line, never cut short (#38): in full on one line, else its short form
/// ("1 day overdue" for "Overdue since yesterday"), else in full over as many lines as it
/// takes. VoiceOver reads the full text. Overdue is said in words; the colour is only
/// added on top.
private struct TodayWidgetDueLine: View {
    let due: DuePresentation

    var body: some View {
        ViewThatFits(in: .horizontal) {
            line(due.text)
                .lineLimit(1)
            if let short = due.shortText {
                line(short)
                    .lineLimit(1)
                    .accessibilityLabel(Text(verbatim: due.text))
            }
            TodayWidgetWords(due.text)
                .modifier(style)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text).modifier(style)
    }

    private var style: TodayWidgetDueStyle { TodayWidgetDueStyle(isOverdue: due.isOverdue) }
}

private struct TodayWidgetDueStyle: ViewModifier {
    let isOverdue: Bool

    func body(content: Content) -> some View {
        content
            .font(.caption2)
            .foregroundStyle(isOverdue ? AnyShapeStyle(StatusTint(.overdue)) : AnyShapeStyle(.secondaryText))
    }
}

/// Nothing left for today or in the list: the symbol, when there is room for it, and the words.
private struct TodayWidgetEmpty: View {
    let source: WidgetTodayContent.Source
    var showsSymbol = true
    let bundle: Bundle

    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            if showsSymbol {
                Image(systemName: source.symbolName)
                    .font(.title2)
                    .foregroundStyle(.tint)
            }
            TodayWidgetWords(source.emptyTitle(locale: locale, bundle: bundle))
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Whole words

/// A plain text whose lines break only between words while every word fits the line, as
/// the app's and the Watch's texts do (docs/design.md "Whole words"; December 2026 audit,
/// G-17): "Klempner wegen des tropfenden / Wasserhahns", not "Wasser- / hahns". When a
/// word is wider than the line, the system hyphenates the text in the widget's language,
/// as nothing else can show that word whole.
///
/// The choice is made within one layout pass, as the Watch's `watchKeepsWordsWhole(_:)`
/// makes it (Watch/WatchWholeWords.swift): a widget is drawn once, so there is no second
/// layout to measure in. Font, line limit, colour and strikethrough come from around it.
private struct TodayWidgetWords: View {
    private let text: String

    @Environment(\.locale) private var locale

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            // Fits only when the widest word fits the width on offer.
            TodayWidgetWidestWordFit {
                Text(verbatim: text)
                    .typesettingLanguage(Self.unhyphenated)
                TodayWidgetWidestWord(text: text)
            }
            Text(verbatim: text)
                .typesettingLanguage(locale.language)
        }
    }

    /// A typesetting language without hyphenation rules, so a line breaks only between
    /// words ("zxx": no linguistic content). The same as the app's and the Watch's.
    private static let unhyphenated = Locale.Language(identifier: "zxx")
}

/// An invisible line as wide as the widest word of `text` in the environment's font.
private struct TodayWidgetWidestWord: View {
    let text: String

    var body: some View {
        ZStack(alignment: .leading) {
            ForEach(WordBreaks.words(in: text), id: \.self) { word in
                Text(verbatim: word)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(height: 0, alignment: .top)
        .hidden()
        .accessibilityHidden(true)
    }
}

/// Lays out its first subview, the text, as if it were alone, but reports the width of its
/// second subview, the widest word, as its ideal width. `ViewThatFits` compares the ideal
/// width with the width on offer, so this candidate is chosen exactly when the widest word
/// fits; a wrapping text's own ideal width is that of its one-line form and would never fit.
private struct TodayWidgetWidestWordFit: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        guard proposal.width != nil else {
            let widest = subviews[1].sizeThatFits(.unspecified).width
            let text = subviews[0].sizeThatFits(ProposedViewSize(width: widest, height: proposal.height))
            return CGSize(width: widest, height: text.height)
        }
        return subviews[0].sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        subviews[1].place(at: bounds.origin, proposal: .unspecified)
    }
}
