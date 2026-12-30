import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoFeatures

// Audit 6 (A3): a sign-out whose cleanup of the widgets' Today state failed left account A's
// titles in the App Group folder, and nothing wrote it again: the app ignored the error, and a
// failed write counted as "unchanged". The data here is invented; every title of A carries a
// marker, so a leftover is easy to find in what the widget draws and in the file itself.

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let marker = "A3-MARKER"

/// A shared folder in a fresh temporary folder, and ways to make its writes fail.
private struct Folder {
    let container: SharedContainer

    init() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SharedTodayCleanupTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: url)
    }

    var stateFile: URL { container.url.appendingPathComponent("today.json") }

    /// While `true`, a folder takes the place of the queue's lock file: the lock cannot be
    /// taken, so every write of the state fails (also as root, in Linux CI). Reading needs no
    /// lock and still works, so the old state stays readable, as after a failed write.
    func blockWrites(_ blocked: Bool) throws {
        let lock = container.url.appendingPathComponent("queue.lock")
        try? FileManager.default.removeItem(at: lock)
        if blocked {
            try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
        }
    }

    /// While `true`, the whole folder cannot be used (a file takes its place): nothing can be
    /// read or written, as while the device's storage is locked.
    func lockStorage(_ locked: Bool) throws {
        let files = FileManager.default
        let aside = container.url.appendingPathExtension("aside")
        if locked {
            try files.moveItem(at: container.url, to: aside)
            try Data().write(to: container.url)
        } else {
            try files.removeItem(at: container.url)
            try files.moveItem(at: aside, to: container.url)
        }
    }

    /// The titles the Today widget would draw now.
    func drawnTitles() -> [String] {
        WidgetTodayContent.make(
            state: container.readState(), queued: container.queuedCommands(), now: now, calendar: calendar
        ).rows.map(\.title)
    }

    /// Whether the state file still holds a marked title of `account`.
    func fileNames(_ account: String) -> Bool {
        guard let data = try? Data(contentsOf: stateFile) else { return false }
        return String(decoding: data, as: UTF8.self).contains("\(marker) \(account)")
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: container.url)
        try? FileManager.default.removeItem(at: container.url.appendingPathExtension("aside"))
    }
}

/// The Today list of `account`: one task due today with a marked title.
private func ahead(of account: String) -> TodayAhead {
    TodayAhead(tasks: [
        TaskItem(
            id: TaskID("\(account.lowercased())-1"), title: "\(marker) \(account) dentist",
            due: .allDay(CalendarDay(now, in: calendar)), createdAt: now)
    ])
}

private func state(of account: String) -> SharedTodayState {
    SharedTodayPublisher.state(
        account: SharedAccount(id: account), ahead: ahead(of: account), now: now, calendar: calendar,
        dayStartMinutes: nil)
}

private func publisher(
    for account: String, in folder: Folder, disclosure: SharedTodayPublisher.Disclosure = .list, reloads: Counter
) -> SharedTodayPublisher {
    SharedTodayPublisher(
        container: folder.container, account: SharedAccount(id: account), disclosure: disclosure, calendar: calendar,
        timing: .immediate, now: { now }, onChange: { reloads.increment() })
}

/// A Share save for `account`.
private func share(_ title: String, account: String, id: CommandID) -> ExtensionCommand {
    ExtensionCommand(
        id: id, accountID: account, action: .create(taskID: .generate(), title: title, notes: nil), issuedAt: now,
        source: .share)
}

