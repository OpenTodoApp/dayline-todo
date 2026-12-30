import Foundation
import OpenTodoModel
import OpenTodoWatchBridge
import Testing
@testable import OpenTodoExtensionBridge

/// A fresh shared folder in the temporary directory, removed by `cleanUp()`.
struct TemporaryContainer {
    let container: SharedContainer

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExtensionBridgeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: url)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: container.url)
    }
}

extension SharedContainer {
    /// Where 1.0 kept every share, and before audit R7 the widget's commands too.
    func queueFile(_ id: CommandID) -> URL {
        queueFolder.appendingPathComponent(Self.fileName(id), isDirectory: false)
    }
}

let referenceNow = Date(timeIntervalSince1970: 1_773_223_200)

var utcCalendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
    return calendar
}

func todayState(account: String? = "account-1", items: [TodaySnapshot.Item], totalCount: Int? = nil)
    -> SharedTodayState
{
    SharedTodayState(
        account: account.map(SharedAccount.init(id:)),
        today: TodaySnapshot(generatedAt: referenceNow, items: items, totalCount: totalCount))
}

func item(_ id: TaskID, due: CalendarDay? = nil, overdue: Bool = false, evening: Bool = false) -> TodaySnapshot.Item {
    TodaySnapshot.Item(
        id: id, title: "Task \(id.rawValue)", due: due.map { Due.allDay($0) }, isOverdue: overdue, isEvening: evening)
}

