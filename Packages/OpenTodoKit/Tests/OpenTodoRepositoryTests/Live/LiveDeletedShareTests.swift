import Foundation
import OpenTodoAPI
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Testing
@testable import OpenTodoRepository

/// Issue #81: the app stored a shared task but could not note it in the intake's ledger, so the
/// share stays queued. The task is sent, the user deletes it, and the next launch finds the
/// share again. It was taken in before, and the task stays deleted. The same for the sealed
/// shares of an encrypted account and the plain queue of any other.
@Suite("LiveRepository: a share whose task was deleted since is not taken in again (issue #81)")
struct LiveDeletedShareTests {
    /// Where the share sheet left the share.
    enum Inbox: CaseIterable, Sendable {
        case ordinary
        #if canImport(CryptoKit)
        case sealed
        #endif
    }

    /// The shared folder and the accounts' ledgers in a fresh temporary folder.
    private struct Device {
        let inbox: Inbox
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("LiveDeletedShareTests-\(UUID().uuidString)", isDirectory: true)
        #if canImport(CryptoKit)
        private let key = ShareInboxKey()
        #endif

        init(_ inbox: Inbox) { self.inbox = inbox }

        var container: SharedContainer {
            SharedContainer(url: root.appendingPathComponent("Group", isDirectory: true))
        }

        private func ledger(of account: String) -> URL {
            root.appendingPathComponent("\(account)/intake-ledger.json")
        }

        /// A directory in the file's place blocks atomic writes even as root in CI.
        func blockLedger(of account: String) throws {
            try FileManager.default.createDirectory(at: ledger(of: account), withIntermediateDirectories: true)
        }

        func unblockLedger(of account: String) throws { try FileManager.default.removeItem(at: ledger(of: account)) }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }

        /// What the share sheet does while `account` is open, always with the same IDs.
        func share(for account: String) throws -> ExtensionCommand {
            switch inbox {
            case .ordinary:
                try container.writeState(SharedTodayState(account: SharedAccount(id: account), today: .none))
            #if canImport(CryptoKit)
            case .sealed:
                try container.writeState(.withheld)
                try container.publishShareInbox(key.address(for: account))
            #endif
            }
            let result = try container.queueSharedTask(
                SharedTaskDraft(title: "Read later", notes: "https://example.com/article"),
                at: Fixtures.referenceDate, sealedOnly: inbox != .ordinary, taskID: "shared-task",
                commandID: "share-1")
            guard case let .queued(command) = result, command.accountID == account else {
                Issue.record("Not queued for \(account): \(result)")
                throw CancellationError()
            }
            return command
        }

        func intake(of account: String, into repository: LiveRepository) -> ExtensionCommandIntake {
            ExtensionCommandIntake(
                container: container, accountID: account, repository: repository, ledgerFile: ledger(of: account),
                sealedShares: reader(for: account), now: { Fixtures.referenceDate })
        }

