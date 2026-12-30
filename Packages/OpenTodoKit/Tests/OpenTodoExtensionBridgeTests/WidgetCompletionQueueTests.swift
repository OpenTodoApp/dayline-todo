import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

// Audit R7: the Today widget decoded every queued share (title and notes, up to the share
// sheet's limits) on each timeline only to learn which of its rows were checked off, and an
// unreadable folder looked like an empty one. The widget's completions now have a folder of
// their own (`widget-changes/`; `completions/` in 1.0), an earlier build's are moved out of the
// shares once, and what cannot be read now is told apart from nothing.
//
// Unreadable files and folders are made without chmod (which root ignores in Linux CI): a
// folder takes a file's place, or a file a folder's.

/// A completion made in the widget.
private func completion(
    _ task: TaskID, account: String = "account-1", at date: Date = referenceNow, id: CommandID = .generate()
) -> ExtensionCommand {
    ExtensionCommand(id: id, accountID: account, action: .complete(task), issuedAt: date, source: .widget)
}

/// The reopen of a task the widget checked off.
private func reopening(
    _ task: TaskID, account: String = "account-1", at date: Date = referenceNow, id: CommandID = .generate()
) -> ExtensionCommand {
    ExtensionCommand(id: id, accountID: account, action: .reopen(task), issuedAt: date, source: .widget)
}

/// A Share save, by default with notes as large as the share sheet lets through.
private func sharing(
    _ title: String, notes: String? = String(repeating: "Notes ", count: 10_000), account: String = "account-1",
    at date: Date = referenceNow, id: CommandID = .generate(), task: TaskID = .generate()
) -> ExtensionCommand {
    ExtensionCommand(
        id: id, accountID: account, action: .create(taskID: task, title: title, notes: notes), issuedAt: date,
        source: .share)
}

/// Writes `command` where a build before audit R7 queued every command: `queue/`.
@discardableResult
private func queueAsEarlierBuild(_ command: ExtensionCommand, in container: SharedContainer, named name: String? = nil)
    throws -> URL
{
    let file = container.queueFolder.appendingPathComponent(name ?? SharedContainer.fileName(command.id))
    try FileManager.default.createDirectory(at: container.queueFolder, withIntermediateDirectories: true)
    try ExtensionCoder.encode(command).write(to: file)
    return file
}

/// The JSON files in `folder`, sorted.
private func names(in folder: URL) -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".json") }
        .sorted()
}

/// A folder in place of the file `item`: it cannot be read, as before the first unlock.
private func makeUnreadable(_ item: URL) throws {
    try? FileManager.default.removeItem(at: item)
    try FileManager.default.createDirectory(at: item, withIntermediateDirectories: true)
}

/// A file in place of `folder`: it cannot be listed.
private func makeUnlistable(_ folder: URL) throws {
    try? FileManager.default.removeItem(at: folder)
    try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("not a folder".utf8).write(to: folder)
}

@Suite("Widget completions apart from the shares (audit R7)")
struct WidgetCompletionQueueTests {
    @Test("A completion and a reopen go to widget-changes/, a share to shares/; the app reads both as one queue")
    func routing() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a", at: referenceNow)
        let undone = reopening("a", at: referenceNow.addingTimeInterval(1))
        let shared = sharing("Read later", at: referenceNow.addingTimeInterval(2))
        for command in [shared, undone, done] { try container.enqueue(command) }