@Suite("Shared container")
struct SharedContainerTests {
    @Test("The Today state is written, read back, and not rewritten when nothing changed")
    func stateRoundTrip() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.readState() == nil, "Nothing written yet")

        let state = todayState(items: [item("a")])
        #expect(try container.writeState(state))
        #expect(container.readState() == state)

        var later = state
        later.today.generatedAt = referenceNow.addingTimeInterval(60)
        #expect(try !container.writeState(later), "Only the time differs: no write, no reload")

        let changed = todayState(items: [item("a"), item("b")])
        #expect(try container.writeState(changed))
        #expect(container.readState()?.today.items.map(\.id) == ["a", "b"])
    }

    @Test("An unchanged list becomes current at the account day start, even over the spring clock change")
    func newAccountDay() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        var calendar = utcCalendar
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let midnight = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 29)))
        var state = todayState(items: [])
        state.today.dayStartMinutes = 240
        let folder = temporary.container
        state.today.generatedAt = midnight.addingTimeInterval(-60)
        #expect(try folder.writeState(state, calendar: calendar))
        // In Berlin 02:00 jumps to 03:00. Three elapsed hours reach 04:00.
        state.today.generatedAt = midnight.addingTimeInterval(3 * 3600 - 1)
        #expect(try !folder.writeState(state, calendar: calendar))
        state.today.generatedAt = midnight.addingTimeInterval(3 * 3600)
        #expect(try folder.writeState(state, calendar: calendar))
        #expect(folder.readState() == state)
        #expect(try !folder.writeState(state, calendar: calendar))
    }

    @Test("The whole shared folder is kept out of backups, before its first file; a failed mark costs nothing")
    func keptOutOfBackups() throws {
        struct Refused: Error {}
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var marks: [(url: URL, isEmpty: Bool)] = []
        let mark: (URL) throws -> Void = { url in
            let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["?"]
            marks.append((url, contents.isEmpty))
        }

        container.keepOutOfBackups(mark)
        // The folder that holds today.json, the queue and the open request, while empty.
        #expect(marks.map(\.url) == [container.url])
        #expect(marks.first?.isEmpty == true)
        let inside = container.url.standardizedFileURL.path + "/"
        for file in [
            container.stateFile, container.sharesFolder, container.widgetChangesFolder, container.openRequestFile,
        ] {
            #expect(file.standardizedFileURL.path.hasPrefix(inside), "\(file.lastPathComponent)")
        }

        // Every launch marks it again; a mark that fails leaves the folder usable.
        #expect(try container.writeState(todayState(items: [item("a")])))
        container.keepOutOfBackups(mark)
        #expect(marks.count == 2 && marks.last?.isEmpty == false)
        container.keepOutOfBackups { _ in throw Refused() }
        #expect(container.readState()?.today.items.map(\.id) == ["a"])
    }

    @Test("Every launch sets the file protection of the folder and everything an earlier build left in it")
    func protectsExistingFiles() throws {
        struct Refused: Error {}
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var protected: [String] = []
        container.protectExistingFiles { protected.append($0.lastPathComponent) }
        #expect(protected.isEmpty, "No folder yet")

        try container.writeState(todayState(items: [item("a")]))
        try container.enqueue(
            ExtensionCommand(
                id: "c1", accountID: "account-1", action: .create(taskID: "new", title: "Milk", notes: nil),
                issuedAt: referenceNow, source: .share))
        try container.requestOpen(.quickAdd, at: referenceNow)
        // One refusal does not keep the rest from being protected.
        container.protectExistingFiles { file in
            protected.append(file.lastPathComponent)
            throw Refused()
        }
        // The queue's lock (audit 1) is a file of the folder too.
        #expect(
            Set(protected) == [
                container.url.lastPathComponent, "today.json", "shares", "c1.json", "open-request.json", "queue.lock",
            ])
        #expect(protected.count == 6)

        container.protectExistingFiles()
        #expect(container.readState()?.today.items.map(\.id) == ["a"])
        #expect(container.queuedCommands().map(\.id) == ["c1"])
    }

    @Test("Files are written whole, and on iPhone and Watch encrypted until the first unlock")
    func writingOptions() {
        #expect(SharedContainer.writingOptions.contains(.atomic))
        #if os(iOS) || os(watchOS)
        #expect(SharedContainer.writingOptions.contains(.completeFileProtectionUntilFirstUserAuthentication))
        #endif
    }

    @Test("Signed out carries no tasks, even when built with some")
    func signedOutIsEmpty() {
        let state = todayState(account: nil, items: [item("a")])
        #expect(state.account == nil)
        #expect(state.today.items.isEmpty)
        #expect(state == .signedOut)
    }

    @Test("A state of another schema version or a damaged file reads as nothing")
    func otherVersion() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var state = todayState(items: [item("a")])
        state.version = ExtensionSchema.version + 1
        try container.writeState(state)
        #expect(container.readState() == nil)

        try Data("{not json".utf8).write(to: container.stateFile)
        #expect(container.readState() == nil)
    }

    @Test("Queued commands come back oldest first and leave one by one")
    func queueOrder() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let late = ExtensionCommand(
            id: "c2", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow.addingTimeInterval(5),
            source: .widget)
        let early = ExtensionCommand(
            id: "c1", accountID: "account-1", action: .create(taskID: "new", title: "Milk", notes: nil),
            issuedAt: referenceNow, source: .share)
        try container.enqueue(late)
        try container.enqueue(early)
        try container.enqueue(early)  // the same command again replaces its file
        #expect(container.queuedCommands() == [early, late])

        container.removeCommand("c1")
        #expect(container.queuedCommands() == [late])
        container.removeAllCommands()
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A damaged command is removed; one of another schema version waits for its app")
    func damagedAndForeignCommands() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let good = ExtensionCommand(
            id: "good", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow, source: .widget)
        try container.enqueue(good)
        var newer = good
        newer.id = "newer"
        newer.version = ExtensionSchema.version + 1
        try container.enqueue(newer)
        // The widget's completions have their own folder (audit R7); a damaged file can be in either.
        try FileManager.default.createDirectory(at: container.queueFolder, withIntermediateDirectories: true)
        let damaged = container.queueFolder.appendingPathComponent("damaged.json")
        try Data("{\"version\": 1, \"id\": 3}".utf8).write(to: damaged)
        // A valid command stored under another ID's name is not trusted either.
        let misnamed = container.queueFolder.appendingPathComponent("other.json")
        try ExtensionCoder.encode(good).write(to: misnamed)

        #expect(container.queuedCommands() == [good])
        #expect(!FileManager.default.fileExists(atPath: damaged.path))
        #expect(!FileManager.default.fileExists(atPath: misnamed.path))
        // A completion is queued in its own folder (audit R7), and left there too.
        #expect(
            FileManager.default.fileExists(
                atPath: container.widgetChangesFolder.appendingPathComponent("newer.json").path),
            "Left for an app that speaks its version")
    }

    @Test("A command ID that cannot be a file name is refused")
    func malformedID() {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let command = ExtensionCommand(
            id: "../../escape", accountID: "account-1", action: .complete("a"), issuedAt: referenceNow,
            source: .widget)
        #expect(throws: SharedContainerError.malformedCommandID) { try temporary.container.enqueue(command) }
        #expect(temporary.container.queuedCommands().isEmpty)
    }

    @Test("An open request is taken once, and only while fresh")
    func openRequest() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        try container.requestOpen(.quickAdd, at: referenceNow)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(10))?.place == .quickAdd)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(11)) == nil, "Taken already")

        try container.requestOpen(.quickAdd, at: referenceNow)
        #expect(container.takeOpenRequest(now: referenceNow.addingTimeInterval(SharedOpenRequest.lifetime + 1)) == nil)
        #expect(container.takeOpenRequest(now: referenceNow) == nil, "A stale request is discarded")
    }

    @Test("An open request survives a failed claim and cannot be replaced without the lock")
    func cannotClaimOpenRequest() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.requestOpen(.quickAdd, at: referenceNow)
        try SharedContainerWidgetCleanupTests.blockWrites(container, true)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)
        #expect(throws: SharedContainerError.lockUnavailable) {
            try container.requestOpen(.quickAdd, at: referenceNow.addingTimeInterval(1))
        }
        try SharedContainerWidgetCleanupTests.blockWrites(container, false)
        #expect(container.takeOpenRequest(now: referenceNow)?.requestedAt == referenceNow)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)
    }

    @Test("Reset leaves the signed-out state and nothing queued")
    func reset() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(items: [item("a")]))
        try container.enqueue(
            ExtensionCommand(accountID: "account-1", action: .complete("a"), issuedAt: referenceNow, source: .widget))
        try container.requestOpen(.quickAdd, at: referenceNow)

        try container.reset()
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommands().isEmpty)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)
    }

    @Test("After a sign-out, reset removes that account's commands only; without one, every command")
    func resetForAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let forA = share("For A", account: "A")
        let forB = share("For B", account: "B")
        try container.enqueue(forA)
        try container.enqueue(forB)
        try container.requestOpen(.quickAdd, at: referenceNow)

        try container.reset(retiring: "A")
        #expect(container.queuedCommands() == [forB], "What B queued is never removed by A's cleanup")
        #expect(container.isRetired("A"))
        #expect(!container.isRetired("B"))
        #expect(container.readState() == .signedOut)
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        try container.reset()
        #expect(container.queuedCommands().isEmpty, "A launch while signed out: nobody can take them in")
    }

    @Test("Commands survive encoding with every action")
    func commandCoding() throws {
        let commands = [
            ExtensionCommand(accountID: "a", action: .complete("t"), issuedAt: referenceNow, source: .widget),
            ExtensionCommand(
                accountID: "a", action: .create(taskID: "n", title: "Read “this”", notes: "https://example.com/x"),
                issuedAt: referenceNow, source: .share),
        ]
        for command in commands {
            let decoded = try ExtensionCoder.decode(ExtensionCommand.self, from: ExtensionCoder.encode(command))
            #expect(decoded == command)
        }
    }
}

