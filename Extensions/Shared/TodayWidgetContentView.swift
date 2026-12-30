import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoModel
import SwiftUI
import WidgetKit

/// The Today widget's Home Screen, desktop and Notification Center sizes.
enum TodayWidgetSize: String, CaseIterable, Sendable {
    case small, medium, large

    /// The most rows the size ever lists in `style`; fewer when they do not fit
    /// (``TodayWidgetContentView``). For every other style than the standard one about as many as
    /// can fit at the default Dynamic Type size, so few lists are measured in vain.
    func mostRows(in style: TodayWidgetStyle) -> Int {
        switch (self, style.textSize, style.rowSpacing) {
        case (.small, .standard, .standard), (.medium, .standard, .standard): 3
        case (.large, .standard, .standard): 8
        case (.small, .small, .compact): 8
        case (.small, _, _): 6
        case (.medium, .small, .compact): 7
        case (.medium, _, _): 5
        case (.large, .small, .compact): 16
        case (.large, _, _): 14
        }
    }
}

/// How large and how close together "Edit Widget" sets the widget's rows (issue #128), each on its
/// own. The standard one is what the widget looked like before there was a choice.
struct TodayWidgetStyle: Hashable, Sendable {
    var textSize = TodayWidgetTextSize.standard
    var rowSpacing = TodayWidgetRowSpacing.standard

    static let standard = TodayWidgetStyle()

    /// Between two rows, and between everything else in the widget.
    var spacing: CGFloat { rowSpacing == .compact ? 2 : 6 }
    /// How much more there is below the header than between two rows.
    var headerGap: CGFloat { rowSpacing == .compact ? 2 : 0 }

    // Text styles, never sizes in points: every one follows Dynamic Type.
    var headerFont: Font { textSize == .small ? .subheadline.weight(.semibold) : .headline }
    var addFont: Font { textSize == .small ? .body : .title3 }
    func titleFont(compact: Bool) -> Font {
        switch textSize {
        case .standard: compact ? .caption : .subheadline
        case .small: compact ? .caption2 : .caption
        }
    }
    func circleFont(compact: Bool) -> Font {
        switch textSize {
        // The circle makes a row as high as it is. Closer rows get the small widget's, or a medium
        // one would show no task more than with the standard spacing.
        case .standard: compact || rowSpacing == .compact ? .body : .title3
        case .small: compact ? .footnote : .subheadline
        }
    }
    var moreFont: Font { textSize == .small ? .caption2 : .caption }

    /// How far the circle's tap area reaches beyond the symbol: up to the title on one side
    /// and into the widget's margin on the other, and no further up and down than half the
    /// space to the next row's. The layout does not change.
    var circleInsets: EdgeInsets {
        // As wide around the smaller circle of closer rows (``circleFont(compact:)``).
        let leading: CGFloat = textSize == .standard && rowSpacing == .compact ? 15 : 12
        return EdgeInsets(top: spacing / 2, leading: leading, bottom: spacing / 2, trailing: 8)
    }
    /// The same for a smaller Add button, which keeps the area of the standard one.
    var addInsets: EdgeInsets {
        textSize == .small ? EdgeInsets(top: 4, leading: 8, bottom: 2, trailing: 8) : EdgeInsets()
    }
}

/// How much of a list the widget draws (``TodayWidgetContentView``): the first form that fits.
struct TodayWidgetListForm: Hashable {
    var rows: Int
    /// How many of the titles, from the first, may take a second line.
    var wrappedTitles: Int
    /// Below the title; the small widget never has it.
    var showsDue: Bool
    /// "N more", when tasks are left out.
    var showsMore = true
    /// "P1" or "P2", where the circle's colour can't say it.
    var showsPriority = true