@Suite("The widgets' Today state after a sign-out (audit 6)")
@MainActor
struct SharedTodayCleanupTests {
    @Test("A failed sign-out cleanup stays open; the next try writes it once and reloads once, a third does nothing")
    func retriesUntilWritten() throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        let published = try Data(contentsOf: folder.stateFile)
        // The confirmation retired A (audit 1), but its signed-out write failed: A's file stays.
        try container.retire("A") { _ in true }
        try published.write(to: folder.stateFile)
        try folder.blockWrites(true)

        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.signOut(retiring: "A")) == .failed)
        #expect(cleanup.pending == .signOut(retiring: "A"), "Not reported as done")
        #expect(reloads.value == 1, "The widgets read the folder again: nothing of A is drawn")
        #expect(folder.drawnTitles().isEmpty)
        #expect(folder.fileNames("A"), "Still in the file")

        // Becoming active while the folder still cannot be written: no reload, still open.
        #expect(cleanup.retryPending() == .failed)
        #expect(cleanup.pending != nil)
        #expect(reloads.value == 1)

        // The folder takes writes again.
        try folder.blockWrites(false)
        #expect(cleanup.retryPending() == .written)
        #expect(cleanup.pending == nil)
        #expect(reloads.value == 2)
        #expect(!folder.fileNames("A"))
        #expect(container.readState() == .signedOut)

        // The same call again: nothing open, no read, no write, no reload.
        #expect(cleanup.retryPending() == nil)
        #expect(reloads.value == 2)
    }

    @Test("A signed-out file cannot settle a failed retirement, and retry preserves queued saves")
    func retirementMustPersist() throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        let waiting = share("Waiting", account: "A", id: "a1")
        try container.enqueue(waiting)
        let record = container.url.appendingPathComponent("retired-accounts.json")
        try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.signOut(retiring: "A")) == .failed)
        #expect(!folder.fileNames("A"))
        #expect(cleanup.retryPending() == .failed)
        #expect(cleanup.pending == .signOut(retiring: "A"))
        #expect(reloads.value == 1)
        #expect(container.queuedCommands() == [waiting])

        try FileManager.default.removeItem(at: record)
        let other = share("Unrelated", account: "B", id: "b1")
        try container.enqueue(other)
        #expect(cleanup.retryPending() == .unchanged)
        #expect(cleanup.retryPending() == nil)
        #expect(reloads.value == 2)
        #expect(container.queuedCommands() == [waiting, other])
        #expect(container.isRetired("A"))
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.writeState(state(of: "A"))
        }
        try container.writeState(state(of: "B"))
        #expect(folder.drawnTitles() == ["\(marker) B dentist"])
    }

    @Test("A try again writes the state only: saves the sign-out question did not count stay queued (audit 1)")
    func keepsUncountedSaves() throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        try container.retire("A") { _ in true }
        // Queued for another account: A's sign-out question did not count it.
        let other = share("C's save", account: "C", id: "c1")
        try container.enqueue(other)
        try folder.blockWrites(true)

        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        // A launch while signed out: the reset would remove every command, but it fails.
        #expect(cleanup.run(.signOut(retiring: nil)) == .failed)
        try folder.blockWrites(false)
        #expect(cleanup.retryPending() == .unchanged, "retire() wrote the signed-out state already")
        #expect(container.queuedCommandIDs(for: "C") == ["c1"], "The try again removes nothing")
        #expect(reloads.value == 2)
    }

    @Test("Handed over to the next account: an open cleanup is never written over its list")
    func neverOverwritesTheNextAccount() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        try container.retire("A") { _ in true }
        try folder.blockWrites(true)
        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.signOut(retiring: "A")) == .failed)

        // B signs in: its publisher takes the folder over, and its list is written.
        cleanup.handOver()
        try folder.blockWrites(false)
        let publisherReloads = Counter()
        let next = publisher(for: "B", in: folder, reloads: publisherReloads)
        #expect(await next.publishNow(ahead(of: "B")))
        #expect(cleanup.retryPending() == nil, "Nothing open any more")
        #expect(container.readState()?.account == SharedAccount(id: "B"))
        #expect(folder.drawnTitles() == ["\(marker) B dentist"])
        #expect(reloads.value == 1)
    }

    @Test("Without an open repository the widgets show signed out; the account's saves stay")
    func hide() throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "B"))
        try container.enqueue(share("B's save", account: "B", id: "b1"))
        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.hide) == .written)
        #expect(container.readState() == .signedOut)
        #expect(container.queuedCommandIDs(for: "B") == ["b1"])
        // The same step again (a repeated call): nothing to write, nothing open.
        #expect(cleanup.run(.hide) == .unchanged)
        #expect(cleanup.retryPending() == nil)
        #expect(reloads.value == 2)
    }

    @Test("Storage locked during a switch: nothing of A drawn or written; after unlocking and relaunch, none of A")
    func lockedStorage() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        let published = try Data(contentsOf: folder.stateFile)
        try container.retire("A") { _ in true }
        try published.write(to: folder.stateFile)
        try folder.lockStorage(true)

        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.signOut(retiring: "A")) == .failed)
        #expect(folder.drawnTitles().isEmpty)
        #expect(container.readState() == nil, "Nothing readable: the widget asks to open the app")

        // B's publisher starts while the storage is still locked: its write fails and waits.
        cleanup.handOver()
        let publisherReloads = Counter()
        let next = publisher(for: "B", in: folder, reloads: publisherReloads)
        #expect(await next.publishNow(ahead(of: "B")) == false)
        #expect(await next.hasFailedWrite)
        #expect(await next.retryPending() == .failed)
        #expect(publisherReloads.value == 0)

        // Unlocked. Before the app is active again, the widget still draws nothing of A.
        try folder.lockStorage(false)
        #expect(folder.drawnTitles().isEmpty)
        // Becoming active writes B's list: nothing of A is left in the file.
        #expect(await next.retryPending() == .written)
        #expect(publisherReloads.value == 1)
        #expect(!folder.fileNames("A"))
        #expect(folder.drawnTitles() == ["\(marker) B dentist"])

        // A relaunch with B: its list is in place already, so nothing is written or reloaded.
        let relaunched = publisher(for: "B", in: folder, reloads: publisherReloads)
        #expect(await relaunched.publishNow(ahead(of: "B")) == false)
        #expect(await relaunched.retryPending() == nil)
        #expect(publisherReloads.value == 1)
    }
}