/// A Share save for `account`.
private func share(_ title: String, account: String, id: CommandID = .generate()) -> ExtensionCommand {
    ExtensionCommand(
        id: id, accountID: account, action: .create(taskID: .generate(), title: title, notes: nil),
        issuedAt: referenceNow,
        source: .share)
}

/// Audit 1: what the extensions saved is never lost unannounced at sign-out. The app and an
/// extension are separate processes; the queue's lock and the retired accounts are what
/// they share.
@Suite("Shared container: sign-out and the extensions' saves")
struct SharedContainerSignOutTests {
    @Test("The queue is counted per account; a file of another version counts when it names the account")
    func countsPerAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.queuedCommandIDs(for: "A") == [], "No queue yet: nothing waiting")

        let first = share("First", account: "A", id: "a1")
        try container.enqueue(first)
        try container.enqueue(share("Other account", account: "B", id: "b1"))
        var newer = share("Newer build", account: "A", id: "a2")
        newer.version = ExtensionSchema.version + 1
        try container.enqueue(newer)
        // Damaged, or named after another ID: never applied, so never lost either.
        try Data("{\"version\": 1, \"id\": 3}".utf8).write(to: container.sharesFolder.appendingPathComponent("x.json"))
        try ExtensionCoder.encode(first).write(to: container.sharesFolder.appendingPathComponent("misnamed.json"))

        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
        #expect(container.queuedCommandIDs(for: "B") == ["b1"])
        #expect(
            FileManager.default.fileExists(atPath: container.sharesFolder.appendingPathComponent("x.json").path),
            "Counting removes nothing")

        // Another version without an account this build can read: it may be anybody's.
        try Data("{\"version\": 99, \"who\": \"A\"}".utf8).write(
            to: container.sharesFolder.appendingPathComponent("future.json"))
        #expect(container.queuedCommandIDs(for: "A") == nil)
    }

    @Test("A queue that cannot be read is unknown, never empty")
    func unreadableIsUnknown() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.enqueue(share("Read later", account: "A", id: "a1"))
        // A directory in place of a file and vice versa fail even as root in Linux CI.
        let files = FileManager.default
        let unreadable = container.sharesFolder.appendingPathComponent("blocked.json")
        try files.createDirectory(at: unreadable, withIntermediateDirectories: false)
        #expect(container.queuedCommandIDs(for: "A") == nil, "A file that can't be read")
        try files.removeItem(at: unreadable)

        let saved = container.url.appendingPathComponent("saved-queue")
        try files.moveItem(at: container.sharesFolder, to: saved)
        let blocker = container.url.appendingPathComponent("shares", isDirectory: false)
        try Data().write(to: blocker)
        #expect(container.queuedCommandIDs(for: "A") == nil, "A folder that can't be read")
        #expect(container.queuedCommands().isEmpty, "What the intake reads: nothing it could take in")
        try files.removeItem(at: blocker)
        try files.createSymbolicLink(at: blocker, withDestinationURL: saved)
        #expect(container.queuedCommandIDs(for: "A") == nil, "A link cannot establish the queue's contents")
        try files.removeItem(at: blocker)
        try files.moveItem(at: saved, to: container.sharesFolder)
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
    }

    @Test("Retiring an account fences it in every writer, removes its saves only, and keeps another account's")
    func retireFences() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: [item("a")]))
        try container.enqueue(share("Waiting", account: "A", id: "a1"))
        try container.enqueue(share("B's", account: "B", id: "b1"))
        try container.requestOpen(.quickAdd, at: referenceNow)

        var seen: Set<CommandID>?
        #expect(
            try container.retire("A") { waiting in
                seen = waiting
                return true
            })
        #expect(seen == ["a1"], "Decided on exactly what was waiting")
        #expect(container.isRetired("A"))
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommandIDs(for: "A") == [])
        #expect(container.queuedCommandIDs(for: "B") == ["b1"])
        #expect(container.takeOpenRequest(now: referenceNow) == nil)

        // A save, a widget's completion and a publisher that is still stopping: refused.
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.enqueue(share("Late", account: "A"))
        }
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.writeState(todayState(account: "A", items: [item("a")]))
        }
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommandIDs(for: "A") == [])
        // Another account works as before.
        try container.writeState(todayState(account: "B", items: []))
        try container.enqueue(share("B's next", account: "B", id: "b2"))
        #expect(container.queuedCommandIDs(for: "B") == ["b1", "b2"])
    }

    @Test("A retirement the question did not cover changes nothing")
    func refusedRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let state = todayState(account: "A", items: [item("a")])
        try container.writeState(state)
        try container.enqueue(share("Waiting", account: "A", id: "a1"))

        #expect(try !container.retire("A") { _ in false })
        #expect(!container.isRetired("A"))
        #expect(container.readState() == state)
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
        try container.enqueue(share("Still welcome", account: "A", id: "a2"))
        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
    }

    @Test("The Share extension saves nothing for a retired account, also while its state still names it")
    func shareAfterRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: []))
        let draft = try #require(SharedTaskDraft(items: SharedItems(texts: ["Late"])))
        // The sheet opened for A before the sign-out.
        #expect(container.shareDestination() == .inbox(SharedAccount(id: "A")))

        try container.retire("A") { _ in true }
        #expect(container.shareDestination() == .signedOut)
        let result = try container.queueSharedTask(draft, at: referenceNow, shownFor: SharedAccount(id: "A"))
        #expect(result == .notSignedIn, "The sheet keeps the draft")
        #expect(container.queuedCommandIDs(for: "A") == [])

        // The signed-out state could not be written, the retirement was: still fenced.
        let stale = SharedContainer(url: container.url)
        try ExtensionCoder.encode(todayState(account: "A", items: [])).write(to: stale.stateFile)
        #expect(stale.shareDestination() == .signedOut)
        #expect(try stale.queueSharedTask(draft, at: referenceNow) == .notSignedIn)
    }

    @Test("The queue's lock excludes every other holder, also another process's view of the folder")
    func lockIsExclusive() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let app = temporary.container
        let extensionView = SharedContainer(url: app.url)
        _ = try app.withQueueLock {
            #expect(throws: SharedContainerError.lockUnavailable) {
                try extensionView.withQueueLock(waiting: false) {}
            }
        }
        // Released: the next holder gets it at once.
        try extensionView.withQueueLock(waiting: false) {}
    }

    @Test("Damaged retirement data does not reopen a signed-out account")
    func damagedRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.retire("A") { _ in true }
        try Data("{".utf8).write(to: container.retiredFile)
        #expect(container.isRetired("A"))
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.enqueue(share("Too late", account: "A", id: "a1"))
        }
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.writeState(todayState(account: "A", items: []))
        }
        #expect(container.queuedCommandIDs(for: "A") == [])
    }

    @Test("A blocked account is told from a retired one: a record that can't be read or is damaged says neither")
    func retirementEvidence() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        #expect(container.retirement(of: "A") == .notRetired, "No record: nobody signed out yet")
        try container.retire("A") { _ in true }
        #expect(container.retirement(of: "A") == .retired)
        #expect(container.retirement(of: "B") == .notRetired)

        try Data("{".utf8).write(to: container.retiredFile)
        #expect(container.retirement(of: "A") == .unknown)
        #expect(container.isRetired("A") && container.isRetired("B"), "Blocked all the same")
        try FileManager.default.removeItem(at: container.retiredFile)
        try FileManager.default.createDirectory(at: container.retiredFile, withIntermediateDirectories: false)
        #expect(container.retirement(of: "A") == .unreadable)
        #expect(container.isRetired("A") && container.isRetired("B"))
    }

    @Test("A retirement that cannot be recorded removes nothing")
    func unrecordableRetirement() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(todayState(account: "A", items: []))
        try container.enqueue(share("Waiting", account: "A", id: "a1"))
        // Where the retired accounts are kept is a folder: the file can't be written.
        try FileManager.default.createDirectory(at: container.retiredFile, withIntermediateDirectories: true)

        #expect(throws: (any Error).self) { try container.retire("A") { _ in true } }
        #expect(container.queuedCommandIDs(for: "A") == ["a1"])
        #expect(container.isRetired("A"), "No writes until the retirement record can be read")
        try FileManager.default.removeItem(at: container.retiredFile)
        #expect(!container.isRetired("A"))
        try container.enqueue(share("Next", account: "A", id: "a2"))
        #expect(container.queuedCommandIDs(for: "A") == ["a1", "a2"])
    }
}

