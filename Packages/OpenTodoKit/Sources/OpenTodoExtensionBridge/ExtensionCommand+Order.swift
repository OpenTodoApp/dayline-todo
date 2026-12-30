import Foundation
import OpenTodoModel

// The queue goes by the time of each tap. That time is the device's clock, which can be set back
// between two taps on the same row, and two taps can have the same time. The later command then names
// the one it was made after (``ExtensionCommand/follows``), and only its place changes: every other
// command keeps the order it has by time.

extension ExtensionCommand {
    /// An earlier command, as a later one of the same row names it.
    public struct Reference: Hashable, Sendable, Codable {
        public var id: CommandID
        /// Its ``ExtensionCommand/issuedAt``: for a completion, when the app has the task completed.
        public var issuedAt: Date

        public init(id: CommandID, issuedAt: Date) {
            self.id = id
            self.issuedAt = issuedAt
        }

        public init(_ command: ExtensionCommand) {
            self.init(id: command.id, issuedAt: command.issuedAt)
        }

        /// Whether a task completed at `completedAt` was completed by this command. The account's
        /// database keeps whole milliseconds.
        public func completed(at completedAt: Date) -> Bool {
            func milliseconds(_ date: Date) -> Double { (date.timeIntervalSince1970 * 1_000).rounded() }
            return milliseconds(completedAt) == milliseconds(issuedAt)
        }
    }

    /// `commands` in the order they were made: by ``issuedAt``, then ID. A command that ``follows``
    /// another one of the list, of the same row, but would come before it, comes right after it.
    static func inOrder(_ commands: [ExtensionCommand]) -> [ExtensionCommand] {
        let byTime = commands.sorted { ($0.issuedAt, $0.id) < ($1.issuedAt, $1.id) }
        guard byTime.contains(where: { $0.follows != nil }) else { return byTime }
        let known = Dictionary(byTime.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let places = byTime.map { place(of: $0, among: known) }
        // Two that follow the same one keep their order by time.
        let order = byTime.indices.sorted { left, right in
            places[left] == places[right] ? left < right : places[left] < places[right]
        }
        return order.map { byTime[$0] }
    }

    /// This command with the last one waiting for its row as the one it ``follows``, when its time
    /// does not put it after that one. Unchanged otherwise.
    func placed(after waiting: [ExtensionCommand]) -> ExtensionCommand {
        guard let last = Self.inOrder(waiting.filter(isOfSameRow) + [self]).last, last.id != id else { return self }
        var placed = self
        placed.follows = Reference(last)
        return placed
    }

    /// Both check or uncheck the same row of the same account.
    private func isOfSameRow(as other: ExtensionCommand) -> Bool {
        if case .create = action { return false }
        if case .create = other.action { return false }
        return accountID == other.accountID && shown == other.shown
    }

    /// Where a command comes: at its own time, or some steps after the one at that time.
    private struct Place: Comparable {
        var issuedAt: Date
        var id: CommandID
        var step = 0

        init(_ command: ExtensionCommand) {
            issuedAt = command.issuedAt
            id = command.id
        }

        static func < (left: Place, right: Place) -> Bool {
            (left.issuedAt, left.id, left.step) < (right.issuedAt, right.id, right.step)
        }
    }

    private static func place(of command: ExtensionCommand, among known: [CommandID: ExtensionCommand]) -> Place {
        // From this command back to the first one; a damaged file could name one of its followers.
        var chain = [command]
        var seen: Set<CommandID> = [command.id]
        while let current = chain.last, let id = current.follows?.id, let earlier = known[id],
            earlier.isOfSameRow(as: current), seen.insert(id).inserted
        {
            chain.append(earlier)
        }
        var place = Place(chain.removeLast())
        for next in chain.reversed() {
            let own = Place(next)
            if place < own { place = own } else { place.step += 1 }
        }
        return place
    }
}