        private func reader(for account: String) -> SealedShareReader? {
            switch inbox {
            case .ordinary: return nil
            #if canImport(CryptoKit)
            case .sealed:
                let key = key
                let open: SealedShareReader.Open = { share in key.open(share, for: account) }
                return SealedShareReader(accountID: account, isUnlocked: { _ in true }, opener: { _ in open })
            #endif
            }
        }
    }

    private let account = "account-1"

    /// An account's own database and server.
    private func open(_ kind: StoreKind, for inbox: Inbox) async throws -> Harness {
        let h = try await Harness(kind)
        if inbox != .ordinary {
            try await h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker) }
        }
        return h
    }

    /// The share is stored without a note in the ledger and sent, and the user deletes its task.
    private func takeInAndDelete(_ device: Device, _ kind: StoreKind) async throws -> (Harness, ExtensionCommand) {
        let h = try await open(kind, for: device.inbox)
        let share = try device.share(for: account)
        let intake = device.intake(of: account, into: h.repository)
        // The intake has read its ledger. From here on it can't write it.
        try device.blockLedger(of: account)
        #expect(await intake.takeIn().stored == [share.id])
        try #require(device.container.queuedCommandIDs(for: account) == [share.id], "Not noted, so it stays queued")
        await h.repository.flush()
        try #require(try await h.repository.commandSyncStateSnapshot(share.id) == .confirmed)

        let task = try #require(try await h.repository.currentTask(share.taskID))
        try await h.repository.perform(.delete(task))
        await h.repository.flush()
        try #require(try await h.task(share.taskID)?.isDeleted == true)
        try #require(try await h.outbox().isEmpty)
        try device.unblockLedger(of: account)
        return (h, share)
    }

    /// Another repository on the same database. It has not performed any command itself.
    private func reopened(_ h: Harness) -> LiveRepository {
        LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never)
    }

    /// The next launch: a new repository on the same database, and a ledger that knows nothing.
    private func relaunch(_ device: Device, _ h: Harness) async -> ExtensionIntakeReport {
        let repository = reopened(h)
        let report = await device.intake(of: account, into: repository).takeIn()
        await repository.flush()
        return report
    }

    @Test("Sent, then deleted: the task stays deleted", arguments: StoreKind.allCases, Inbox.allCases)
    func deletedSince(kind: StoreKind, inbox: Inbox) async throws {
        let device = Device(inbox)
        defer { device.cleanUp() }
        let (h, share) = try await takeInAndDelete(device, kind)
        let deleted = try await h.task(share.taskID)
        let sent = h.server.sentOps.count

        let report = await relaunch(device, h)
        #expect(report.alreadyTakenIn == [share.id])
        #expect(!report.hasChanges)
        #expect(!report.stoppedEarly)
        #expect(try await h.task(share.taskID) == deleted)
        #expect(h.server.sentOps.count == sent, "Nothing to send")
        #expect(device.container.queuedCommandIDs(for: account) == [])
    }

    @Test(
        "The deleted task counts by its own ID once its command is forgotten",
        arguments: StoreKind.allCases, Inbox.allCases)
    func forgottenCommand(kind: StoreKind, inbox: Inbox) async throws {
        let device = Device(inbox)
        defer { device.cleanUp() }
        let (h, share) = try await takeInAndDelete(device, kind)
        let deleted = try await h.task(share.taskID)
        let sent = h.server.sentOps.count
        // The database keeps the latest outcomes only (`CommandOutcomeLog`).
        try await h.store.write { try $0.setSyncMetadata(nil, for: "command_outcomes") }
        try #require(try await h.repository.commandSyncStateSnapshot(share.id) == .unknown)

        let report = await relaunch(device, h)
        #expect(report.alreadyTakenIn == [share.id])
        #expect(!report.hasChanges)
        #expect(try await h.task(share.taskID) == deleted)
        #expect(h.server.sentOps.count == sent, "Nothing to send")
        #expect(device.container.queuedCommandIDs(for: account) == [])
    }

    @Test("Purged from the Trash since: the task is not made again", arguments: StoreKind.allCases, Inbox.allCases)
    func purgedSince(kind: StoreKind, inbox: Inbox) async throws {
        let device = Device(inbox)
        defer { device.cleanUp() }
        let (h, share) = try await takeInAndDelete(device, kind)
        h.server.purge("task", share.taskID.rawValue)
        await h.repository.refresh()
        try #require(try await h.task(share.taskID) == nil)

        let report = await relaunch(device, h)
        #expect(report.alreadyTakenIn == [share.id])
        #expect(!report.hasChanges)
        #expect(try await h.task(share.taskID) == nil)
        #expect(device.container.queuedCommandIDs(for: account) == [])
    }

    @Test(
        "A task deleted in one account says nothing about a share with the same IDs for another",
        arguments: StoreKind.allCases, Inbox.allCases)
    func otherAccount(kind: StoreKind, inbox: Inbox) async throws {
        let device = Device(inbox)
        defer { device.cleanUp() }
        let (h, share) = try await takeInAndDelete(device, kind)
        #expect(await relaunch(device, h).alreadyTakenIn == [share.id])

        let other = try await open(kind, for: inbox)
        let otherShare = try device.share(for: "account-2")
        try #require(otherShare.id == share.id && otherShare.taskID == share.taskID)
        #expect(await device.intake(of: "account-2", into: other.repository).takeIn().stored == [share.id])
        #expect(try await other.repository.currentTask(share.taskID)?.title == "Read later")
        #expect(try await h.task(share.taskID)?.isDeleted == true)
    }

    #if canImport(CryptoKit)
    @Test(
        "Encrypted since: the user adds an old share whose task was deleted, and it stays deleted",
        arguments: StoreKind.allCases)
    func deletedBeforeEncryption(kind: StoreKind) async throws {
        let device = Device(.ordinary)
        defer { device.cleanUp() }
        let (h, share) = try await takeInAndDelete(device, kind)
        // Without one complete sync the account can't rule out a duplicate and adds nothing.
        await h.repository.refresh()
        try #require(try await h.store.syncCheckpoint().lastSyncedAt != nil)
        let deleted = try await h.task(share.taskID)
        try #require(deleted?.isDeleted == true)
        let sent = h.server.sentOps.count
        try await h.store.write { try $0.setSyncMetadata(Data([1]), for: AccountIdentity.encryptionMarker) }
        let reader = SealedShareReader(accountID: account, isUnlocked: { _ in true }, opener: { _ in { _ in nil } })
        let repository = reopened(h)
        func intake() -> ExtensionCommandIntake {
            ExtensionCommandIntake(
                container: device.container, accountID: account, repository: repository, ledgerFile: nil,
                sealedShares: reader, now: { Fixtures.referenceDate })
        }
        // The database still knows the command: only the file goes.
        #expect(await intake().takeIn().alreadyTakenIn == [share.id])
        #expect(device.container.queuedCommandIDs(for: account) == [])

        // It forgot the command, so the share is offered once more.
        try device.container.enqueue(share)
        try await h.store.write { try $0.setSyncMetadata(nil, for: "command_outcomes") }
        let last = intake()
        #expect(await last.takeIn() == ExtensionIntakeReport())
        try #require(await last.earlierSaves?.shares == [share])
        // Edited or not, the user learns that nothing was saved.
        for notes in ["https://example.com/article", "New notes"] {
            let draft = SharedTaskDraft(title: "Read later", notes: notes)
            #expect(await last.addEarlierShare(share, with: draft) == .deletedSince)
        }
        #expect(device.container.queuedCommands() == [share])
        #expect(await last.discardEarlierSaves([share]))
        await repository.flush()
        #expect(try await h.task(share.taskID) == deleted)
        #expect(h.server.sentOps.count == sent, "Nothing to send")
        #expect(device.container.queuedCommandIDs(for: account) == [])
    }

    @Test(
        "Encrypted since, on a database that gets the task with its first sync: an edit never changes or repeats it",
        arguments: StoreKind.allCases, [true, false])
    func arrivedAfterTheOffer(kind: StoreKind, isDeleted: Bool) async throws {
        let device = Device(.ordinary)
        defer { device.cleanUp() }
        let share = try device.share(for: account)
        let h = try await open(kind, for: .sealed)
        let reader = SealedShareReader(accountID: account, isUnlocked: { _ in true }, opener: { _ in { _ in nil } })
        let intake = ExtensionCommandIntake(
            container: device.container, accountID: account, repository: h.repository, ledgerFile: nil,
            sealedShares: reader, now: { Fixtures.referenceDate })
        await intake.takeIn()
        try #require(await intake.earlierSaves?.shares == [share])
        let draft = SharedTaskDraft(title: "Edited", notes: nil)
        #expect(await intake.addEarlierShare(share, with: draft) == .kept, "Never synced")

        // What the account's earlier sign-in on this device had sent.
        h.server.seed(
            TaskItem(
                id: share.taskID, title: "Read later", deletedAt: isDeleted ? Fixtures.referenceDate : nil,
                createdAt: Fixtures.referenceDate))
        await h.repository.refresh()
        let arrived = try #require(try await h.task(share.taskID))
        try #require(arrived.isDeleted == isDeleted)
        let sent = h.server.sentOps.count
        #expect(await intake.addEarlierShare(share, with: draft) == (isDeleted ? .deletedSince : .changesNotSaved))
        await h.repository.flush()
        #expect(try await h.task(share.taskID) == arrived)
        #expect(h.server.sentOps.count == sent, "Nothing to send")
        #expect(device.container.queuedCommands() == [share])
    }

    @Test("Encrypted since, and never taken in: the edited text is what the account stores and sends")
    func editedShare() async throws {
        let device = Device(.ordinary)
        defer { device.cleanUp() }
        let share = try device.share(for: account)
        let h = try await open(.sqlite, for: .ordinary)
        await h.repository.refresh()
        let reader = SealedShareReader(accountID: account, isUnlocked: { _ in true }, opener: { _ in { _ in nil } })
        let intake = ExtensionCommandIntake(
            container: device.container, accountID: account, repository: h.repository, ledgerFile: nil,
            sealedShares: reader, now: { Fixtures.referenceDate })
        await intake.takeIn()
        let draft = SharedTaskDraft(title: "  Edited ", notes: "First\n\nSecond \n")
        #expect(await intake.addEarlierShare(share, with: draft) == .added)
        let task = try #require(try await h.repository.currentTask(share.taskID))
        #expect(task.title == "Edited")
        #expect(task.notes == "First\n\nSecond")
        #expect(device.container.queuedCommands().isEmpty)
    }
    #endif
}