/// Audit 6 (A3): a sign-out whose cleanup failed must not leave the titles of the account that
/// signed out to the Today widget, also once another account is signed in and after a relaunch.
/// The data is invented; the marker makes any leftover title easy to find.
@Suite("Shared container: the widgets' state after a failed sign-out cleanup")
struct SharedContainerWidgetCleanupTests {
    static let marker = "A3-MARKER"

    /// The Today list of `account`, with a marked title.
    static func state(of account: String) -> SharedTodayState {
        SharedTodayState(
            account: SharedAccount(id: account),
            today: TodaySnapshot(
                generatedAt: referenceNow,
                items: [
                    TodaySnapshot.Item(
                        id: TaskID("\(account.lowercased())-1"), title: "\(marker) \(account) dentist",
                        due: .allDay(CalendarDay(referenceNow, in: utcCalendar)), isOverdue: false)
                ]))
    }

    /// What the Today widget's provider builds from the folder now.
    static func shown(_ container: SharedContainer) -> WidgetTodayContent {
        WidgetTodayContent.make(
            state: container.readState(), queued: container.queuedCommands(), now: referenceNow, calendar: utcCalendar)
    }

    /// The titles the widget would draw for `account`.
    static func titles(of account: String, in container: SharedContainer) -> [String] {
        shown(container).rows.map(\.title).filter { $0.contains("\(marker) \(account)") }
    }

