import Foundation
import OpenTodoModel

/// Tasks Complete Task offers while it runs in an encrypted account (issue #81), a few at a
/// time.
///
/// Shortcuts keeps what is picked for a parameter with the shortcut, title included, syncs it
/// through iCloud and offers it again. So the task parameter names nothing of an encrypted
/// account, and the titles are shown only in a question the running intent asks. The system
/// answers with the text of the chosen option, nothing else, so every text on offer has to
/// name exactly one task.
public struct TaskChoicePage: Hashable, Sendable {
    /// A task and the text that stands for it.
    public struct Row: Hashable, Sendable {
        public let id: TaskID
        public let label: String
    }

    /// What the user chose.
    public enum Answer: Hashable, Sendable {
        case task(TaskID)
        /// The next page.
        case more
    }

    /// How many tasks one question offers.
    public static let size = 8
    /// Longer titles end in "…".
    static let titleLength = 100

    public let rows: [Row]
    /// Whether another page follows; the question then offers it after the rows.
    public let hasMore: Bool

    /// `tasks` in pages, in their order; empty without tasks.
    ///
    /// - Parameter reserved: The texts of the question's other options, which no task may have.
    public static func pages(
        of tasks: [TaskSummary], avoiding reserved: Set<String> = [], size: Int = size
    ) -> [TaskChoicePage] {
        let rows = zip(tasks, distinct(tasks.map(label(of:)), avoiding: reserved)).map {
            Row(id: $0.id, label: $1)
        }
        return stride(from: 0, to: rows.count, by: size).map { start in
            let end = min(start + size, rows.count)
            return TaskChoicePage(rows: Array(rows[start..<end]), hasMore: end < rows.count)
        }
    }

    /// What `chosen` stands for among the options as `shown`: the rows, then "More" when
    /// ``hasMore``, then anything else (Cancel). `nil` for anything else, and for a text that
    /// is not there or there twice: a task is never guessed.
    public func answer(_ chosen: String, among shown: [String]) -> Answer? {
        guard let index = Self.position(of: chosen, among: shown) else { return nil }
        if rows.indices.contains(index) { return .task(rows[index].id) }
        return hasMore && index == rows.count ? .more : nil
    }

    /// `texts` in their order, each different from the others and from `reserved`: a repeated
    /// one gets a number.
    static func distinct(_ texts: [String], avoiding reserved: Set<String>) -> [String] {
        var used = reserved
        return texts.map { text in
            var label = text
            var number = 2
            while !used.insert(label).inserted {
                label = "\(text) (\(number))"
                number += 1
            }
            return label
        }
    }

    /// Where `chosen` is among the options as `shown`; `nil` when it is not there or there twice.
    static func position(of chosen: String, among shown: [String]) -> Int? {
        let matches = shown.indices.filter { shown[$0] == chosen }
        return matches.count == 1 ? matches.first : nil
    }

    /// The title on one line, with the project's name as in the ordinary picker.
    private static func label(of task: TaskSummary) -> String {
        let title = task.title.split(whereSeparator: \.isNewline).joined(separator: " ")
        let shown = title.count > titleLength ? title.prefix(titleLength) + "…" : title[...]
        return [String(shown), task.projectName].compactMap { $0 }.joined(separator: " · ")
    }
}