        let widgetFiles = [done, undone].map { "\($0.id.rawValue).json" }.sorted()
        #expect(names(in: container.widgetChangesFolder) == widgetFiles)
        #expect(names(in: container.sharesFolder) == ["\(shared.id.rawValue).json"])
        #expect(container.queuedCommands() == [done, undone, shared], "Oldest first, across both folders")
        #expect(container.queuedCompletions() == .read([done, undone]), "The widget's own, never the share")
        #expect(container.queuedCommandIDs(for: "account-1") == [done.id, undone.id, shared.id])
    }

    @Test("Once the layout is recorded, the widget does not even list the shares' folder")
    func sharesNotOpened() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a")
        try container.enqueue(done)
        try container.enqueue(sharing("Read later"))
        #expect(container.moveLegacyCompletions(), "Nothing of an earlier build: done at once")
        #expect(container.hasMovedLegacyCompletions())

        // Were the widget to look at the shares, it could not read them.
        try makeUnlistable(container.sharesFolder)
        try makeUnlistable(container.queueFolder)
        #expect(container.queuedCompletions() == .read([done]))
        #expect(container.queuedCommandIDs(for: "account-1") == nil, "The sign-out question still sees it")
    }

    @Test("Before the move, a share is told from a completion by its size or its action alone")
    func earlierBuildsQueue() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a")
        try queueAsEarlierBuild(done, in: container)
        try queueAsEarlierBuild(sharing("Large"), in: container)
        // A small share whose text does not even decode: its action says it is no completion.
        let small = sharing("Small", notes: nil)
        let file = try queueAsEarlierBuild(small, in: container)
        var json = try #require(String(data: Data(contentsOf: file), encoding: .utf8))
        json = json.replacingOccurrences(of: "\"Small\"", with: "17")
        try Data(json.utf8).write(to: file)
        // A file larger than any completion can be is not read for the widget, whatever it holds.
        let large = completion("b")
        let padded = try ExtensionCoder.encode(large)
            + Data(repeating: UInt8(ascii: " "), count: SharedContainer.maximumCompletionFileSize)
        try padded.write(to: container.queueFolder.appendingPathComponent(SharedContainer.fileName(large.id)))

        #expect(!container.hasMovedLegacyCompletions())
        #expect(container.queuedCompletions() == .read([done]))
        #expect(container.queuedCommands().contains(large), "The app still takes it in")
    }

    @Test("A completion with the longest IDs is far below the size the widget reads in queue/")
    func completionSize() throws {
        let longest = String(repeating: "x", count: 64)
        let account = String(repeating: "\u{1}", count: 256)
        #expect(SharedAccount.isUsableID(account))
        for action in [ExtensionCommand.Action.complete(TaskID(longest)), .reopen(TaskID(longest))] {
            let command = ExtensionCommand(
                id: CommandID(longest), accountID: account, action: action, issuedAt: .distantFuture, source: .widget)
            let size = try ExtensionCoder.encode(command).count
            #expect(size < SharedContainer.maximumCompletionFileSize / 2, "\(size) bytes")
        }
    }

    @Test("A queue that cannot be read now is not an empty one")
    func unreadableIsNotEmpty() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.queuedCompletions() == .read([]), "No folder yet: nothing queued")

        let done = completion("a")
        try container.enqueue(done)
        container.moveLegacyCompletions()
        let blocked = container.widgetChangesFolder.appendingPathComponent("blocked.json")
        try makeUnreadable(blocked)
        #expect(container.queuedCompletions() == .unavailable, "A file that can't be read")
        #expect(container.queuedCompletions().commands == nil)
        try FileManager.default.removeItem(at: blocked)
        #expect(container.queuedCompletions() == .read([done]))

        let saved = container.url.appendingPathComponent("saved-completions")
        try FileManager.default.moveItem(at: container.widgetChangesFolder, to: saved)
        try makeUnlistable(container.widgetChangesFolder)
        #expect(container.queuedCompletions() == .unavailable, "A folder that can't be read")
        #expect(container.queuedCommandIDs(for: "account-1") == nil)
        try FileManager.default.removeItem(at: container.widgetChangesFolder)
        try FileManager.default.moveItem(at: saved, to: container.widgetChangesFolder)
        #expect(container.queuedCompletions() == .read([done]))
        try makeUnlistable(container.completionsFolder)
        #expect(container.queuedCompletions() == .unavailable, "What 1.0 left can't be read")
    }

    @Test("Before the move, an unreadable shares' folder leaves the widget's completions unknown too")
    func unreadableBeforeTheMove() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.enqueue(completion("a"))
        try makeUnlistable(container.queueFolder)
        #expect(container.queuedCompletions() == .unavailable)
        #expect(!container.moveLegacyCompletions(), "Not recorded as done while queue/ can't be read")
        #expect(!container.hasMovedLegacyCompletions())
    }

    @Test("Sign-out counts, retires and resets every folder; another account's saves stay")
    func signOutCoversBothFolders() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let doneA = completion("a", account: "A")
        let shareA = sharing("A's", account: "A")
        let doneB = completion("b", account: "B")
        let shareB = sharing("B's", account: "B")
        for command in [doneA, shareA, doneB, shareB] { try container.enqueue(command) }
        // An earlier build's completion of A, not moved yet.
        let legacyA = completion("c", account: "A")
        try queueAsEarlierBuild(legacyA, in: container)

        #expect(container.queuedCommandIDs(for: "A") == [doneA.id, shareA.id, legacyA.id])
        var counted: Set<CommandID>?
        #expect(try container.retire("A") { ids in counted = ids; return true })
        #expect(counted == [doneA.id, shareA.id, legacyA.id])
        #expect(Set(container.queuedCommands().map(\.id)) == [doneB.id, shareB.id])
        #expect(container.queuedCompletions() == .read([doneB]))
        #expect(throws: SharedContainerError.accountSignedOut) { try container.enqueue(completion("d", account: "A")) }

        // A launch while signed out: nobody can take anything in, every folder goes.
        try container.write(ExtensionCoder.encode(shareB), to: container.queueFile(shareB.id))
        try container.write(
            ExtensionCoder.encode(doneB),
            to: container.completionsFolder.appendingPathComponent(SharedContainer.fileName(doneB.id)))
        try container.reset()
        #expect(container.queuedCommands().isEmpty)
        #expect(container.queuedCompletions() == .read([]))
        for folder in [
            container.sharesFolder, container.widgetChangesFolder, container.completionsFolder, container.queueFolder,
        ] {
            #expect(!FileManager.default.fileExists(atPath: folder.path), "\(folder.lastPathComponent)")
        }
    }

    @Test("A command is removed from whichever folder holds it, also from two after a move stopped half way")
    func removal() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let moved = completion("a")
        let legacy = completion("b", at: referenceNow.addingTimeInterval(1))
        try container.enqueue(moved)
        try queueAsEarlierBuild(legacy, in: container)
        // The same command in both folders (copied, not moved, by an interrupted process).
        try queueAsEarlierBuild(moved, in: container)
        #expect(container.queuedCommands() == [moved, legacy], "Each command once")
        #expect(container.queuedCompletions() == .read([moved, legacy]))

        container.removeCommand(moved.id)
        container.removeCommand(legacy.id)
        #expect(container.queuedCommands().isEmpty)
        #expect(names(in: container.queueFolder).isEmpty && names(in: container.widgetChangesFolder).isEmpty)

        // The intake's removal leaves a replacement it did not read.
        let original = completion("c")
        try queueAsEarlierBuild(original, in: container)
        var replacement = original
        replacement.issuedAt = referenceNow.addingTimeInterval(60)
        try container.enqueue(replacement)
        container.removeCommand(ifMatching: original)
        #expect(container.queuedCommands() == [replacement])
    }

    @Test("A failed reopen keeps the queued completion and a retry protects another account's replacement")
    func retryReopen() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a", at: referenceNow.addingTimeInterval(-60))
        try queueAsEarlierBuild(done, in: container)
        let undo = WidgetCompletion.Reopening(command: reopening("a"), withdrawn: [done.id])
        try makeUnlistable(container.widgetChangesFolder)
        #expect(throws: (any Error).self) { try container.enqueueReopening(undo) }
        #expect(container.queuedCommands() == [done])
        try FileManager.default.removeItem(at: container.widgetChangesFolder)
        let replacement = completion("a", account: "B", at: done.issuedAt, id: done.id)
        try queueAsEarlierBuild(replacement, in: container)
        try container.enqueueReopening(undo)
        #expect(container.queuedCommands() == [replacement, undo.command])
    }

    @Test("The most recent action wins when a completion and its reopen coexist")
    func overlappingReopen() {
        let state = todayState(items: [item("a")])
        var commands = [completion("a", at: referenceNow.addingTimeInterval(-60)), reopening("a")]
        func completed() -> Bool? {
            WidgetTodayContent.make(state: state, queued: commands, now: referenceNow, calendar: utcCalendar)
                .rows.first?.isCompleted
        }
        #expect(completed() == false)
        commands.append(completion("a", at: referenceNow.addingTimeInterval(1)))
        commands.append(reopening("a", account: "B", at: referenceNow.addingTimeInterval(2)))
        #expect(completed() == true)
    }

    @Test("A reopen tapped before the move withdraws the earlier build's completion")
    func reopenWithdrawsLegacyCompletion() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: [item("a")]))
        let done = completion("a", at: referenceNow.addingTimeInterval(-60))
        try queueAsEarlierBuild(done, in: container)

        let reopening = try WidgetCompletion.reopen(
            taskID: "a", drawnFor: "account-1", state: container.readState(),
            queued: container.queuedCompletions().commands ?? [], at: referenceNow
        ).get()
        #expect(reopening.withdrawn == [done.id])
        try container.enqueueReopening(reopening)
        #expect(container.queuedCommands() == [reopening.command])
    }
}