    /// Whether any byte of the state file still names A's marked title.
    static func fileNamesA(_ container: SharedContainer) -> Bool {
        guard let data = try? Data(contentsOf: container.stateFile) else { return false }
        return String(decoding: data, as: UTF8.self).contains("\(marker) A")
    }

    /// Every write under the queue's lock fails while a folder takes the lock file's place (a
    /// lock that cannot be taken; fails as root too). Reading needs no lock and still works.
    static func blockWrites(_ container: SharedContainer, _ blocked: Bool) throws {
        let files = FileManager.default
        try? files.removeItem(at: container.lockFile)
        if blocked { try files.createDirectory(at: container.lockFile, withIntermediateDirectories: true) }
    }

    @Test(
        "A's titles stay hidden when the signed-out write, the reset or both fail; B, relaunch, recovery",
        arguments: [(true, false), (false, true), (true, true)])
    func failedCleanupHidesTitles(signedOutWriteFails: Bool, resetFails: Bool) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(Self.state(of: "A"))
        #expect(Self.titles(of: "A", in: container).count == 1, "A's list is on the widget")
        let published = try Data(contentsOf: container.stateFile)

        // The confirmation retires A (audit 1); its signed-out write fails: A's file stays.
        try container.retire("A") { _ in true }
        if signedOutWriteFails { try published.write(to: container.stateFile) }
        // The app's reset after the sign-out.
        try Self.blockWrites(container, resetFails)
        if resetFails {
            #expect(throws: (any Error).self) { try container.reset(retiring: "A") }
        } else {
            try container.reset(retiring: "A")
        }
        #expect(Self.titles(of: "A", in: container).isEmpty, "The widget shows nothing of A")
        #expect(Self.shown(container).status != .ready)