@Suite("The widgets' Today state: a failed write is tried again (audit 6)")
struct SharedTodayPublisherRetryTests {
    @Test("Leaving the foreground flushes the latest Today change once and never revives a stopped publisher")
    func leavingForeground() async {
        let folder = Folder()
        defer { folder.cleanUp() }
        let reloads = Counter()
        let clock = ManualSleeper()
        let publisher = SharedTodayPublisher(
            container: folder.container, account: SharedAccount(id: "A"), calendar: calendar,
            timing: .init(sleep: { try await clock.clock.sleep(.seconds($0)) }),
            now: { now }, onChange: { reloads.increment() })
        await publisher.todayChanged(TodayAhead(tasks: []))
        await publisher.todayChanged(ahead(of: "A"))
        #expect(folder.drawnTitles().isEmpty)
        await publisher.publishPending()
        #expect(folder.drawnTitles() == ["\(marker) A dentist"])
        await publisher.publishPending()
        await publisher.todayChanged(TodayAhead(tasks: []))
        await publisher.stop()
        await publisher.publishPending()
        clock.fire()
        #expect(folder.drawnTitles() == ["\(marker) A dentist"])
        #expect(reloads.value == 1)
    }

    @Test("A failed write is not taken for unchanged: a try again writes it and reloads once; a third does nothing")
    func retriesAFailedWrite() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let reloads = Counter()
        let publisher = publisher(for: "B", in: folder, reloads: reloads)
        try folder.blockWrites(true)
        #expect(await publisher.publishNow(ahead(of: "B")) == false)
        #expect(await publisher.hasFailedWrite)
        #expect(await publisher.retryPending() == .failed)
        #expect(reloads.value == 0)