    /// The forms to try, the one that says the most first.
    ///
    /// The number of rows comes first: a second line never costs a task its place. The small widget's
    /// titles get a second line from the top down when there is room. At accessibility sizes 3–5
    /// or with more than three rows, skip those extra layouts and keep each title on one line.
    ///
    /// Where not even one row fits below the header with all it has, a widget without any task would be
    /// the result, although most of it is empty (a medium one from the first accessibility text sizes
    /// on). So that row first gives up "N more" (the header has the count), then its due line, the
    /// title's second line and at last the priority, which VoiceOver still says. Not in the small widget
    /// at the largest text sizes: "S…" names no task, and the list's name needs the room.
    static func all(
        _ size: TodayWidgetSize, _ style: TodayWidgetStyle, at typeSize: DynamicTypeSize, tasks: Int
    ) -> [TodayWidgetListForm] {
        let most = min(size.mostRows(in: style), tasks)
        let small = size == .small
        var forms: [TodayWidgetListForm] = []
        for rows in stride(from: most, to: 0, by: -1) {
            let wrapped: ClosedRange<Int>
            if small {
                wrapped = rows <= 3 && typeSize <= .accessibility2 ? 0...rows : 0...0
            } else {
                wrapped = rows...rows
            }
            for titles in wrapped.reversed() {
                forms.append(TodayWidgetListForm(rows: rows, wrappedTitles: titles, showsDue: !small))
            }
        }
        if most > 0, !small || typeSize <= .accessibility2 {
            if !small { forms.append(.init(rows: 1, wrappedTitles: 1, showsDue: true, showsMore: false)) }
            forms.append(.init(rows: 1, wrappedTitles: 1, showsDue: false, showsMore: false))
            forms.append(.init(rows: 1, wrappedTitles: 0, showsDue: false, showsMore: false))
            forms.append(.init(rows: 1, wrappedTitles: 0, showsDue: false, showsMore: false, showsPriority: false))
        }
        return forms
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
/// leaves out what does not fit instead, the least needed first: rows, then "N more", the due
/// line, the second line and the priority of the only row (``TodayWidgetListForm``), the empty
/// state's symbol and words, the age, until only the header is left, which always fits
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
/// Smaller text and closer rows (``TodayWidgetStyle``, issue #128) make room for more rows and change
/// nothing else about the above: no text is shrunk or cut shorter than in the standard style.
///
/// Compiled into the widget extension, which draws it, and into the app, whose screen
/// snapshot tests draw it at the widget sizes (the extension itself hosts no tests). The
/// completion circle's button belongs to the extension (`CompleteTaskWidgetIntent`), so the
/// extension passes it in.
struct TodayWidgetContentView<CompleteButton: View>: View {
    let content: WidgetTodayContent
    let date: Date
    let size: TodayWidgetSize
    var style = TodayWidgetStyle.standard
    /// Where the "Widgets" strings are: the widget extension, which is the main bundle
    /// there.
    var bundle: Bundle = .main
    var calendar: Calendar = .autoupdatingCurrent
    /// The button around the circle of a task the widget can complete, or reopen while the
    /// app has not taken the completion in.
    @ViewBuilder let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.redactionReasons) private var redaction
    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            switch content.status {
            case .withheld, .notReady, .signedOut, .otherAccount, .gone:
                message(content.message(bundle: bundle) ?? "", keepsHeader: content.shownCount != nil)
            case .ready where content.rows.isEmpty && content.freshness == .outdated:
                // Why there is nothing here is worth more than "Today" alone.
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        header(isAlone: true)
                        age
                    }
                    age
                    TodayWidgetAge(content: content, date: date, bundle: bundle, calendar: calendar)
                }
            case .ready where content.rows.isEmpty:
                ViewThatFits(in: .vertical) {
                    empty(showsSymbol: true)
                    empty(showsSymbol: false)
                    VStack(alignment: .leading, spacing: 6) {
                        header(isAlone: true)
                        age
                    }
                    headingFallback
                }
            case .ready:
                // Today has the same heading at every row count. Measure it just once.
                if content.source == .today && content.freshness == .current {
                    VStack(alignment: .leading, spacing: 0) {
                        header()
                        ViewThatFits(in: .vertical) {
                            ForEach(forms, id: \.self) { form in
                                rows(form).padding(.top, style.spacing + style.headerGap)
                            }
                            Color.clear.frame(height: 0)
                        }
                    }
                } else {
                    ViewThatFits(in: .vertical) {
                        ForEach(forms, id: \.self) { form in
                            VStack(alignment: .leading, spacing: style.spacing) {
                                header().padding(.bottom, style.headerGap)
                                age
                                rows(form)
                            }
                        }
                        VStack(alignment: .leading, spacing: style.spacing) {
                            header(isAlone: true)
                            age
                        }
                        headingFallback
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Keep a stale count from looking current when the full timestamp wraps below the widget.
    @ViewBuilder private var headingFallback: some View {
        if size != .small, content.freshness == .earlierDay, let updated = content.updatedAt {
            let format = Date.FormatStyle(
                locale: locale, calendar: calendar, timeZone: calendar.timeZone
            ).day().month(.twoDigits)
            let day = updated.formatted(format)
            let stamp = Text("As of \(day)", tableName: "Widgets", bundle: bundle)
                .font(.caption2)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    header(isAlone: true)
                    stamp
                }
                stamp
                header(isAlone: true)
            }
        } else {
            header(isAlone: true)
        }
    }

