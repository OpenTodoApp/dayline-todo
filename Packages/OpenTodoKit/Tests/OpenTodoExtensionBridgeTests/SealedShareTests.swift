#if canImport(CryptoKit)
import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoExtensionBridge

// Issue #81: the share sheet saves for an encrypted account by sealing the task to a key only the
// app holds (docs/encrypted-share-inbox-1.1.md). The app publishes the public half; everything an
// extension leaves in the folder is unreadable without the private one.

private let account = "account-1"
private let title = "Sentinel title"
private let notes = "Sentinel notes https://example.com/secret"

/// A folder whose open account is encrypted and was unlocked once.
private struct SealedFolder {
    let temporary = TemporaryContainer()
    let key = ShareInboxKey()
    var container: SharedContainer { temporary.container }

    init(publishing: Bool = true) throws {
        try container.writeState(.withheld)
        if publishing { try container.publishShareInbox(key.address(for: account)) }
    }

    func cleanUp() { temporary.cleanUp() }

    func share(
        _ title: String = title, notes: String? = notes, id: CommandID = .generate()
    ) throws -> ExtensionCommand {
        let draft = SharedTaskDraft(title: title, notes: notes)
        let result = try container.queueSharedTask(
            draft, at: referenceNow, shownFor: SharedAccount(id: account), sealedOnly: true, commandID: id)
        guard case let .queued(command) = result else {
            Issue.record("Not queued: \(result)")
            throw CancellationError()
        }
        return command
    }

    /// The names of the files that hold `text`, unfinished and hidden ones included.
    func files(holding text: String) throws -> [String] {
        try #require(FileManager.default.subpaths(atPath: container.url.path)).filter { file in
            let data = (try? Data(contentsOf: container.url.appendingPathComponent(file))) ?? Data()
            return String(decoding: data, as: UTF8.self).contains(text)
        }
    }

    func write(_ share: SealedShare, as name: String? = nil) throws {
        try FileManager.default.createDirectory(at: container.sealedFolder, withIntermediateDirectories: true)
        try ExtensionCoder.encode(share).write(
            to: container.sealedFolder.appendingPathComponent(name ?? SharedContainer.fileName(share.id)))
    }
}

private func command(
    _ action: ExtensionCommand.Action = .create(taskID: "task-1", title: title, notes: notes),
    source: ExtensionCommand.Source = .share, account: String = account
) -> ExtensionCommand {
    ExtensionCommand(id: "share-1", accountID: account, action: action, issuedAt: referenceNow, source: source)
}

@Suite("Sealed shares: the envelope (issue #81)")
struct SealedShareTests {
    @Test("Only the app's key opens a share, and the envelope shows neither text, task nor time")
    func roundTrip() throws {
        let key = ShareInboxKey()
        let share = try key.address(for: account).seal(command())
        #expect(key.open(share, for: account) == command())
        let stored = try #require(ShareInboxKey(rawRepresentation: key.rawRepresentation))
        #expect(stored.open(share, for: account) == command(), "Also after the key was stored and read")

        let file = try String(decoding: ExtensionCoder.encode(share), as: UTF8.self)
        for text in ["Sentinel", "example.com", "task-1", "create", "issuedAt"] {
            #expect(!file.contains(text), "\(text)")
        }
        #expect(!file.contains(key.rawRepresentation.base64EncodedString()))
        #expect("\(key)" == "ShareInboxKey(<redacted>)")

        let again = try key.address(for: account).seal(command())
        #expect(again.ciphertext != share.ciphertext, "A key pair of its own for every envelope")
        #expect(again.encapsulatedKey != share.encapsulatedKey)
    }

    @Test("Another key, another account or any change makes a share unreadable")
    func bound() throws {
        let key = ShareInboxKey()
        let share = try key.address(for: account).seal(command())
        #expect(ShareInboxKey().open(share, for: account) == nil)
        #expect(key.open(share, for: "account-2") == nil)

        let changes: [(inout SealedShare) -> Void] = [
            { $0.accountID = "account-2" },
            { $0.id = "share-2" },
            { $0.version += 1 },
            { $0.ciphertext[$0.ciphertext.startIndex] ^= 1 },
            { $0.ciphertext.removeLast() },
            { $0.ciphertext = Data() },
            { $0.encapsulatedKey = ShareInboxKey().address(for: account).publicKey },
            { $0.encapsulatedKey = Data([1, 2, 3]) },
            { $0.publicKey = ShareInboxKey().address(for: account).publicKey },
        ]
        for (index, change) in changes.enumerated() {
            var changed = share
            change(&changed)
            #expect(key.open(changed, for: changed.accountID) == nil, "Change \(index)")
            #expect(key.open(changed, for: account) == nil, "Change \(index)")
        }
    }