        try folder.blockWrites(false)
        #expect(await publisher.retryPending() == .written)
        #expect(reloads.value == 1)
        #expect(await !publisher.hasFailedWrite)
        #expect(await publisher.retryPending() == nil)
        #expect(reloads.value == 1)
    }

    @Test("A failed write whose list turns out to be in place reloads once when settled")
    func settledInPlace() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let reloads = Counter()
        let publisher = publisher(for: "B", in: folder, reloads: reloads)
        try folder.blockWrites(true)
        await publisher.todayChanged(ahead(of: "B"))
        #expect(await publisher.hasFailedWrite)
        // The write landed after all (it failed only after the file was replaced).
        try folder.blockWrites(false)
        try folder.container.writeState(state(of: "B"))
        #expect(await publisher.retryPending() == .unchanged)
        #expect(reloads.value == 1, "The widgets may still show what they read before the failure")
        #expect(await publisher.retryPending() == nil)
    }

    @Test("The next list writes what failed; a stopped publisher drops it")
    func nextListAndStop() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let reloads = Counter()
        let publisher = publisher(for: "B", in: folder, reloads: reloads)
        try folder.blockWrites(true)
        await publisher.todayChanged(ahead(of: "B"))
        try folder.blockWrites(false)
        await publisher.todayChanged(ahead(of: "B"))
        #expect(await !publisher.hasFailedWrite)
        #expect(reloads.value == 1)

        try folder.blockWrites(true)
        await publisher.todayChanged(TodayAhead(tasks: []))
        await publisher.stop()
        try folder.blockWrites(false)
        #expect(await publisher.retryPending() == nil)
        #expect(folder.drawnTitles() == ["\(marker) B dentist"], "Nothing written once stopped")
    }

    @Test("A late write of A after B signed in is refused and never replaces B's list")
    func lateWriteOfASignedOutAccount() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        let reloads = Counter()
        let late = publisher(for: "A", in: folder, reloads: reloads)
        #expect(await late.publishNow(ahead(of: "A")))
        try container.retire("A") { _ in true }
        #expect(try container.writeState(state(of: "B")))

        // A's publisher had not stopped yet: its next list and its try again write nothing.
        #expect(await late.publishNow(TodayAhead(tasks: [])) == false)
        #expect(await late.retryPending() == .failed)
        #expect(container.readState()?.account == SharedAccount(id: "B"))
        #expect(!folder.fileNames("A"))
        #expect(reloads.value == 1, "Only A's first list reloaded the widgets")
        await late.stop()
        #expect(await late.retryPending() == nil)
    }

    @Test("Audit 6 end to end: A's titles, a failed cleanup and a failed first write of B, recovery, relaunch")
    @MainActor
    func signOutSwitchAndRelaunch() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        let reloads = Counter()
        let first = publisher(for: "A", in: folder, reloads: reloads)
        #expect(await first.publishNow(ahead(of: "A")))
        #expect(folder.drawnTitles() == ["\(marker) A dentist"])
        let published = try Data(contentsOf: folder.stateFile)

        // Sign-out: the confirmation retires A, its signed-out write fails; the app stops A's
        // publisher, and its reset fails as well.
        try container.retire("A") { _ in true }
        try published.write(to: folder.stateFile)
        try folder.blockWrites(true)
        await first.stop()
        let cleanupReloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { cleanupReloads.increment() })
        #expect(cleanup.run(.signOut(retiring: "A")) == .failed)
        #expect(folder.drawnTitles().isEmpty)
        #expect(
            WidgetTodayContent.timelineDates(state: container.readState(), now: now, calendar: calendar).isEmpty,
            "No week of A's entries: one neutral entry until the app reloads")

        // B signs in; its first write fails too.
        cleanup.handOver()
        let second = publisher(for: "B", in: folder, reloads: reloads)
        #expect(await second.publishNow(ahead(of: "B")) == false)
        #expect(folder.drawnTitles().isEmpty)

        // Relaunch before the storage recovered: the new app's views of the folder.
        let relaunched = SharedContainer(url: container.url)
        #expect(
            WidgetTodayContent.make(state: relaunched.readState(), queued: [], now: now, calendar: calendar).rows
                .isEmpty)

        // Recovered; the app becomes active.
        try folder.blockWrites(false)
        #expect(cleanup.retryPending() == nil, "Handed over: B's publisher writes")
        #expect(await second.retryPending() == .written)
        #expect(folder.drawnTitles() == ["\(marker) B dentist"])
        #expect(!folder.fileNames("A"))
        #expect(cleanupReloads.value == 1)
        #expect(reloads.value == 2, "A's first list, then B's once written")
    }
}

// Issue #81: while the account session withholds the open account's content, the folder holds
// the withheld state instead of its list: no title, no account, nothing to queue, and at most
// Today's number while the app icon may show one.
@Suite("The widgets' Today state while content is withheld (issue #81)")
@MainActor
struct SharedTodayWithholdTests {
    @Test("Withholding replaces the account's list, keeps its queue and names no account")
    func withholdReplacesList() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        let reloads = Counter()
        let first = publisher(for: "A", in: folder, reloads: reloads)
        #expect(await first.publishNow(ahead(of: "A")))
        let waiting = share("Waiting", account: "A", id: "a1")
        try container.enqueue(waiting)
        #expect(folder.fileNames("A"))

