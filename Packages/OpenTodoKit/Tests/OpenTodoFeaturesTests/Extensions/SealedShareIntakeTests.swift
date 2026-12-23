#if canImport(CryptoKit)
import Foundation
import OpenTodoExtensionBridge
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoFeatures

// Issue #81: what the share sheet sealed for an encrypted account is taken in by the app only while
// that account is unlocked, exactly once, and without its text on the way
// (docs/encrypted-share-inbox-1.1.md).

private let now = Fixtures.referenceDate
private let account = "account-1"

/// Stands in for the account session: unlocked with its key, until a test locks it.
@MainActor
private final class UnlockedSession {
    var isUnlocked = true
    let key = ShareInboxKey()
    private(set) var keyReads = 0

    func lock() { isUnlocked = false }

    func reader(for account: String = account) -> SealedShareReader {
        SealedShareReader(
            accountID: account, isUnlocked: { _ in self.isUnlocked },
            opener: { _ in
                guard self.isUnlocked else { return nil }
                self.keyReads += 1
                let key = self.key
                return { share in key.open(share, for: account) }
            })
    }
}

@MainActor
@Suite("Taking in sealed shares (issue #81)")
struct SealedShareIntakeTests {
    private let root: URL
    private let container: SharedContainer
    private let ledger: URL
    private let session = UnlockedSession()

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SealedShareIntakeTests-\(UUID().uuidString)", isDirectory: true)
        container = SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        ledger = root.appendingPathComponent("Account/Extensions/intake-ledger.json")
        try container.writeState(.withheld)
        try container.publishShareInbox(session.key.address(for: account))
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: root) }

    private func makeRepository() -> FixtureRepository {
        let data = Fixtures.sample(.english)
        return FixtureRepository(
            projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now })
    }

    private func intake(_ repository: any Repository, ledgerFile: URL? = nil) -> ExtensionCommandIntake {
        ExtensionCommandIntake(
            container: container, accountID: account, repository: repository, ledgerFile: ledgerFile ?? ledger,
            sealedShares: session.reader(), now: { now })
    }

    /// What the share sheet does.
    private func share(
        _ title: String, notes: String? = nil, at date: Date = now, id: CommandID = .generate(),
        taskID: TaskID = .generate()
    ) throws -> ExtensionCommand {
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: title, notes: notes), at: date, sealedOnly: true, taskID: taskID, commandID: id)
        guard case let .queued(command) = result else {
            Issue.record("Not queued: \(result)")
            throw CancellationError()
        }
        return command
    }

    private var waiting: Set<CommandID> { Set(container.sealedShares(for: account).map(\.id)) }

    @Test("Sealed shares become Inbox tasks, oldest first, and only their IDs stay on this device")
    func takesIn() async throws {
        defer { cleanUp() }
        let later = try share("Sentinel later", at: now.addingTimeInterval(-10))
        let earlier = try share("Sentinel earlier", notes: "Sentinel notes", at: now.addingTimeInterval(-60))
        let repository = makeRepository()
        let intake = intake(repository)

        let report = await intake.takeIn()
        #expect(report.stored == [earlier.id, later.id])
        #expect(report.hasChanges)
        #expect(!report.stoppedEarly)
        let task = try #require(try await repository.currentTask(earlier.taskID))
        #expect(task.title == "Sentinel earlier")
        #expect(task.notes == "Sentinel notes")
        #expect(task.isInInbox)
        #expect(task.createdAt == earlier.issuedAt, "Made when it was shared")
        #expect(waiting.isEmpty)
        #expect(await intake.takenInCommandIDs == [earlier.id, later.id])
        #expect(await intake.shareForReview == nil)
        for file in try #require(FileManager.default.subpaths(atPath: root.path)) {
            let data = (try? Data(contentsOf: root.appendingPathComponent(file))) ?? Data()
            #expect(!String(decoding: data, as: UTF8.self).contains("Sentinel"), "\(file)")
        }
    }

    @Test("A locked account's shares stay sealed, and the key is not even read")
    func locked() async throws {
        defer { cleanUp() }
        let command = try share("Read later")
        let repository = makeRepository()
        session.lock()
        let report = await intake(repository).takeIn()
        #expect(report.stoppedEarly)
        #expect(!report.hasChanges)
        #expect(session.keyReads == 0)
        #expect(waiting == [command.id])
        #expect(try await repository.currentTask(command.taskID) == nil)

        // Unlocked, possibly after a restart: the same file, once.
        session.isUnlocked = true
        #expect(await intake(repository).takeIn().stored == [command.id])
        #expect(waiting.isEmpty)
    }

    @Test("A lock during the duplicate check keeps the share sealed for the next unlock")
    func lockedDuringRead() async throws {
        defer { cleanUp() }
        let command = try share("Wait for unlock")
        let session = session
        let base = makeRepository()
        let locking = FailingWritesRepository(
            base: base, afterRead: { _ in await session.lock() }, fails: { _ in false })
        let report = await intake(locking).takeIn()
        #expect(report.stoppedEarly)
        #expect(report.stored.isEmpty)
        #expect(waiting == [command.id])
        #expect(try await base.currentTask(command.taskID) == nil)

        session.isUnlocked = true
        #expect(await intake(base).takeIn().stored == [command.id])
        #expect(waiting.isEmpty)
    }

    @Test("Locked while shares are taken in: the one being stored counts, the next one stays")
    func lockedMeanwhile() async throws {
        defer { cleanUp() }
        let first = try share("First", at: now.addingTimeInterval(-60))
        let second = try share("Second")
        let session = session
        let base = makeRepository()
        let locking = FailingWritesRepository(
            base: base, beforeWrite: { _ in await session.lock() }, fails: { _ in false })
        let report = await intake(locking).takeIn()
        #expect(report.stored == [first.id])
        #expect(report.stoppedEarly)
        #expect(waiting == [second.id])
        #expect(try await base.currentTask(second.taskID) == nil)
    }

    @Test("A closed intake, as after a switch or a lock, takes in nothing")
    func closed() async throws {
        defer { cleanUp() }
        let command = try share("Read later")
        let intake = intake(makeRepository())
        intake.close()
        #expect(await intake.takeIn().stoppedEarly)
        #expect(waiting == [command.id])
        #expect(session.keyReads == 0)
    }

    @Test("Delivered again after it was taken in: one task, also without the ledger", arguments: [true, false])
    func repeated(keepsLedger: Bool) async throws {
        defer { cleanUp() }
        let repository = makeRepository()
        let command = try share("Read later", id: "share-1", taskID: "task-shared")
        #expect(await intake(repository).takeIn().stored == [command.id])
        // The app ended before it removed the file, or the sheet's retry came late.
        _ = try share("Read later", id: "share-1", taskID: "task-shared")
        if !keepsLedger { try FileManager.default.removeItem(at: ledger) }
        let reads = session.keyReads
        let report = await intake(repository).takeIn()
        #expect(report.stored.isEmpty)
        #expect(report.alreadyTakenIn == [command.id])
        #expect(session.keyReads == (keepsLedger ? reads : reads + 1), "The ledger knows it by its ID")
        #expect(waiting.isEmpty)
        let inbox = await currentValue(of: repository.inbox()) ?? []
        #expect(inbox.filter { $0.title == "Read later" }.count == 1)
    }

    @Test("A database that can't be written leaves the shares sealed for the next try")
    func failedWrite() async throws {
        defer { cleanUp() }
        let command = try share("Read later")
        let base = makeRepository()
        let report = await intake(FailingWritesRepository(base: base) { _ in true }).takeIn()
        #expect(report.stoppedEarly)
        #expect(waiting == [command.id])
        #expect(await intake(base).takeIn().stored == [command.id])
    }

    @Test("A ledger that can't be written keeps the file, so the sign-out question still finds the share")
    func failedLedger() async throws {
        defer { cleanUp() }
        let command = try share("Read later")
        // Once the ledger was read, a file takes the place of its folder.
        let blocker = root.appendingPathComponent("Account")
        let repository = FailingWritesRepository(
            base: makeRepository(), beforeWrite: { _ in try? Data().write(to: blocker) }, fails: { _ in false })
        #expect(await intake(repository).takeIn().stored == [command.id])
        #expect(waiting == [command.id])
        let saves = ExtensionSaves(container: container, accountID: account, ledgerFile: ledger)
        #expect(saves.pending(since: []).waiting == [command.id])
    }

    @Test("Only this account's sealed shares are taken in, and an ordinary intake never touches them")
    func otherAccounts() async throws {
        defer { cleanUp() }
        let own = try share("Own")
        let otherKey = ShareInboxKey()
        try container.publishShareInbox(otherKey.address(for: "account-2"))
        let other = try share("Other")
        #expect(other.accountID == "account-2")
        let plain = ExtensionCommand(
            accountID: account, action: .create(taskID: .generate(), title: "Plain", notes: nil), issuedAt: now,
            source: .share)
        try container.enqueue(plain)

        let ordinary = ExtensionCommandIntake(
            container: container, accountID: "account-3", repository: makeRepository(), ledgerFile: nil, now: { now })
        #expect(await ordinary.takeIn() == ExtensionIntakeReport())
        #expect(waiting == [own.id])

        #expect(await intake(makeRepository()).takeIn().stored == [own.id])
        #expect(container.sealedShares(for: "account-2").map(\.id) == [other.id])
        #expect(container.queuedCommands() == [plain], "Saved before the account was encrypted: left alone")
    }

    @Test("A share sealed to an earlier key stays and is reported, and holds nothing else back")
    func unopenable() async throws {
        defer { cleanUp() }
        try container.publishShareInbox(ShareInboxKey().address(for: account))
        let lost = try share("Lost", at: now.addingTimeInterval(-60))
        try container.publishShareInbox(session.key.address(for: account))
        let good = try share("Good")
        let report = await intake(makeRepository()).takeIn()
        #expect(report.stored == [good.id])
        #expect(report.unopened == [lost.id])
        #expect(!report.stoppedEarly)
        #expect(waiting == [lost.id])
        #expect(container.queuedCommandIDs(for: account) == [lost.id], "Sign-out counts it")
    }

    @Test("Text the encrypted account can't send stays sealed instead of blocking its sync or being lost")
    func unsendable() async throws {
        defer { cleanUp() }
        // The share sheet refuses both; written here as a damaged or foreign build might.
        let long = String(repeating: "a", count: SyncValueSize.maximumBytesBeforeEncryption)
        let oversized = ExtensionCommand(
            accountID: account, action: .create(taskID: .generate(), title: "Long", notes: long), issuedAt: now,
            source: .share)
        let sealed = try session.key.address(for: account).seal(oversized)
        let folder = container.url.appendingPathComponent("sealed", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ExtensionCoder.encode(sealed).write(to: folder.appendingPathComponent("\(sealed.id.rawValue).json"))
        let intake = intake(makeRepository())
        let report = await intake.takeIn()
        #expect(report.needsEditing == [oversized.id])
        #expect(!report.hasChanges)
        #expect(await intake.shareForReview == nil, "Never offered where a plain copy would be written")
        #expect(waiting == [oversized.id])
        container.removeSealedShare(ifMatching: sealed)

        let refused = try share("Refused by the encrypted transport")
        let refusing = FailingWritesRepository(
            base: makeRepository(), error: CommandError.unsupported(refused.taskID, .encryptedValue)
        ) { _ in true }
        #expect(await self.intake(refusing).takeIn().needsEditing == [refused.id])
        #expect(waiting == [refused.id])
    }

    @Test("Once the account signed out, nothing is opened any more")
    func retired() async throws {
        defer { cleanUp() }
        _ = try share("Read later")
        let intake = intake(makeRepository())
        #expect(try container.retire(account) { _ in true })
        #expect(!(await intake.takeIn().hasChanges))
        #expect(session.keyReads == 0)
    }
}
#endif