@Suite("Moving an earlier build's widget completions (audit R7)")
struct LegacyCompletionMoveTests {
    /// The queue as a build before audit R7 left it: every command in `queue/`, with what can
    /// never be applied and what a newer build wrote.
    private struct EarlierQueue {
        let completeA = completion("a", account: "A", at: referenceNow, id: "complete-a")
        let reopenA = reopening("a", account: "A", at: referenceNow.addingTimeInterval(1), id: "reopen-a")
        let shareA = sharing("A's", account: "A", at: referenceNow.addingTimeInterval(2), id: "share-a", task: "new")
        let completeB = completion("b", account: "B", at: referenceNow.addingTimeInterval(3), id: "complete-b")
        let newer = ExtensionCommand(
            id: "newer", accountID: "A", action: .complete("n"), issuedAt: referenceNow, source: .widget,
            version: ExtensionSchema.version + 1)

        /// The completions and the reopen, by file name, with their bytes.
        var moving: [String: Data] = [:]

        init(in container: SharedContainer) throws {
            for command in [completeA, reopenA, completeB] {
                let file = try queueAsEarlierBuild(command, in: container)
                moving[file.lastPathComponent] = try Data(contentsOf: file)
            }
            try queueAsEarlierBuild(shareA, in: container)
            try queueAsEarlierBuild(newer, in: container)
            try queueAsEarlierBuild(completeA, in: container, named: "misnamed.json")
            try Data("{\"version\": 1, \"id\": 3}".utf8).write(
                to: container.queueFolder.appendingPathComponent("damaged.json"))
        }
    }