        // B signs in; its first write fails while the storage is still failing.
        if resetFails {
            #expect(throws: (any Error).self) { try container.writeState(Self.state(of: "B")) }
        }
        #expect(Self.titles(of: "A", in: container).isEmpty, "Not while B is signed in either")

        // Relaunch: the app and the widget see the folder anew.
        let relaunched = SharedContainer(url: container.url)
        #expect(Self.titles(of: "A", in: relaunched).isEmpty, "Not after a relaunch")
        #expect(relaunched.isRetired("A"))

        // The storage recovers and B's list is written: nothing of A is left in the file.
        try Self.blockWrites(relaunched, false)
        #expect(try relaunched.writeState(Self.state(of: "B")))
        #expect(Self.titles(of: "B", in: relaunched).count == 1)
        #expect(Self.titles(of: "A", in: relaunched).isEmpty)
        #expect(!Self.fileNamesA(relaunched))
    }

    @Test("A state that only reads as signed out is still written over: A's titles leave the file")
    func hiddenStateIsReplaced() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(Self.state(of: "A"))
        let published = try Data(contentsOf: container.stateFile)
        try container.retire("A") { _ in true }
        try published.write(to: container.stateFile)
        #expect(container.readState() == .signedOut)
        #expect(Self.fileNamesA(container))

        // Compared with the file as written, not as read: the signed-out state is written.
        #expect(try container.writeState(.signedOut))
        #expect(!Self.fileNamesA(container))
        #expect(try !container.writeState(.signedOut), "Then it is in place")
        // The reset says whether it changed the file.
        try published.write(to: container.stateFile)
        #expect(try container.reset(retiring: "A"))
        #expect(try !container.reset(retiring: "A"))
        #expect(!Self.fileNamesA(container))
    }

    @Test("While the record of signed-out accounts cannot be read, no account's titles are shown")
    func unverifiableAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(Self.state(of: "B"))
        #expect(Self.titles(of: "B", in: container).count == 1)

        // A folder where the record belongs: it exists, but cannot be read (also as root).
        try FileManager.default.createDirectory(at: container.retiredFile, withIntermediateDirectories: true)
        #expect(container.readState() == .signedOut, "Whose list it is cannot be verified")
        #expect(Self.titles(of: "B", in: container).isEmpty)
        #expect(throws: SharedContainerError.accountSignedOut) { try container.writeState(Self.state(of: "B")) }

        try FileManager.default.removeItem(at: container.retiredFile)
        #expect(Self.titles(of: "B", in: container).count == 1, "Shown again once verified")
    }

    @Test(
        "What an interrupted write left goes with the list",
        arguments: ["retire", "reset", "nobody", "withhold", "B"])
    func interruptedWrites(leaving: String) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let manager = FileManager.default
        try container.writeState(Self.state(of: "A"))
        let mine = share("Mine", account: "A", id: "a1")
        let other = share("Other", account: "B", id: "b1")
        for command in [mine, other] { try container.enqueue(command) }
        // As an ended process leaves them: the whole file, under the system's temporary names.
        let list = try Data(contentsOf: container.stateFile)
        let unrelated = container.url.appendingPathComponent("account-state.bin")
        try Data([42]).write(to: unrelated)
        let left = [
            container.url.appendingPathComponent("today.json.sb-d7501cb1-Glqizx"),
            container.url.appendingPathComponent(".dat.nosync1a2b.Xy12ab"),
            container.sharesFolder.appendingPathComponent("a2.json.sb-d7501cb1-KcTFD7"),
            container.widgetChangesFolder.appendingPathComponent("a3.json.sb-d7501cb1-p3sydt"),
            container.queueFolder.appendingPathComponent("a4.json.sb-d7501cb1-cdLGbK"),
        ]
        for file in left {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try list.write(to: file)
        }
        // While the account's list is shown, the same list changes nothing.
        try container.writeState(Self.state(of: "A"))
        #expect(left.allSatisfy { manager.fileExists(atPath: $0.path) })

        switch leaving {
        case "retire": try container.retire("A") { _ in true }
        case "reset": try container.reset(retiring: "A")
        case "nobody": try container.writeState(.signedOut)
        case "withhold": try container.withhold("A")
        default: try container.writeState(Self.state(of: "B"))
        }
        #expect(left.allSatisfy { !manager.fileExists(atPath: $0.path) })
        #expect(try Data(contentsOf: unrelated) == Data([42]))
        #expect(manager.fileExists(atPath: container.lockFile.path))
        // What was saved is only removed with its account.
        let isSignedOut = ["retire", "reset"].contains(leaving)
        #expect(Set(container.queuedCommands().map(\.id)) == (isSignedOut ? ["b1"] : ["a1", "b1"]))
    }

    @Test("Another account's saves go once it signed out, never because the record can't say so")
    func savesOfAnotherAccount() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let waiting = share("Typed for B", account: "B", id: "b1")
        try container.enqueue(waiting)
        #expect(!container.removeCommandOfSignedOutAccount(waiting), "Enrolled")

        try FileManager.default.createDirectory(at: container.retiredFile, withIntermediateDirectories: true)
        #expect(container.isRetired("B"), "Blocked while it can't be told")
        #expect(!container.removeCommandOfSignedOutAccount(waiting))
        try FileManager.default.removeItem(at: container.retiredFile)
        try Data("{".utf8).write(to: container.retiredFile)
        #expect(!container.removeCommandOfSignedOutAccount(waiting))
        #expect(container.queuedCommands() == [waiting])

        // Queued by an earlier build after the sign-out.
        try container.retire("B") { _ in true }
        try container.write(ExtensionCoder.encode(waiting), to: container.file(of: waiting))
        #expect(container.removeCommandOfSignedOutAccount(waiting))
        #expect(container.queuedCommands().isEmpty)
    }

    @Test("A late write of A after B signed in is refused; B's list stays")
    func lateWriteAfterSwitch() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        try container.writeState(Self.state(of: "A"))
        try container.retire("A") { _ in true }
        #expect(try container.writeState(Self.state(of: "B")))
        #expect(throws: SharedContainerError.accountSignedOut) { try container.writeState(Self.state(of: "A")) }
        #expect(container.readState()?.account == SharedAccount(id: "B"))
        #expect(Self.titles(of: "B", in: container).count == 1)
        #expect(!Self.fileNamesA(container))
    }
}

