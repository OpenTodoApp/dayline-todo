import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// Times, lengths and sentences of the timeline, on the viewer's clock and in their language.
struct DayTimelineText {
    let locale: Locale
    let calendar: Calendar

    /// Omit minutes on the narrow axis only for whole hours. A clock change can shift a tick by 30 minutes.
    func axisLabel(_ date: Date, compact: Bool) -> String {
        guard compact, calendar.component(.minute, from: date) == 0 else { return clock(date) }
        return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).hour())
    }

    /// "09:30".
    func clock(_ date: Date) -> String {
        date.formatted(
            Date.FormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// "09:30 – 10:15".
    func interval(_ range: Range<Date>) -> String {
        range.formatted(
            Date.IntervalFormatStyle(
                date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// "1 hr, 30 min".
    func length(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(
            .units(allowed: [.days, .hours, .minutes], width: .abbreviated).locale(locale))
    }

    func length(_ range: Range<Date>) -> String {
        length(minutes: Int(range.upperBound.timeIntervalSince(range.lowerBound) / 60))
    }

    /// "Fri 13 Mar".
    func day(_ day: CalendarDay) -> String {
        WhenPlanner(now: Date(), calendar: calendar).shortDate(day, locale: locale)
    }

    func title(of task: TaskItem) -> String {
        TaskTitlePresentation.text(task.title, locale: locale)
    }

    func deadline(_ day: CalendarDay) -> String {
        String(localized: "Deadline \(self.day(day))", table: "Timeline", locale: locale)
    }

    /// When the task is: from start to end, or only the start without a duration.
    func time(of block: DayTimeline.Block) -> String {
        block.hasLength ? interval(block.time) : clock(block.time.lowerBound)
    }

    /// Why a task without a time is in Today, when it is not simply due today: the day it is
    /// overdue since, and its deadline.
    func dates(of task: TaskItem, today: CalendarDay) -> [String] {
        var parts: [String] = []
        if let due = task.due?.local(in: calendar).date, due < today {
            parts.append(String(localized: "Overdue since \(day(due))", table: "Timeline", locale: locale))
        }
        if let deadline = task.deadline { parts.append(self.deadline(deadline)) }
        return parts
    }

    /// A block for VoiceOver: "Write report, 09:30 – 10:15, Work, Deadline Fri 13 Mar".
    func label(of block: DayTimeline.Block, task: TaskItem, projectName: String?) -> String {
        var parts = [title(of: task), time(of: block)]
        if !block.hasLength { parts.append(String(localized: "No duration", table: "Timeline", locale: locale)) }
        if let projectName { parts.append(projectName) }
        if let deadline = task.deadline { parts.append(self.deadline(deadline)) }
        return parts.joined(separator: ", ")
    }

    /// Free time for VoiceOver: "Free time, 10:00 – 11:30, 1 hr, 30 min".
    func label(ofGap gap: Range<Date>) -> String {
        [String(localized: "Free time", table: "Timeline", locale: locale), interval(gap), length(gap)]
            .joined(separator: ", ")
    }
}