    /// - Parameter isAlone: No task is below it.
    private func header(isAlone: Bool = false) -> some View {
        TodayWidgetHeader(content: content, showsAdd: size != .small, isAlone: isAlone, style: style, bundle: bundle)
    }

    private var age: some View {
        TodayWidgetAge(content: content, date: date, bundle: bundle, calendar: calendar, wraps: true)
    }

    private var forms: [TodayWidgetListForm] {
        TodayWidgetListForm.all(size, style, at: typeSize, tasks: content.rows.count)
    }

    private func rows(_ form: TodayWidgetListForm) -> some View {
        let more = content.rows.count - form.rows + max(0, content.openCount - openRows)
        return VStack(alignment: .leading, spacing: style.spacing) {
            ForEach(content.rows.prefix(form.rows).enumerated(), id: \.element.id) { index, row in
                TodayWidgetRow(
                    row: row, content: content, date: date, compact: size == .small,
                    titleLines: index < form.wrappedTitles ? 2 : 1, showsDue: form.showsDue,
                    showsPriority: form.showsPriority, style: style, bundle: bundle, calendar: calendar,
                    completeButton: completeButton)
            }
            // At accessibility sizes the privacy bars can extend into the footer.
            // The total is already in the heading.
            if form.showsMore && more > 0 && !(typeSize.isAccessibilitySize && redaction.contains(.privacy)) {
                TodayWidgetWords(String(localized: "\(more) more", table: "Widgets", bundle: bundle))
                    .font(style.moreFont)
                    .foregroundStyle(.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Nothing left for today or in the list.
    private func empty(showsSymbol: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            header()
            age
            TodayWidgetEmpty(source: content.source, showsSymbol: showsSymbol, bundle: bundle)
        }
    }

    /// Why there are no tasks (``WidgetTodayContent/message(bundle:)``) below the header, or
    /// without it when both do not fit, or as much of it as fits. With `keepsHeader` the header
    /// stays instead: it has a number to show.
    private func message(_ text: String, keepsHeader: Bool = false) -> some View {
        let words = TodayWidgetWords(text).font(.subheadline).foregroundStyle(.secondaryText)
        return ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 6) {
                header()
                Spacer(minLength: 0)
                words.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            if keepsHeader {
                if size == .small, content.status == .withheld, let count = content.shownCount {
                    let lockedCount = Label {
                        Text(count, format: .number).monospacedDigit()
                    } icon: {
                        Image(systemName: "lock.fill")
                    }
                    .labelStyle(.titleAndIcon)
                    .font(style.headerFont)
                    .fixedSize()
                    .accessibilityLabel(Text(verbatim: text))
                    .accessibilityValue(Text(count, format: .number))
                    .privacySensitive()
                    ViewThatFits {
                        VStack(alignment: .leading, spacing: 0) {
                            TodayWidgetName(source: content.source, bundle: bundle)
                                .font(style.headerFont)
                                .foregroundStyle(.tint)
                                .widgetAccentable()
                                .fixedSize()
                            lockedCount
                        }
                        lockedCount
                        header()
                    }
                } else {
                    header()
                }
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
    /// The number beside the heading. None for a list that is too old to know today's tasks and has
    /// none left: "0" would say that nothing is due.
    var headingCount: Int? {
        freshness == .outdated && openCount == 0 ? nil : shownCount
    }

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
/// and the count always stays. Without a task below it, the count goes below the name, which then has
/// the whole line. A count wider than the widget (five digits in a small one at the largest text
/// sizes) is set in narrower digits of the same size. VoiceOver reads the name whole.
private struct TodayWidgetHeader: View {
    let content: WidgetTodayContent
    let showsAdd: Bool
    /// No task is below it, so it may take a second line.
    let isAlone: Bool
    let style: TodayWidgetStyle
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
                } else if isAlone {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            listName.fixedSize()
                            count
                        }
                        countBelowName
                    }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            anyListName
                            count
                        }
                        // The count alone is wider than the line.
                        countBelowName
                    }
                }
            }
            .accessibilityElement(children: .combine)
            // A long name ends before Add, not at it.
            if showsAdd || !typeSize.isAccessibilitySize { Spacer(minLength: showsAdd ? 8 : 0) }
            // Withheld too: Quick Add opens in the app, once its account is unlocked.
            if showsAdd, content.status == .ready || content.status == .withheld {
                let insets = style.addInsets
                Link(destination: ExtensionLink.quickAdd.url) {
                    Image(systemName: "plus.circle.fill")
                        .font(style.addFont)
                        .foregroundStyle(.tint)
                        .widgetAccentable()
                        .padding(insets)
                        .contentShape(.rect)
                }
                .padding(insets.negated)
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
                    .font(style.headerFont)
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
            .font(style.headerFont)
            .foregroundStyle(.tint)
            .widgetAccentable()
    }