@Suite("Shared container: plain text from before the encryption (issue #81)")
struct SharedContainerEarlierSavesTests {
    @Test("Looking finds the account's own entries in every folder and changes no file")
    func waiting() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        let own = share("Own", account: "account-1")
        let completion = ExtensionCommand(
            accountID: "account-1", action: .complete("task"), issuedAt: own.issuedAt.addingTimeInterval(1),
            source: .widget)
        for command in [completion, own, share("Other", account: "account-2")] { try container.enqueue(command) }
        // An earlier build's completion next to the shares, a damaged file, another version, a wrong name.
        var old = completion
        old.id = .generate()
        old.issuedAt = own.issuedAt.addingTimeInterval(2)
        try container.write(ExtensionCoder.encode(old), to: container.queueFile(old.id))
        try container.write(Data("{".utf8), to: container.queueFile("damaged"))
        var foreign = share("Newer", account: "account-1")
        foreign.version = ExtensionSchema.version + 1
        try container.write(ExtensionCoder.encode(foreign), to: container.queueFile(foreign.id))
        try container.write(ExtensionCoder.encode(own), to: container.queueFile("another-name"))
        let files = try #require(FileManager.default.subpaths(atPath: container.url.path))

        #expect(container.waitingCommands(for: "account-1") == [own, completion, old])
        #expect(container.waitingCommands(for: "account-3") == [])
        #expect(Set(files) == Set(FileManager.default.subpaths(atPath: container.url.path) ?? []))

