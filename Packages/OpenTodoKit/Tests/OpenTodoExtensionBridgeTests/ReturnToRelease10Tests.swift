import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoExtensionBridge

/// What 1.0 deletes in the shared folder, from the tag `app-store/1.0.0` and never to be changed.
/// `Command`, `queuedCommands()` and `removeAllCommands()` are copied word for word. The others are
/// shortened: without the lock, and ``takeIn(for:)`` is only the part of
/// `ExtensionCommandIntake.pass(into:)` about other accounts.
private struct Release10 {
    let container: SharedContainer

    struct Command: Hashable, Codable {
        enum Source: String, Hashable, Codable {
            case widget
            case share
        }

        enum Action: Hashable, Codable {
            case complete(TaskID)
            case reopen(TaskID)
            case create(taskID: TaskID, title: String, notes: String?)
        }

        var version: Int
        var id: CommandID
        var accountID: String
        var action: Action
        var issuedAt: Date
        var source: Source
    }

    private var queueFolders: [URL] {
        ["queue", "completions"].map { container.url.appendingPathComponent($0, isDirectory: true) }
    }

    private func queuedCommands() -> [Command] {
        var seen: Set<CommandID> = []
        var commands: [Command] = []
        for folder in queueFolders {
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file) else { continue }
                let version = Self.version(of: data)
                if let version, version != 1 { continue }
                guard version != nil, let command = try? JSONDecoder().decode(Command.self, from: data),
                    file.lastPathComponent == "\(command.id.rawValue).json"
                else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                if seen.insert(command.id).inserted { commands.append(command) }
            }
        }
        return commands.sorted { ($0.issuedAt, $0.id) < ($1.issuedAt, $1.id) }
    }

    private func removeCommand(ifMatching original: Command) {
        for folder in queueFolders {
            let file = folder.appendingPathComponent("\(original.id.rawValue).json", isDirectory: false)
            guard let data = try? Data(contentsOf: file),
                let current = try? JSONDecoder().decode(Command.self, from: data), current == original
            else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Someone signed in to `account`, and the widgets show it: nobody else's commands stay.
    func takeIn(for account: String) {
        let queued = queuedCommands()
        let shownAccount = container.readState()?.account?.id
        for command in queued where command.accountID != account {
            if container.isRetired(command.accountID) || shownAccount == account { removeCommand(ifMatching: command) }
        }
    }

    /// `account` signed out.
    func removeCommands(of account: String) {
        struct Envelope: Decodable {
            var version: Int
            var accountID: String?
        }
        for folder in queueFolders {
            let files =
                (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                    let envelope = try? JSONDecoder().decode(Envelope.self, from: data), envelope.accountID == account
                else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// A launch while nobody is signed in.
    func removeAllCommands() {
        for folder in queueFolders { try? FileManager.default.removeItem(at: folder) }
    }

    private static func version(of data: Data) -> Int? {
        struct Header: Decodable { var version: Int }
        return (try? JSONDecoder().decode(Header.self, from: data))?.version
    }
}

/// Issue #61: 1.0 can't read a list of several accounts. Signing in there makes a further account,
/// and its intake then deleted what waited for the ones 1.1 has.
@Suite("Shared container: a return to 1.0 (issue #61)")
struct ReturnToRelease10Tests {
    /// Everything that can wait for `account`: a share, one for a picked Inbox, a task from Siri
    /// with its date, and the widget's completion and reopen.
    private static func waiting(for account: String, from seconds: TimeInterval = 0) -> [ExtensionCommand] {
        let inbox = ExtensionCommand.Destination(workspaceID: "ws-work")
        let due = Due.floating(CalendarDay(year: 2030, month: 3, day: 8), hour: 9)
        var commands = [
            ExtensionCommand(
                accountID: account, action: .create(taskID: .generate(), title: "Shared", notes: "Text"),
                issuedAt: referenceNow, source: .share),
            ExtensionCommand(
                accountID: account, action: .create(taskID: .generate(), title: "Shared for work", notes: nil),
                issuedAt: referenceNow, source: .share, destination: inbox),
            ExtensionCommand(
                accountID: account, action: .create(taskID: .generate(), title: "Said", notes: nil),
                issuedAt: referenceNow, source: .share, destination: inbox, due: due),
            ExtensionCommand(accountID: account, action: .complete("t1"), issuedAt: referenceNow, source: .widget),
            ExtensionCommand(accountID: account, action: .reopen("t2"), issuedAt: referenceNow, source: .widget),
        ]
        for index in commands.indices {
            commands[index].issuedAt = referenceNow.addingTimeInterval(seconds + TimeInterval(index))
        }
        return commands
    }

    /// Writes `command` where 1.0 queues it.
    @discardableResult
    private func leave(_ command: ExtensionCommand, in container: SharedContainer) throws -> URL {
        let folder: URL
        if case .create = command.action {
            folder = container.queueFolder
        } else {
            folder = container.completionsFolder
        }
        let file = folder.appendingPathComponent(SharedContainer.fileName(command.id), isDirectory: false)
        try container.write(ExtensionCoder.encode(command), to: file)
        return file
    }

    /// Every file of the queue, by its path in the shared folder: what it holds, and its number, which
    /// a rename keeps and a copy does not.
    private struct File: Hashable {
        var content: Data
        var number: Int?
    }

    private func files(_ container: SharedContainer) throws -> [String: File] {
        var files: [String: File] = [:]
        for folder in ["queue", "completions", "shares", "widget-changes", "sealed"] {
            let url = container.url.appendingPathComponent(folder, isDirectory: true)
            for name in (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] {
                let path = url.appendingPathComponent(name).path
                files["\(folder)/\(name)"] = File(
                    content: try Data(contentsOf: URL(fileURLWithPath: path)),
                    number: try FileManager.default.attributesOfItem(atPath: path)[.systemFileNumber] as? Int)
            }
        }
        return files
    }

    /// Where `command` is safe from 1.0.
    private func place(of command: ExtensionCommand) -> String {
        if case .create = command.action { return "shares/\(command.id.rawValue).json" }
        return "widget-changes/\(command.id.rawValue).json"
    }

    enum Moment: CaseIterable {
        case signIn, signOut, signedOutLaunch
    }

    private func use10(_ moment: Moment, _ container: SharedContainer) throws {
        let old = Release10(container: container)
        switch moment {
        case .signIn:
            try container.writeState(todayState(account: "made-by-1.0", items: []))
            old.takeIn(for: "made-by-1.0")
        case .signOut: old.removeCommands(of: "A")
        case .signedOutLaunch: old.removeAllCommands()
        }
    }

    @Test("1.0 deletes shares, Siri tasks and widget changes from its own folders", arguments: Moment.allCases)
    func whatIsLost(at moment: Moment) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let (a, b) = (Self.waiting(for: "A"), Self.waiting(for: "B", from: 10))
        for command in a + b { try leave(command, in: container) }
        #expect(container.queuedCommands() == a + b)
        try use10(moment, container)
        #expect(container.queuedCommands() == (moment == .signOut ? b : []))
    }

    @Test("What 1.1 saves outlasts all of that, byte for byte", arguments: Moment.allCases)
    func whatStays(at moment: Moment) throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let (a, b) = (Self.waiting(for: "A"), Self.waiting(for: "B", from: 10))
        for command in a + b { try container.enqueue(command) }
        let before = try files(container)
        #expect(Set(before.keys) == Set((a + b).map(place)))
        try use10(moment, container)
        #expect(try files(container) == before)
        #expect(container.queuedCommands() == a + b)
        #expect(container.queuedCommandIDs(for: "A") == Set(a.map(\.id)))
        #expect(container.queuedCompletions() == .read((a + b).filter { $0.source == .widget }))
    }

    @Test("A share for a picked Inbox is saved out of its reach too")
    func pickedInbox() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let choice = ShareChoice(target: ShareTarget(accountID: "B", workspaceID: "ws-work"), accountName: "Office")
        try container.publishShareChoices(ShareChoices(choices: [choice]))
        let result = try container.queueSharedTask(
            SharedTaskDraft(title: "For work", notes: nil), to: .inbox(choice), at: referenceNow)
        guard case let .queued(command) = result else {
            Issue.record("Not queued: \(result)")
            return
        }
        try use10(.signIn, container)
        #expect(container.queuedCommands() == [command])
    }

    // MARK: - What 1.0 left

    @Test("What 1.0 left for the accounts on this device is renamed, not copied; the rest stays")
    func moves() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let (a, b) = (Self.waiting(for: "A"), Self.waiting(for: "B", from: 10))
        for command in a + b { try leave(command, in: container) }
        let own = Self.waiting(for: "made-by-1.0", from: 20)
        for command in own { try leave(command, in: container) }
        // Before audit R7 the widget's completions were among the shares.
        let oldest = ExtensionCommand(
            accountID: "A", action: .complete("t3"), issuedAt: referenceNow.addingTimeInterval(-1), source: .widget)
        try container.write(ExtensionCoder.encode(oldest), to: container.queueFile(oldest.id))
        var newer = a[0]
        newer.id = "newer"
        newer.version = ExtensionSchema.version + 1
        try container.write(ExtensionCoder.encode(newer), to: container.queueFile(newer.id))
        try container.write(ExtensionCoder.encode(a[0]), to: container.queueFile("another-name"))
        try container.write(Data("{".utf8), to: container.queueFile("damaged"))
        let before = try files(container)

        container.secureWaitingCommands(of: ["A", "B"])
        let after = try files(container)
        #expect(Set(after.values) == Set(before.values), "The same files, none of them twice")
        #expect(after.count == before.count)
        for command in [oldest] + a + b { #expect(after[place(of: command)] != nil) }
        let left = Set(after.keys.filter { $0.hasPrefix("queue/") || $0.hasPrefix("completions/") })
        #expect(
            left
                == Set(own.map { ($0.source == .share ? "queue/" : "completions/") + "\($0.id.rawValue).json" })
                .union(["queue/newer.json", "queue/another-name.json", "queue/damaged.json"]))
        container.secureWaitingCommands(of: ["A", "B"])
        #expect(try files(container) == after, "Nothing left to do")

        // Back on 1.0, which takes its own account's in: 1.1 still finds everything in order.
        try use10(.signIn, container)
        #expect(container.queuedCommands() == [oldest] + a + b + own)
        // And what 1.0 saved for A meanwhile is moved the next time.
        let late = Self.waiting(for: "A", from: 30)
        for command in late { try leave(command, in: container) }
        container.secureWaitingCommands(of: ["A", "B"])
        for command in late { #expect(try files(container)[place(of: command)] != nil) }
    }

    @Test("A move that stopped half way goes on; a file that came back is not kept twice, nor put over another")
    func interrupted() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let all = Self.waiting(for: "A")
        for command in all.dropFirst(2) { try leave(command, in: container) }
        for command in all.prefix(2) { try container.enqueue(command) }
        #expect(container.queuedCommands() == all)
        // The first one's old file came back, and the second one's with another text.
        try leave(all[0], in: container)
        var changed = all[1]
        changed.action = .create(taskID: changed.taskID, title: "Another text", notes: nil)
        let conflict = try leave(changed, in: container)
        #expect(container.queuedCommands().map(\.id) == all.map(\.id), "Each once")

        container.secureWaitingCommands(of: ["A"])
        let files = try files(container)
        #expect(Set(files.keys) == Set(all.map(place)).union(["queue/\(conflict.lastPathComponent)"]))
        #expect(files[place(of: all[1])]?.content == (try ExtensionCoder.encode(all[1])))
        #expect(files["queue/\(conflict.lastPathComponent)"]?.content == (try ExtensionCoder.encode(changed)))
        #expect(container.queuedCommands().map(\.id) == all.map(\.id))
    }

    /// As before the first unlock after a restart. A folder takes the file's place, which fails for
    /// root in Linux CI too.
    @Test("What can't be read stays until it can; without the record of sign-outs nothing changes")
    func locked() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let manager = FileManager.default
        let commands = Self.waiting(for: "A")
        for command in commands.dropFirst() { try leave(command, in: container) }
        let locked = container.queueFile(commands[0].id)
        try manager.createDirectory(at: locked, withIntermediateDirectories: true)

        try manager.createDirectory(at: container.retiredFile, withIntermediateDirectories: true)
        container.secureWaitingCommands(of: ["A"])
        container.secureWaitingCommands(of: [])
        #expect(!manager.fileExists(atPath: container.sharesFolder.path))
        #expect(!manager.fileExists(atPath: container.widgetChangesFolder.path))
        #expect(container.queuedCommands() == Array(commands.dropFirst()))

        try manager.removeItem(at: container.retiredFile)
        container.secureWaitingCommands(of: ["A"])
        #expect(manager.fileExists(atPath: locked.path))
        #expect(container.queuedCommandIDs(for: "A") == nil, "Something may still wait")
        #expect(container.queuedCommands() == Array(commands.dropFirst()))

        try manager.removeItem(at: locked)
        try leave(commands[0], in: container)
        container.secureWaitingCommands(of: ["A"])
        #expect(Set(try files(container).keys) == Set(commands.map(place)))
    }

    @Test("A sign-out on 1.0 leaves 1.1's folders: they are cleared later, unless the user is still to be asked")
    func signedOutOn10() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let (a, b) = (Self.waiting(for: "A"), Self.waiting(for: "B", from: 10))
        for command in a + b { try container.enqueue(command) }
        let sealed = ["A", "B"].map {
            SealedShare(
                id: CommandID("sealed-\($0)"), accountID: $0, publicKey: Data([1]), encapsulatedKey: Data([2]),
                ciphertext: Data([3]))
        }
        for share in sealed {
            try container.write(
                ExtensionCoder.encode(share),
                to: container.sealedFolder.appendingPathComponent(SharedContainer.fileName(share.id)))
        }
        try use10(.signOut, container)
        try container.write(Data(#"{"version":1,"accounts":["A"]}"#.utf8), to: container.retiredFile)
        try #require(container.isRetired("A"))
        let before = try files(container)

        container.secureWaitingCommands(of: ["A", "B"])
        #expect(try files(container) == before, "Still on this device: an interrupted sign-out")
        container.secureWaitingCommands(of: ["B"])
        #expect(Set(try files(container).keys) == Set(b.map(place)).union(["sealed/sealed-B.json"]))
        #expect(container.queuedCommands() == b)
    }

    @Test("Saves and looks while the files move: nothing is lost, doubled or missed")
    func concurrent() async throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        let left = (0..<12).flatMap { Self.waiting(for: "A", from: TimeInterval($0 * 10)) }
        for command in left { try leave(command, in: container) }
        let saved = (0..<12).flatMap { Self.waiting(for: "B", from: TimeInterval($0 * 10)) }
        let expected = Set(left.map(\.id))
        let missed = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    container.secureWaitingCommands(of: ["A", "B"])
                    return 0
                }
            }
            group.addTask {
                for command in saved { try container.enqueue(command) }
                return 0
            }
            group.addTask {
                (0..<20).count { _ in
                    container.queuedCommandIDs(for: "A") != expected
                        || !expected.isSubset(of: container.queuedCommands().map(\.id))
                }
            }
            return try await group.reduce(0, +)
        }
        #expect(missed == 0)
        container.secureWaitingCommands(of: ["A", "B"])
        #expect(Set(try files(container).keys) == Set((left + saved).map(place)))
        #expect(container.queuedCommands().count == left.count + saved.count)
    }

    @Test("A share under review is changed where it is, before and after its move")
    func revise() throws {
        let temporary = TemporaryContainer()
        defer { temporary.cleanUp() }
        let container = temporary.container
        var command = Self.waiting(for: "A")[2]
        try leave(command, in: container)
        for (workspace, folder) in [("ws-1", "queue"), ("ws-2", "shares")] {
            let destination = ExtensionCommand.Destination(workspaceID: WorkspaceID(workspace))
            let draft = SharedTaskDraft(title: workspace, notes: nil)
            #expect(try container.reviseShare(command, for: "A", with: draft, destination: destination))
            command.destination = destination
            command.action = .create(taskID: command.taskID, title: workspace, notes: nil)
            #expect(
                try files(container).mapValues(\.content) == [
                    "\(folder)/\(command.id.rawValue).json": try ExtensionCoder.encode(command)
                ])
            container.secureWaitingCommands(of: ["A"])
        }
        #expect(container.queuedCommands() == [command], "With its date")
    }
}