    /// Whoever can write into the shared folder can seal something to the public key.
    @Test("Only a new task from the share sheet is accepted, never another change")
    func onlyNewTasks() throws {
        let key = ShareInboxKey()
        let address = key.address(for: account)
        for refused in [
            command(.complete("task-1")), command(.reopen("task-1")), command(source: .widget),
            command(.create(taskID: "../task", title: title, notes: nil)),
        ] {
            #expect(try key.open(address.seal(refused), for: account) == nil)
        }
        #expect(throws: SharedContainerError.shareInboxUnavailable) {
            try address.seal(command(account: "account-2"))
        }
    }

    @Test("An address without a usable key seals nothing and is never published")
    func unusableAddress() throws {
        let folder = try SealedFolder(publishing: false)
        defer { folder.cleanUp() }
        let good = folder.key.address(for: account)
        for address in [
            ShareInboxAddress(accountID: account, publicKey: Data()),
            ShareInboxAddress(accountID: account, publicKey: good.publicKey.dropLast()),
            ShareInboxAddress(accountID: " ", publicKey: good.publicKey),
            ShareInboxAddress(accountID: account, publicKey: good.publicKey, version: 2),
        ] {
            #expect(!address.isUsable)
            #expect(throws: SharedContainerError.shareInboxUnavailable) { try address.seal(command()) }
            #expect(throws: SharedContainerError.shareInboxUnavailable) {
                try folder.container.publishShareInbox(address)
            }
            // As if damaged on disk: the share sheet offers the text to copy.
            try ExtensionCoder.encode(address).write(to: folder.container.shareInboxFile)
            #expect(folder.container.shareDestination() == .appOnly)
        }
        try Data("{".utf8).write(to: folder.container.shareInboxFile)
        #expect(folder.container.shareDestination() == .appOnly)
    }
}

@Suite("Sealed shares: the shared folder (issue #81)")
struct SealedShareFolderTests {
    @Test("A share for an encrypted account is written sealed, and nothing readable reaches the folder")
    func saves() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        #expect(container.shareDestination() == .sealedInbox(SharedAccount(id: account)))
        let command = try folder.share("  \(title) ")