    /// A list's name on one line. Hidden where the system hides private content, like the titles.
    private var listName: some View {
        name.lineLimit(1).privacySensitive()
    }

    /// Any name fits, cut short: only the count beside or below it decides.
    private var anyListName: some View {
        listName.frame(idealWidth: 0, alignment: .leading)
    }

    private var countBelowName: some View {
        ForEach([Font.Width.standard, .condensed, .compressed], id: \.self) { width in
            VStack(alignment: .leading, spacing: 0) {
                anyListName
                count.fontWidth(width)
            }
        }
    }

    @ViewBuilder private var count: some View {
        if let count = content.headingCount {
            Text(count, format: .number)
                .font(style.headerFont)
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
    /// In the small widget: smaller type and no due line.
    let compact: Bool
    let titleLines: Int
    let showsDue: Bool
    let showsPriority: Bool
    let style: TodayWidgetStyle
    let bundle: Bundle
    let calendar: Calendar
    let completeButton: (WidgetTodayContent.Row, AnyView) -> CompleteButton

    @Environment(\.locale) private var locale
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            circle
                // Tinted and clear Home Screens draw in two colours: the circle is the
                // row's control, so it takes the accent.
                .widgetAccentable()
            VStack(alignment: .leading, spacing: 1) {
                Link(destination: content.link(to: row).url) {
                    texts
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Hidden where the system hides private content (a locked device).
                        .privacySensitive()
                }
                // The circle shows the priority as a colour only.
                .accessibilityValue(Text(verbatim: spokenPriority))
                if typeSize.isAccessibilitySize { cue }
            }
            if !typeSize.isAccessibilitySize { cue }
        }
    }

    /// ``priorityCue`` at the end of the row, or below the title at the accessibility text sizes,
    /// where it left the title of a small widget no more than "…". The small widget has no room for
    /// the flag either: "P1" says it.
    @ViewBuilder private var cue: some View {
        if showsPriority, let priorityCue {
            Group {
                if compact {
                    Text(verbatim: priorityCue)
                } else {
                    Label(priorityCue, systemImage: "flag").labelStyle(.titleAndIcon)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondaryText)
            .fixedSize()
            .accessibilityHidden(true)
        }
    }

    /// The title with its due line below. With compact spacing the due line goes beside the title when
    /// both fit there whole, in full or in its short form: a line less, and not a word less.
    @ViewBuilder private var texts: some View {
        let due = compact || !showsDue ? nil : content.dueLine(for: row, at: date, calendar: calendar, locale: locale)
        if style.rowSpacing == .compact, let due {
            ViewThatFits(in: .horizontal) {
                beside(TodayWidgetDueText(due: due))
                if due.shortText != nil { beside(TodayWidgetDueText(due: due, isShort: true)) }
                below(due)
            }
        } else {
            below(due)
        }
    }

    private func below(_ due: DuePresentation?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            styled(title)
                .lineLimit(titleLines)
                .fixedSize(horizontal: false, vertical: true)
            if let due { TodayWidgetDueLine(due: due) }
        }
    }

    private func beside(_ due: TodayWidgetDueText) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            styled(Text(taskTitle: row.title, locale: locale))
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 0)
            due.fixedSize()
        }
    }

    private func styled(_ title: some View) -> some View {
        title
            .font(style.titleFont(compact: compact))
            .strikethrough(row.isCompleted)
            // Colours, not the hierarchical styles: inside a Link those resolve
            // to levels of the tint where the link is styled (the app's snapshots).
            .foregroundStyle(row.isCompleted ? AnyShapeStyle(.secondaryText) : AnyShapeStyle(Color.primary))
            .multilineTextAlignment(.leading)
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

    @ViewBuilder private var circle: some View {
        let presentation = CompletionPresentation(isCompleted: row.isCompleted, priority: row.priority, locale: locale)
        let image = Image(systemName: row.canComplete ? presentation.symbolName : "repeat.circle")
            .font(style.circleFont(compact: compact))
            .foregroundStyle(Self.color(tint: presentation.tint, isCompleted: row.isCompleted))
        if row.canComplete {
            let insets = style.circleInsets
            completeButton(row, AnyView(image.padding(insets).contentShape(.rect)))
                .padding(insets.negated)
        } else if row.isCompleted {
            image.accessibilityLabel(Text("Completed", tableName: "Widgets", bundle: bundle))
        } else {
            image.accessibilityLabel(Text("Repeats", tableName: "Widgets", bundle: bundle))
        }
    }

    /// The iPhone's `CompletionButton` colours: the priority colour when tinted, otherwise
    /// neutral when open and the accent colour when done.
    private static func color(tint: PriorityPresentation.Tint?, isCompleted: Bool) -> AnyShapeStyle {
        if let tint { return AnyShapeStyle(PriorityTint(tint)) }
        return isCompleted ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
    }
}