    @Test("Each completion is moved as it is; the rest stays; the app takes in the same commands")
    func move() throws {
        let moved = TemporaryContainer()
        let untouched = TemporaryContainer()
        defer {
            moved.cleanUp()
            untouched.cleanUp()
        }
        let container = moved.container
        let earlier = try EarlierQueue(in: container)
        _ = try EarlierQueue(in: untouched.container)
        let seenBefore = container.queuedCompletions()
        let filesBefore = names(in: container.queueFolder).count

        #expect(container.moveLegacyCompletions())
        #expect(container.hasMovedLegacyCompletions())
        #expect(names(in: container.completionsFolder) == earlier.moving.keys.sorted())
        for (name, bytes) in earlier.moving {
            #expect(try Data(contentsOf: container.completionsFolder.appendingPathComponent(name)) == bytes, "\(name)")
        }
        #expect(
            names(in: container.queueFolder)
                == ["\(earlier.shareA.id.rawValue).json", "damaged.json", "misnamed.json", "newer.json"].sorted(),
            "Shares, damaged files and other versions stay for the intake")
        #expect(
            names(in: container.queueFolder).count + names(in: container.completionsFolder).count == filesBefore,
            "Nothing copied, nothing lost")

        // What the widget sees and what the app takes in did not change.
        #expect(container.queuedCompletions() == seenBefore)
        #expect(seenBefore == .read([earlier.completeA, earlier.reopenA, earlier.completeB]))
        #expect(container.queuedCommands() == untouched.container.queuedCommands())
        #expect(container.queuedCommandIDs(for: "A") == untouched.container.queuedCommandIDs(for: "A"))

        // Done once: a second call changes nothing.
        #expect(container.moveLegacyCompletions())
        #expect(names(in: container.completionsFolder) == earlier.moving.keys.sorted())
    }

    @Test("A file that can't be read is waited for; what could be moved is, and the next call finishes")
    func waitsForUnreadable() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a")
        try queueAsEarlierBuild(done, in: container)
        let blocked = container.queueFolder.appendingPathComponent("blocked.json")
        try makeUnreadable(blocked)

        #expect(!container.moveLegacyCompletions())
        #expect(!container.hasMovedLegacyCompletions(), "It may be a completion")
        #expect(names(in: container.completionsFolder) == ["\(done.id.rawValue).json"])
        #expect(container.queuedCompletions() == .unavailable, "The widget can't know yet either")

        try FileManager.default.removeItem(at: blocked)
        #expect(container.moveLegacyCompletions())
        #expect(container.queuedCompletions() == .read([done]))
    }

    @Test("An old file that came back after its move is not kept twice")
    func cameBack() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a")
        let file = try queueAsEarlierBuild(done, in: container)
        let bytes = try Data(contentsOf: file)
        #expect(container.moveLegacyCompletions())
        // An earlier build on another device restored the old layout (not expected; never two copies).
        try FileManager.default.removeItem(at: container.layoutFile)
        try bytes.write(to: file)

        #expect(container.moveLegacyCompletions())
        #expect(names(in: container.queueFolder).isEmpty)
        #expect(names(in: container.completionsFolder) == ["\(done.id.rawValue).json"])
        #expect(container.queuedCommands() == [done])
    }

    @Test("A damaged layout record reads as not moved: the widget keeps looking in queue/")
    func damagedRecord() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let done = completion("a")
        try queueAsEarlierBuild(done, in: container)
        try FileManager.default.createDirectory(at: container.url, withIntermediateDirectories: true)
        try Data(#"{"version":99,"completionsApart":true}"#.utf8).write(to: container.layoutFile)
        #expect(!container.hasMovedLegacyCompletions())
        #expect(container.queuedCompletions() == .read([done]))
        try Data("{".utf8).write(to: container.layoutFile)
        #expect(!container.hasMovedLegacyCompletions())
        #expect(container.queuedCompletions() == .read([done]))
        #expect(container.moveLegacyCompletions())
        #expect(container.hasMovedLegacyCompletions())
        #expect(container.queuedCompletions() == .read([done]))
    }
}