        #expect(container.queuedCommands().isEmpty)
        for plain in [container.sharesFolder, container.queueFolder] {
            #expect(!FileManager.default.fileExists(atPath: plain.path))
        }
        #expect(try folder.files(holding: "Sentinel") == [])
        let share = try #require(container.sealedShares(for: account).first)
        #expect(share.id == command.id)
        let opened = try #require(folder.key.open(share, for: account))
        #expect(opened == command)
        #expect(opened.action == .create(taskID: command.taskID, title: title, notes: notes))
        #expect(container.queuedCompletions().commands == [], "The widget never looks at it")
    }

    @Test("A repeated save replaces the share instead of adding another")
    func repeated() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        _ = try folder.share(id: "share-1")
        let edited = try folder.share("Sentinel edited", id: "share-1")
        let shares = folder.container.sealedShares(for: account)
        #expect(shares.count == 1)
        let share = try #require(shares.first)
        #expect(folder.key.open(share, for: account)?.action == edited.action)
    }

    @Test("An address is used only while its own account is withheld")
    func destination() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let sealed = ShareDestination.sealedInbox(SharedAccount(id: account))
        // Today's number names the account and changes nothing.
        try container.writeState(.withholding(SharedWithheldAccount(id: account)))
        #expect(container.shareDestination() == sealed)
        #expect(try !container.withholdKeepingCount(of: account))
        #expect(container.shareDestination() == sealed)

        // Any other state takes the address away for good, also once the folder is withheld again.
        let states: [SharedTodayState] = [
            .signedOut, todayState(items: []), todayState(account: "account-2", items: []),
            .withholding(SharedWithheldAccount(id: "account-2")),
        ]
        for state in states {
            try container.publishShareInbox(folder.key.address(for: account))
            try container.writeState(state)
            #expect(!FileManager.default.fileExists(atPath: container.shareInboxFile.path))
            try container.writeState(.withheld)
            #expect(container.shareDestination() == .appOnly)
        }
        try container.publishShareInbox(folder.key.address(for: account))
        try container.withholdKeepingCount(of: "account-2")
        #expect(container.shareDestination() == .appOnly)
    }

    @Test("Withdrawing spares the account named, and the shares that wait")
    func withdraw() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let command = try folder.share()
        #expect(try !container.withdrawShareInbox(exceptFor: account))
        #expect(try !container.publishShareInbox(folder.key.address(for: account)), "Nothing changed")
        #expect(try container.withdrawShareInbox(exceptFor: "account-2"))
        #expect(try !container.withdrawShareInbox())
        #expect(container.shareDestination() == .appOnly)
        #expect(container.sealedShares(for: account).map(\.id) == [command.id])
    }

    @Test("A sheet that promised encryption never writes plain text, whatever became of the account")
    func neverPlain() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let draft = SharedTaskDraft(title: title, notes: notes)
        func save() throws -> ShareSaveResult {
            try container.queueSharedTask(
                draft, at: referenceNow, shownFor: SharedAccount(id: account), sealedOnly: true)
        }
        try container.writeState(todayState(account: account, items: []))
        #expect(try save() == .appOnly, "The same account, not encrypted any more")
        try container.writeState(todayState(account: "account-2", items: []))
        #expect(try save() == .accountChanged)
        try container.writeState(.signedOut)
        #expect(try save() == .notSignedIn)
        try container.writeState(.withheld)
        #expect(try save() == .appOnly, "The address is gone")
        try container.publishShareInbox(ShareInboxKey().address(for: "account-2"))
        #expect(try save() == .accountChanged)
        #expect(container.sealedShares(for: "account-2").isEmpty)
        #expect(try folder.files(holding: "Sentinel") == [])
    }

    @Test("Checked again under the lock: no share is sealed once the address is another one's or gone")
    func staleAddress() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        try container.publishShareInbox(ShareInboxKey().address(for: "account-2"))
        #expect(throws: SharedContainerError.contentWithheld) { try container.enqueueSealed(command()) }
        try container.withdrawShareInbox()
        #expect(throws: SharedContainerError.contentWithheld) { try container.enqueueSealed(command()) }
        #expect(container.sealedShares(for: account).isEmpty)
    }

    @Test("A write that fails leaves nothing, and the same save works once it can be written")
    func failedWrite() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        // A file where the folder belongs.
        let place = folder.container.url.appendingPathComponent("sealed")
        try Data().write(to: place)
        let draft = SharedTaskDraft(title: title, notes: notes)
        #expect(throws: (any Error).self) {
            try folder.container.queueSharedTask(draft, at: referenceNow, sealedOnly: true, commandID: "share-1")
        }
        #expect(try folder.files(holding: "Sentinel") == [])
        try FileManager.default.removeItem(at: place)
        _ = try folder.share(id: "share-1")
        #expect(folder.container.sealedShares(for: account).map(\.id) == ["share-1"])
    }

    @Test("What an interrupted write left is no share, and goes when the app publishes its key again")
    func interruptedWrite() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let command = try folder.share()
        let leftover = folder.container.sealedFolder.appendingPathComponent(".dat.nosync1234.abcdef")
        try Data("half an envelope".utf8).write(to: leftover)
        #expect(folder.container.sealedShares(for: account).map(\.id) == [command.id])
        #expect(folder.container.queuedCommandIDs(for: account) == [command.id])
        try folder.container.publishShareInbox(folder.key.address(for: account))
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(folder.container.sealedShares(for: account).map(\.id) == [command.id])
    }

    @Test("Damaged files are removed; a newer build's share stays and counts")
    func damagedFiles() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let good = try folder.share()
        var renamed = try folder.key.address(for: account).seal(command())
        try folder.write(renamed, as: "another-name.json")
        try Data("{\"version\":1".utf8).write(to: container.sealedFolder.appendingPathComponent("cut-off.json"))
        renamed.id = "newer"
        renamed.version = 2
        try folder.write(renamed)

        #expect(container.queuedCommandIDs(for: account) == [good.id, "newer"], "Counting removes nothing")
        #expect(container.sealedShares(for: account).map(\.id) == [good.id])
        let left = try FileManager.default.contentsOfDirectory(atPath: container.sealedFolder.path)
        #expect(Set(left) == [SharedContainer.fileName(good.id), "newer.json"])
    }

    @Test("Sealed shares count for the sign-out question, and an unreadable folder is unknown, not empty")
    func counting() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let sealed = try folder.share()
        let plain = ExtensionCommand(
            accountID: account, action: .complete("t1"), issuedAt: referenceNow, source: .widget)
        try container.enqueue(plain)
        #expect(container.queuedCommandIDs(for: account) == [sealed.id, plain.id])
        #expect(container.unsealedCommandIDs(for: account) == [plain.id])
        #expect(container.queuedCommandIDs(for: "account-2") == [])

        try FileManager.default.removeItem(at: container.sealedFolder)
        try Data().write(to: container.url.appendingPathComponent("sealed"))
        #expect(container.queuedCommandIDs(for: account) == nil)
        #expect(container.unsealedCommandIDs(for: account) == [plain.id])
    }

    @Test("Every sealed save racing sign-out is either counted or refused")
    func concurrentRetirement() async throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        let first = try folder.share()
        var saved: Set<CommandID> = [first.id]
        var confirmed: Set<CommandID>?
        try await withThrowingTaskGroup(of: CommandID?.self) { group in
            for index in 0..<12 {
                let save = ExtensionCommand(
                    accountID: account, action: .create(taskID: .generate(), title: title, notes: notes),
                    issuedAt: referenceNow, source: .share)
                group.addTask {
                    let writer = SharedContainer(url: container.url)
                    do {
                        try writer.enqueueSealed(save)
                        return save.id
                    } catch SharedContainerError.accountSignedOut {
                        return nil
                    }
                }
                if index == 5 {
                    let retired = try container.retire(account) { seen in
                        confirmed = seen
                        return seen != nil
                    }
                    try #require(retired)
                }
            }
            for try await id in group {
                if let id { saved.insert(id) }
            }
        }
        #expect(confirmed == saved)
        #expect(container.sealedShares(for: account).isEmpty)
    }

    @Test("Sign-out removes the account's sealed shares and its address, and fences later ones")
    func retire() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let container = folder.container
        // Another encrypted account's share waits for its return.
        let other = ShareInboxKey()
        try container.publishShareInbox(other.address(for: "account-2"))
        let kept = try container.queueSharedTask(SharedTaskDraft(title: "Other", notes: nil), at: referenceNow)
        try container.publishShareInbox(folder.key.address(for: account))
        let command = try folder.share()
        let leftover = container.sealedFolder.appendingPathComponent("unfinished")
        try Data().write(to: leftover)

        #expect(try !container.retire(account) { $0 == [] }, "Not warned about: nothing changes")
        #expect(container.sealedShares(for: account).map(\.id) == [command.id])
        #expect(try container.retire(account) { $0 == [command.id] })

        #expect(container.sealedShares(for: account).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: container.shareInboxFile.path))
        #expect(!FileManager.default.fileExists(atPath: leftover.path))
        #expect(container.shareDestination() == .signedOut)
        guard case let .queued(waiting) = kept else {
            Issue.record("Not queued")
            return
        }
        #expect(container.sealedShares(for: "account-2").map(\.id) == [waiting.id])

        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.publishShareInbox(folder.key.address(for: account))
        }
        try container.writeState(.withheld)
        #expect(throws: SharedContainerError.accountSignedOut) {
            try container.enqueueSealed(command)
        }
        // An address that came back on disk is still nobody's.
        try ExtensionCoder.encode(folder.key.address(for: account)).write(to: container.shareInboxFile)
        #expect(container.shareDestination() == .appOnly)
    }

    @Test("A launch without any account removes every sealed share and the address")
    func resetWithoutAccount() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        _ = try folder.share()
        try folder.container.reset()
        #expect(!FileManager.default.fileExists(atPath: folder.container.sealedFolder.path))
        #expect(!FileManager.default.fileExists(atPath: folder.container.shareInboxFile.path))
    }

    @Test("A share replaced after it was read is not removed with the one that was taken in")
    func replacedMeanwhile() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        _ = try folder.share(id: "share-1")
        let read = try #require(folder.container.sealedShares(for: account).first)
        _ = try folder.share("Sentinel edited", id: "share-1")
        folder.container.removeSealedShare(ifMatching: read)
        let current = try #require(folder.container.sealedShares(for: account).first)
        #expect(current != read)
        folder.container.removeSealedShare(ifMatching: current)
        #expect(folder.container.sealedShares(for: account).isEmpty)
    }

    @Test("Text that would outgrow the server's limit once encrypted is refused, and can be shortened")
    func sizeLimit() throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        let limit = folder.container.shareDestination().maximumTextBytes
        #expect(limit == SyncValueSize.maximumBytesBeforeEncryption)
        #expect(ShareDestination.appOnly.maximumTextBytes == SyncValueSize.maximumBytes)
        let fitting = String(repeating: "a", count: limit - 2)
        _ = try folder.share(notes: fitting)

        let long = SharedTaskDraft(title: title, notes: fitting + "a", maximumTextBytes: limit)
        #expect(SyncValueSize.fits(fitting + "a"), "An ordinary account could send it")
        #expect(!long.canSave)
        #expect(long.fieldsTooLongToSync == [.notes])
        #expect(try folder.container.queueSharedTask(long, at: referenceNow) == .tooLong([.notes]))
        let short = long.shortenedToFit()
        #expect(short.canSave)
        #expect(short.notes == fitting)
    }

    /// The app's encryption never wraps what looks encrypted already, so it could not store it.
    @Test(
        "Text that looks like an encrypted value stays in the sheet to copy",
        arguments: ["enc:v1:abc", " enc: list"])
    func reservedText(text: String) throws {
        let folder = try SealedFolder()
        defer { folder.cleanUp() }
        for draft in [SharedTaskDraft(title: text, notes: nil), SharedTaskDraft(title: title, notes: text)] {
            #expect(try folder.container.queueSharedTask(draft, at: referenceNow) == .appOnly)
        }
        #expect(folder.container.sealedShares(for: account).isEmpty)
    }
}
#endif