extension EdgeInsets {
    /// Takes back what the insets added: a tap area reaches further and the layout stays.
    fileprivate var negated: EdgeInsets {
        EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing)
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
            TodayWidgetDueText(due: due)
            if due.shortText != nil { TodayWidgetDueText(due: due, isShort: true) }
            TodayWidgetWords(due.text)
                .modifier(TodayWidgetDueStyle(isOverdue: due.isOverdue))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The due line on one line, in full or in its short form. VoiceOver reads the full text of both.
private struct TodayWidgetDueText: View {
    let due: DuePresentation
    var isShort = false

    var body: some View {
        if isShort, let short = due.shortText {
            line(short).accessibilityLabel(Text(verbatim: due.text))
        } else {
            line(due.text)
        }
    }

    private func line(_ text: String) -> some View {
        Text(verbatim: text)
            .modifier(TodayWidgetDueStyle(isOverdue: due.isOverdue))
            .lineLimit(1)
    }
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
struct TodayWidgetWords: View {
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

#if os(iOS)
/// The Lock Screen: Today's count, or that of the list the widget is set to, and the first open task.
struct TodayAccessoryView: View {
    let content: WidgetTodayContent
    let date: Date

    @Environment(\.locale) private var locale

    var body: some View {
        Group {
            if content.status == .ready, content.freshness != .current {
                // A stale task without its date looks current. Drop the task first, then
                // the heading. At the largest text sizes give the date the whole rectangle.
                let age = TodayWidgetAge(content: content, date: date)
                ViewThatFits(in: .vertical) {
                    VStack(alignment: .leading, spacing: 1) {
                        heading(.headline)
                        firstTask
                        age
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        heading(.headline)
                        age
                    }
                    if content.freshness == .earlierDay, let updated = content.updatedAt {
                        let day = updated.formatted(.dateTime.locale(locale).day().month(.twoDigits))
                        let shortAge = Text("As of \(day)", tableName: "Widgets")
                            .font(.caption2)
                            .lineLimit(1)
                        VStack(alignment: .leading, spacing: 1) {
                            heading(.caption2.weight(.semibold))
                            shortAge
                        }
                        shortAge
                    } else {
                        age
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    heading(.headline)
                    if content.status == .ready {
                        firstTask
                    } else {
                        message
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var message: some View {
        // Whole, in smaller text styles where it takes them: the end says what to do.
        let message = TodayWidgetWords(content.message() ?? "").fixedSize(horizontal: false, vertical: true)
        return ViewThatFits(in: .vertical) {
            message
            message.font(.footnote)
            message.font(.caption2)
            Text(verbatim: content.message() ?? "").font(.caption2).lineLimit(3)
        }
    }

    private func heading(_ font: Font) -> some View {
        HStack(spacing: 4) {
            Image(systemName: content.source.symbolName)
            TodayWidgetName(source: content.source)
                .lineLimit(1)
                // A list's own name hides with private content, "Today" never does.
                .privacySensitive(content.source != .today)
            if let count = content.headingCount {
                Text(count, format: .number)
                    .layoutPriority(1)
                    .privacySensitive(content.status == .withheld)
            }
        }
        .font(font)
        .widgetAccentable()
    }

    @ViewBuilder private var firstTask: some View {
        if let first = content.rows.first(where: { !$0.isCompleted }) {
            Text(taskTitle: first.title, locale: locale)
                .lineLimit(content.freshness == .current ? 2 : 1)
                .privacySensitive()
        } else if content.freshness != .outdated {
            Text(verbatim: content.source.emptyTitle(locale: locale))
                .lineLimit(content.freshness == .current ? 2 : 1)
        }
    }
}
#endif