        // The policy withholds A: its publisher stops before the withheld state is written.
        await first.stop()
        let cleanupReloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { cleanupReloads.increment() })
        #expect(cleanup.run(.withhold) == .written)
        #expect(cleanupReloads.value == 1)
        #expect(!folder.fileNames("A"))
        #expect(folder.drawnTitles().isEmpty)
        let state = try #require(container.readState())
        #expect(state.isWithheld)
        #expect(state.account == nil)
        #expect(container.queuedCommands() == [waiting], "What A queued stays for later")
        let content = WidgetTodayContent.make(state: state, queued: [waiting], now: now, calendar: calendar)
        #expect(content.status == .withheld)
        #expect(content.openCount == 0)
        #expect(content.account == nil)
        #expect(container.shareDestination() == .appOnly)
        #expect(HomeScreenQuickAction.todayCount(state: state, queued: [], now: now, calendar: calendar) == nil)

        // The same step again writes nothing new; the next publisher replaces it.
        #expect(cleanup.run(.withhold) == .unchanged)
        cleanup.handOver()
        let second = publisher(for: "A", in: folder, reloads: reloads)
        #expect(await second.publishNow(ahead(of: "A")))
        #expect(container.readState()?.isWithheld == false)
        #expect(folder.drawnTitles() == ["\(marker) A dentist"])
    }

    @Test("A withhold that could not be written stays open and is tried again")
    func withholdRetries() throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.writeState(state(of: "A"))
        try folder.blockWrites(true)
        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.withhold) == .failed)
        #expect(cleanup.pending == .withhold)
        try folder.blockWrites(false)
        #expect(cleanup.retryPending() == .written)
        #expect(cleanup.pending == nil)
        #expect(container.readState()?.isWithheld == true)
        #expect(!folder.fileNames("A"))
    }

    @Test("An unlocked encrypted account: only Today's number is written, never a title or a task's ID")
    func countOnly() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        // A list from before the encryption.
        try container.writeState(state(of: "A"))
        let cleanupReloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { cleanupReloads.increment() })
        #expect(cleanup.run(.wait(account: "A")) == .written)
        #expect(cleanupReloads.value == 1)
        #expect(!folder.fileNames("A"), "The old titles go before the first number is written")

        let reloads = Counter()
        let counting = publisher(for: "A", in: folder, disclosure: .count, reloads: reloads)
        #expect(await counting.publishNow(ahead(of: "A")))
        #expect(reloads.value == 1)
        let stored = String(decoding: try Data(contentsOf: folder.stateFile), as: UTF8.self)
        #expect(!stored.contains(marker))
        #expect(!stored.contains("a-1"))
        let shared = try #require(container.readState())
        #expect(shared.isWithheld)
        #expect(shared.account == nil)
        #expect(shared.withheldAccount?.id == "A")
        let content = WidgetTodayContent.make(state: shared, queued: [], now: now, calendar: calendar)
        #expect(content.status == .withheld)
        #expect(content.shownCount == 1)
        #expect(content.rows.isEmpty)
        #expect(HomeScreenQuickAction.todayCount(state: shared, queued: [], now: now, calendar: calendar) == nil)

        // It is the number of the account's day only.
        let end = try #require(shared.withheldAccount?.today?.validUntil)
        #expect(end == WidgetTodayContent.nextDayStart(state: state(of: "A"), now: now, calendar: calendar))
        #expect(WidgetTodayContent.make(state: shared, queued: [], now: end, calendar: calendar).shownCount == nil)

        // The same number writes and reloads nothing.
        #expect(await !counting.publishNow(ahead(of: "A")))
        #expect(reloads.value == 1)
    }

    @Test("The next start keeps the number without a reload until the session is verified; locked, it goes")
    func waitKeepsTheNumber() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        let counting = publisher(for: "A", in: folder, disclosure: .count, reloads: Counter())
        #expect(await counting.publishNow(ahead(of: "A")))
        await counting.stop()

        let reloads = Counter()
        let cleanup = SharedTodayCleanup(container: container, reload: { reloads.increment() })
        #expect(cleanup.run(.wait(account: "A")) == .unchanged)
        #expect(reloads.value == 0)
        #expect(container.readState()?.withheldAccount?.today?.openCount == 1)

        #expect(cleanup.run(.withhold) == .written)
        #expect(reloads.value == 1)
        #expect(container.readState() == .withheld)
    }

    @Test("Another account's number does not stay, and a signed-out account's is not written again")
    func numberOfAnotherAccount() async throws {
        let folder = Folder()
        defer { folder.cleanUp() }
        let container = folder.container
        let counting = publisher(for: "A", in: folder, disclosure: .count, reloads: Counter())
        #expect(await counting.publishNow(ahead(of: "A")))
        let cleanup = SharedTodayCleanup(container: container, reload: {})
        #expect(cleanup.run(.wait(account: "B")) == .written)
        #expect(container.readState() == .withheld)

        #expect(cleanup.run(.signOut(retiring: "A")) == .written)
        #expect(await !counting.publishNow(ahead(of: "A")))
        #expect(container.readState() == .signedOut)
    }
}

/// Counts calls from any thread.
private final class Counter: Sendable {
    private let count = Mutex(0)
    var value: Int { count.withLock { $0 } }
    func increment() { count.withLock { $0 += 1 } }
}