@Suite("Reading the widgets' Today state (audit R7)")
struct SharedStateReadTests {
    @Test("Missing, damaged or of another version is nothing; unreadable is not")
    func cases() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.stateRead() == .missing)

        let state = todayState(items: [item("a")])
        try container.writeState(state)
        #expect(container.stateRead() == .state(state))
        let written = try Data(contentsOf: container.stateFile)

        try Data("{".utf8).write(to: container.stateFile)
        #expect(container.stateRead() == .missing)
        var other = state
        other.version = ExtensionSchema.version + 1
        try ExtensionCoder.encode(other).write(to: container.stateFile)
        #expect(container.stateRead() == .missing)

        // Before the first unlock after a restart the file is there but can't be read.
        try makeUnreadable(container.stateFile)
        #expect(container.stateRead() == .unavailable)
        #expect(container.readState() == nil)

        try FileManager.default.removeItem(at: container.stateFile)
        try written.write(to: container.stateFile)
        try container.retire("account-1") { _ in true }
        try written.write(to: container.stateFile)
        #expect(container.stateRead() == .state(.signedOut), "A retired account's list is never shown")
    }
}

@Suite("The Today widget's timeline (audit R7)")
struct WidgetTodayTimelineTests {
    private let calendar = utcCalendar

    /// What the widget showed before audit R7: every command decoded, nothing unreadable.
    private func earlierTimeline(_ container: SharedContainer, now: Date, calendar: Calendar)
        -> [WidgetTodayTimeline.Entry]
    {
        let state = container.readState()
        let dates = WidgetTodayContent.timelineDates(state: state, now: now, calendar: calendar)
        guard !dates.isEmpty else {
            return [.init(date: now, content: .make(state: state, queued: [], now: now, calendar: calendar))]
        }
        let queued = container.queuedCommands()
        return dates.map { .init(date: $0, content: .make(state: state, queued: queued, now: $0, calendar: calendar)) }
    }