        try FileManager.default.removeItem(at: container.widgetChangesFolder)
        try Data().write(to: container.widgetChangesFolder)
        #expect(container.waitingCommands(for: "account-1") == nil, "Unknown, not none")
    }

    @Test("Only the very entry is found and discarded, and nothing once its account signed out")
    func discard() throws {
        let folder = TemporaryContainer()
        defer { folder.cleanUp() }
        let container = folder.container
        let command = share("Shown", account: "account-1", id: "share-1")
        try container.enqueue(command)
        #expect(container.isQueued(command))
        for changed in [
            share("Edited", account: "account-1", id: "share-1"), share("Shown", account: "account-2", id: "share-1"),
        ] {
            #expect(!container.isQueued(changed))
            #expect(try !container.discardCommand(changed))
        }
        #expect(container.queuedCommands() == [command])
        #expect(try container.discardCommand(command))
        #expect(!container.isQueued(command))
        #expect(container.queuedCommands() == [])
        #expect(try container.discardCommand(command), "Gone already")

        try container.enqueue(command)
        #expect(try container.retire("account-1") { _ in true })
        try container.write(ExtensionCoder.encode(command), to: container.queueFile(command.id))
        #expect(!container.isQueued(command))
        #expect(try !container.discardCommand(command))
    }
}

@Suite("Widget links")
struct ExtensionLinkTests {
    @Test("Every link survives its URL; a task with its account")
    func roundTrip() {
        for link in [ExtensionLink.today, .quickAdd, .task("3f1c-task", account: "account-1"), .unownedTask] {
            #expect(ExtensionLink(url: link.url) == link)
        }
        #expect(
            ExtensionLink.task("abc", account: "account-1").url.absoluteString
                == "opentodo-extension://task/abc?account=account-1")
        // The same task ID of two accounts gives two links (issue #60).
        #expect(ExtensionLink.task("abc", account: "a").url != ExtensionLink.task("abc", account: "b").url)
        // An account ID is carried as it is, whatever its characters.
        let odd = ExtensionLink.task("abc", account: "a&account=b #1/ü")
        #expect(ExtensionLink(url: odd.url) == odd)
    }

    @Test("A task link without exactly one account names no task: the ID of an earlier build's link is dropped")
    func unowned() throws {
        for string in [
            "opentodo-extension://task/abc", "opentodo-extension://task/abc?account=",
            "opentodo-extension://task/abc?account=%20", "opentodo-extension://task/abc?other=a",
            "opentodo-extension://task/abc?account=a&account=b", "opentodo-extension://task",
        ] {
            let url = try #require(URL(string: string))
            #expect(ExtensionLink(url: url) == .unownedTask, "\(string)")
        }
        #expect(ExtensionLink.unownedTask.url.absoluteString == "opentodo-extension://task")
    }

    @Test("Other URLs are not links")
    func rejects() throws {
        for string in [
            "https://today", "opentodo-extension://tomorrow",
            "opentodo-extension://task/a/b", "opentodo-extension://today/extra", "opentodo-extension://task/a%20b",
            "opentodo-extension://task/a%20b?account=account-1", "opentodo-extension://task/a/b?account=account-1",
        ] {
            let url = try #require(URL(string: string))
            #expect(ExtensionLink(url: url) == nil, "\(string)")
        }
    }
}