    @Test("Shows what the earlier timeline showed, from the compact completions only")
    func sameAsBefore() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let today = CalendarDay(referenceNow, in: calendar)
        try container.writeState(
            todayState(items: [item("a", due: today), item("b", due: today), item("c", due: today, evening: true)]))
        try container.enqueue(completion("a", at: referenceNow.addingTimeInterval(-60)))
        try container.enqueue(completion("c", account: "other"))
        try container.enqueue(sharing("Read later"))
        try queueAsEarlierBuild(completion("b", at: referenceNow.addingTimeInterval(-30)), in: container)

        let timeline = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(timeline.entries == earlierTimeline(container, now: referenceNow, calendar: calendar))
        #expect(timeline.reload == .atEnd)
        #expect(timeline.entries.first?.content.rows.filter(\.isCompleted).map(\.id) == ["a", "b"])
        #expect(timeline.entries.count == 2, "Now, and the next day start")
    }

    @Test("Locked after a restart: not ready rather than empty or signed out, and read again later")
    func stateUnavailable() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(items: [item("a", due: CalendarDay(referenceNow, in: calendar))])
        try container.writeState(state)
        let written = try Data(contentsOf: container.stateFile)
        try makeUnreadable(container.stateFile)

        let locked = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(locked.entries == [.init(date: referenceNow, content: .notReady)])
        #expect(locked.reload == .after(referenceNow.addingTimeInterval(WidgetTodayTimeline.retryInterval)))

        // Unlocked: the next look shows the list.
        try FileManager.default.removeItem(at: container.stateFile)
        try written.write(to: container.stateFile)
        let later = referenceNow.addingTimeInterval(WidgetTodayTimeline.retryInterval)
        let unlocked = WidgetTodayTimeline.read(from: container, now: later, calendar: calendar)
        #expect(unlocked.entries.first?.content.rows.map(\.id) == ["a"])
        #expect(unlocked.reload == .atEnd)
    }

    @Test("Whose list it is can't be looked up now: nothing of it is shown, and it is read again later")
    func ownerUnverifiable() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(items: [item("a", due: CalendarDay(referenceNow, in: calendar))])
        try container.writeState(state)
        let inbox = WidgetListID(account: "account-1", place: .inbox(nil))
        let retry = WidgetTodayTimeline.Reload.after(
            referenceNow.addingTimeInterval(WidgetTodayTimeline.retryInterval))

        for record in [container.retiredFile, container.withheldFile] {
            try makeUnreadable(record)
            let today = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
            #expect(today.entries == [.init(date: referenceNow, content: .notReady)])
            #expect(today.reload == retry)
            let list = WidgetTodayTimeline.read(list: inbox, from: container, now: referenceNow, calendar: calendar)
            #expect(list.entries.map(\.content.status) == [.notReady])
            #expect(list.reload == retry)

            // The app has no reason to reload the widget afterwards: the state is what it was.
            try FileManager.default.removeItem(at: record)
            #expect(try !container.writeState(state))
            let later = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
            #expect(later.entries.first?.content.rows.map(\.id) == ["a"])
        }

        // A damaged record stays as it is, so looking again would not help: signed out, as before.
        try Data("{".utf8).write(to: container.retiredFile)
        let damaged = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(damaged.entries.map(\.content.status) == [.signedOut])
        #expect(damaged.reload == .never)
    }

    @Test("Nothing from the app, or signed out: one entry, read again when the app reloads the widget")
    func waitsForTheApp() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let none = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(none == WidgetTodayTimeline(entries: [.init(date: referenceNow, content: .notReady)], reload: .never))
        #expect(WidgetTodayTimeline.read(from: nil, now: referenceNow, calendar: calendar) == none, "No App Group")

        try container.writeState(.signedOut)
        // The queue is not read for a signed-out widget: an unreadable one changes nothing.
        try makeUnlistable(container.widgetChangesFolder)
        let signedOut = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(signedOut.entries.map(\.content.status) == [.signedOut])
        #expect(signedOut.reload == .never)
    }

    @Test("Completions that can't be read now: the list with nothing checked, read again later")
    func completionsUnavailable() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let today = CalendarDay(referenceNow, in: calendar)
        try container.writeState(todayState(items: [item("a", due: today), item("b", due: today)]))
        try container.enqueue(completion("a"))
        try makeUnreadable(container.widgetChangesFolder.appendingPathComponent("blocked.json"))

        let timeline = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(timeline.entries.first?.content.rows.map(\.id) == ["a", "b"])
        #expect(timeline.entries.allSatisfy { !$0.content.rows.contains(where: \.isCompleted) })
        #expect(timeline.entries.first?.content.openCount == 2)
        #expect(timeline.reload == .after(referenceNow.addingTimeInterval(WidgetTodayTimeline.retryInterval)))
    }

    @Test("Another account signed in: its list, without the first account's completions")
    func accountSwitch() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let today = CalendarDay(referenceNow, in: calendar)
        try container.writeState(todayState(account: "A", items: [item("a", due: today)]))
        try container.enqueue(completion("a", account: "A"))
        #expect(
            WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar).entries.first?.content.rows
                .map(\.isCompleted) == [true])

        // B signs in on the same device; A's completion is still queued (B's app drops it later).
        try container.writeState(todayState(account: "B", items: [item("a", due: today)]))
        let timeline = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        #expect(timeline.entries.allSatisfy { $0.content.account?.id == "B" })
        #expect(timeline.entries.first?.content.rows.map(\.isCompleted) == [false])
    }

    @Test("At the day start a task checked off the day before is gone, and today's turn overdue")
    func dayBoundary() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let today = CalendarDay(referenceNow, in: calendar)
        try container.writeState(
            todayState(items: [item("done", due: today), item("open", due: today)]))
        try container.enqueue(completion("done", at: referenceNow))

        let timeline = WidgetTodayTimeline.read(from: container, now: referenceNow, calendar: calendar)
        let midnight = try #require(today.adding(days: 1).start(in: calendar))
        #expect(timeline.entries.map(\.date) == [referenceNow, midnight])
        #expect(timeline.entries[0].content.rows.map(\.id) == ["done", "open"])
        #expect(timeline.entries[1].content.rows.map(\.id) == ["open"])
        #expect(timeline.entries[1].content.rows.map(\.isOverdue) == [true])
    }

    @Test("Across a clock change the entries are at the account's day starts, and a new time zone moves them")
    func clockChange() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        // Saturday 28 March 2026, 21:00 in Berlin; the clocks go forward that night.
        let now = try #require(berlin.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 21)))
        let saturday = CalendarDay(now, in: berlin)
        try container.writeState(
            SharedTodayState(
                account: SharedAccount(id: "account-1"),
                today: TodaySnapshot(
                    generatedAt: now, items: [item("a", due: saturday)], coveredThrough: saturday.adding(days: 2))))

        let timeline = WidgetTodayTimeline.read(from: container, now: now, calendar: berlin)
        let starts = timeline.entries.dropFirst().map(\.date)
        let expected = (1...3).compactMap { saturday.adding(days: $0).start(in: berlin) }
        #expect(expected.count == 3)
        #expect(starts == expected)
        #expect(starts[1].timeIntervalSince(starts[0]) == 23 * 3_600, "Sunday has 23 hours")
        #expect(timeline.entries.allSatisfy { berlin.component(.hour, from: $0.date) == 0 || $0.date == now })

        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let moved = WidgetTodayTimeline.read(from: container, now: now, calendar: tokyo)
        #expect(moved.entries.dropFirst().allSatisfy { tokyo.component(.hour, from: $0.date) == 0 })
        #expect(moved.entries.map(\.date) != timeline.entries.map(\.date))
    }
}
