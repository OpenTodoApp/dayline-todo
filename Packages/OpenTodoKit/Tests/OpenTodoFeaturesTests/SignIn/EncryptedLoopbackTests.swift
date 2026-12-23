#if DEBUG && os(macOS) && canImport(CommonCrypto)
import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// Run through scripts/qa/encrypted_loopback.py. The disposable server accepts only
/// synthetic accounts. No existing profile, login Keychain or real token is used.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["DAYLINE_E2EE_FIXTURE"] != nil))
struct EncryptedLoopbackTests {
    private struct Fixture: Decodable, CustomReflectable {
        let port: UInt16
        let firstToken: String
        let secondToken: String
        let user: String
        let ownerToken: String
        let sharedProject: String
        let sharedTask: String
        let tree: String
        let child: String
        /// Present when the launcher has Node: a task sealed by standard WebCrypto.
        let web: Web?
        /// When requested, the local server's bundled web app makes the competing edit.
        let webUI: Bool?
        /// When requested, the launcher restores a backup taken before the first sync.
        let restore: Bool?
        let lostProject: String?
        let lostTask: String?
        /// Absent with `restore`: a second shared project, and a task with a subtask in the first
        /// one that moves there and back.
        let moveProject: String?
        let moveTask: String?
        let moveChild: String?

        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    /// Written by scripts/qa/encrypted_loopback_webcrypto.mjs, the browser-compatible client:
    /// a personal task whose title is sealed as v1 and whose notes are sealed as v2.
    private struct Web: Decodable, CustomReflectable {
        let task: String
        let title: String
        let notes: String
        let revisedTitle: String
        let device: String
        let ops: [SyncOp]

        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    /// Forwards to the real loopback transport. Offline refuses before sending. Losing
    /// replies delivers a sync request to the server and then drops its answer.
    private final class FlakyTransport: HTTPTransport {
        enum Mode: Sendable { case online, offline, losingSyncReplies }
        private struct State: Sendable {
            var mode = Mode.online
            var lost = 0
            var refused = 0
        }

        private let base: any HTTPTransport
        private let state = Mutex(State())

        init(_ base: any HTTPTransport) { self.base = base }

        func set(_ mode: Mode) { state.withLock { $0.mode = mode } }
        var lost: Int { state.withLock { $0.lost } }
        var refused: Int { state.withLock { $0.refused } }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            switch state.withLock({ $0.mode }) {
            case .offline:
                state.withLock { $0.refused += 1 }
                throw URLError(.notConnectedToInternet)
            case .losingSyncReplies where request.url.path == "/api/v1/sync":
                _ = try await base.send(request)
                state.withLock { $0.lost += 1 }
                throw URLError(.networkConnectionLost)
            case .online, .losingSyncReplies:
                return try await base.send(request)
            }
        }
    }

    /// Only authorize the named changes to this fixture's tasks.
    private struct ConfirmFixture: SharedDisclosureConfirming {
        let task: TaskID
        let destination: String
        let user: String
        let undoTask: TaskID
        let createdTask: TaskID
        let editedTask: TaskID
        let tree: String
        let child: String
        let titles: Set<String>
        let sections = SectionQuestions()
        let moves = MoveQuestions()

        func confirm(_ request: SharedDisclosureRequest) async -> Bool {
            if case .moveTaskBetweenSharedProjects = request.operation { return await moves.answer(request) }
            guard request.user == user, request.destinationProjectID.rawValue == destination,
                request.destinationName == "Synthetic shared project"
            else { return false }
            switch request.operation {
            case .changeSection, .placeTask: return sections.answer(request)
            default: break
            }
            if request.taskID.rawValue == tree {
                return request.taskCount == 2 && request.title == "Shared parent"
                    && request.sourceProjectID == nil && request.operation == .createSharedTask(notes: nil)
                    && request.contentRevision.map(\.field) == ["deleted_at", "deleted_at"]
                    && Set(request.contentRevision.map(\.id)) == [tree, child]
            }
            guard request.taskCount == 1 else { return false }
            if request.taskID == undoTask {
                if case let .occurrence(action) = request.operation {
                    guard request.title == "Temporary", request.sourceProjectID?.rawValue == destination,
                        request.keptRule == "every day", action.due == .allDay(Self.day)
                    else { return false }
                    switch action.kind {
                    case .complete, .skip:
                        return action.notes == "Temporary note" && !action.passesOn && request.contentRevision.isEmpty
                    case .undo:
                        let record = TaskID.occurrenceRecord(of: undoTask, on: Self.day)
                        return !request.contentRevision.isEmpty
                            && request.contentRevision.allSatisfy {
                                $0.id == undoTask.rawValue || $0.id == record.rawValue
                            }
                    }
                }
                if request.operation == .deleteTask(notes: "Temporary note")
                    || (request.operation == .createSharedTask(notes: "Temporary note")
                        && !request.contents.isEmpty)
                {
                    return request.title == "Temporary" && request.sourceProjectID?.rawValue == destination
                        && request.contentRevision.map(\.field) == ["deleted_at"]
                        && request.contentRevision.first?.id == undoTask.rawValue
                }
                if request.operation == .editTaskText(notes: nil), request.title == "Temporary" {
                    let revision = request.contentRevision
                    guard request.sourceProjectID?.rawValue == destination, revision.count == 2,
                        Set(revision.map(\.field)) == ["recurrence", "due"]
                    else { return false }
                    var scheduled = TaskItem(id: undoTask, title: "Temporary", createdAt: Date())
                    let empty = FieldValue.json(TaskField.due.value(of: scheduled))
                    scheduled.due = .allDay(Self.day)
                    let due = FieldValue.json(TaskField.due.value(of: scheduled))
                    let rule = FieldValue.json(JSONCoding.encode("every day"))
                    let none = FieldValue.json(JSONCoding.encode(String?.none))
                    return [true, false].contains { adding in
                        revision.allSatisfy { field in
                            let old = field.field == "due" ? empty : none
                            let new = field.field == "due" ? due : rule
                            return field.id == undoTask.rawValue && field.value == (adding ? new : old)
                                && field.previous == (adding ? old : new)
                        }
                    }
                }
                return request.operation == .createSharedTask(notes: "Temporary note") && request.title == "Temporary"
            }
            if request.taskID == createdTask {
                return (request.operation == .createSharedTask(notes: "Shared note") && request.title == "New task")
                    || (request.operation == .editTaskText(notes: nil) && request.title == "Updated task")
                    || (request.operation == .createSharedTask(notes: "Shared note") && request.title == "Updated task"
                        && request.contentRevision.map(\.field) == ["deleted_at"] && request.sourceProjectID == nil)
            }
            if request.operation == .editTaskText(notes: "Held shared note") {
                return request.taskID == editedTask && request.sourceProjectID?.rawValue == destination
                    && titles.contains(request.title)
            }
            if case .editTaskText(notes: nil) = request.operation {
                return request.taskID == editedTask && request.sourceProjectID?.rawValue == destination
                    && titles.contains(request.title)
            }
            let move = request.operation == .moveTaskAcrossScopes || request.operation == .redoMoveTaskAcrossScopes
            return move && request.taskID == task && request.sourceProjectID == nil
        }

        static let day = CalendarDay(year: 2032, month: 3, day: 15)
    }

    /// Answers the questions about the project's sections and about a task's place in them. The
    /// test announces each change first. One announcement approves one question, and only if it
    /// shows exactly that change. Every other question is declined and counted.
    private final class SectionQuestions: Sendable {
        struct Change: Sendable {
            let operation: SharedDisclosureRequest.Operation
            /// The section's name after the change, or the title of the task that is moved.
            let title: String
            /// Empty for a change of a section.
            let task: TaskID
            let count: Int
            let account: SharedIntentAccount
            let owner: String
            /// All writes with their old values, for the time in milliseconds the change was planned at.
            let writes: @Sendable (Int64) -> [FieldWrite]

            func matches(_ request: SharedDisclosureRequest) -> Bool {
                guard request.operation == operation, request.title == title, request.taskID == task,
                    request.taskCount == count, request.ownerID == owner
                else { return false }
                guard request.accountID == account.accountID, request.server == account.server,
                    request.user == account.user, request.sourceProjectID == request.destinationProjectID
                else { return false }
                guard request.names == .init(), request.contents.isEmpty, request.keptRule == nil else { return false }
                let shown = request.contentRevision
                let times = shown.compactMap { write -> Int64? in
                    guard case .milliseconds(let time) = write.value else { return nil }
                    return time
                }
                let now = JSONCoding.milliseconds(Date())
                guard times.allSatisfy({ abs(now - $0) < 300_000 }) else { return false }
                let expected = writes(times.first ?? now)
                return shown.count == expected.count && Set(shown) == Set(expected)
            }
        }

        private struct State: Sendable {
            var announced: Change?
            var approved: [SharedDisclosureRequest] = []
            var declined = 0
        }

        private let state = Mutex(State())

        func announce(_ change: Change) { state.withLock { $0.announced = change } }

        func answer(_ request: SharedDisclosureRequest) -> Bool {
            state.withLock { current in
                guard let change = current.announced, change.matches(request) else {
                    current.declined += 1
                    return false
                }
                current.announced = nil
                current.approved.append(request)
                return true
            }
        }

        /// The answers since the last call. An announcement nobody asked about is dropped.
        func take() -> (approved: [SharedDisclosureRequest], declined: Int) {
            state.withLock { current in
                let answers = (approved: current.approved, declined: current.declined)
                current = State()
                return answers
            }
        }
    }

    /// Answers the questions about a task that goes from one shared project to the other, or back.
    /// The test announces each one first. One announcement gives one answer, and only to a
    /// question that shows exactly that move. Every other question is declined and counted.
    private final class MoveQuestions: Sendable {
        enum Answer: Sendable {
            case no, yes
            /// The question stays open until the move is cancelled. Only then the answer is yes.
            case yesOnceCancelled
        }

        struct Question: Sendable {
            /// Without the command's ID, which the test compares afterwards, and without the
            /// writes, which `writes` judges.
            let request: SharedDisclosureRequest
            let writes: @Sendable ([FieldWrite]) -> Bool

            func matches(_ shown: SharedDisclosureRequest) -> Bool {
                var expected = request
                expected.commandID = shown.commandID
                expected.contentRevision = shown.contentRevision
                return expected == shown && writes(shown.contentRevision)
            }
        }

        private struct State: Sendable {
            var announced: Question?
            var answer = Answer.no
            var answered: [SharedDisclosureRequest] = []
            var unexpected = 0
            var isOpen = false
        }

        private let state = Mutex(State())

        /// Whether a question is open that waits for the move to be cancelled.
        var isOpen: Bool { state.withLock { $0.isOpen } }

        func announce(_ question: Question, answer: Answer) {
            state.withLock { current in
                current.announced = question
                current.answer = answer
            }
        }

        func answer(_ request: SharedDisclosureRequest) async -> Bool {
            let answer = state.withLock { current -> Answer in
                guard let question = current.announced, question.matches(request) else {
                    current.unexpected += 1
                    return .no
                }
                current.announced = nil
                current.answered.append(request)
                current.isOpen = current.answer == .yesOnceCancelled
                return current.answer
            }
            switch answer {
            case .no: return false
            case .yes: return true
            case .yesOnceCancelled:
                // The cancellation ends the wait. Without one the answer is no.
                try? await Task.sleep(for: .seconds(30))
                state.withLock { $0.isOpen = false }
                return Task.isCancelled
            }
        }

        /// The questions since the last call. An announcement nobody asked about is dropped.
        func take() -> (answered: [SharedDisclosureRequest], unexpected: Int) {
            state.withLock { current in
                let questions = (answered: current.answered, unexpected: current.unexpected)
                current = State()
                return questions
            }
        }
    }

    private struct Device {
        let database: SQLiteLocalStore
        let transport: EncryptedAccountTransport
        let session: EncryptedSessionTransport
        let repository: LiveRepository
        var engine: SyncEngine { repository.syncEngine }

        init(
            server: ServerAddress, client: OpenTodoClient, user: String, confirmation: ConfirmFixture? = nil,
            directory: URL, batchSize: Int = 500
        ) async throws {
            let owner = AccountID.generate()
            let credentials = InMemoryCredentialStore()
            let store = try SQLiteLocalStore.sealed(
                at: directory.appendingPathComponent(owner.rawValue), accountID: owner.rawValue, server: server.url,
                loadKey: {
                    try credentials.credential(.databaseKey, for: owner).flatMap { Data(base64Encoded: $0.value) }
                },
                saveKey: { bytes in
                    try credentials.setCredential(
                        StoredCredential(value: bytes.base64EncodedString()), .databaseKey, for: owner)
                })
            let account = SignedInAccount(server: server, connectionMode: .tunnelOnly, userID: user)
            var opened: EncryptedSessionTransport?
            repository = try LiveRepository.accountBound(
                store: store, accountID: owner.rawValue, client: client,
                userID: UserID(user), options: .init(autoSync: false, batchSize: batchSize),
                confirmDisclosure: confirmation
            ) { database in
                let session = try EncryptedSessionTransport(
                    account: StoredAccount(id: owner, account: account, signedInAt: Date()), client: client,
                    credentials: credentials, database: database)
                opened = session
                return session
            }
            self.database = store
            self.session = try #require(opened)
            self.transport = try #require(opened?.unlocking)
        }
    }

    @Test("Encrypted offline task round trip with two SQLite clients and a disposable OpenTodo server")
    func roundTrip() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["DAYLINE_E2EE_FIXTURE"])
        let file = URL(fileURLWithPath: path)
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
        let server = try ServerAddress(parsing: "http://127.0.0.1:\(fixture.port)")
        let config = try #require(ServerConfiguration(baseURL: server.url))
        func client(_ token: String) -> OpenTodoClient {
            OpenTodoClient(
                server: config, transport: URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] },
                auth: OpenTodoTokenAuth(token: .init(token)))
        }
        let firstClient = client(fixture.firstToken)
        let secondClient = client(fixture.secondToken)
        let id = TaskID(UUID().uuidString.lowercased())
        let shared = "Approved shared edit " + UUID().uuidString
        let offline = "Revoked offline edit " + UUID().uuidString
        let confirmation = ConfirmFixture(
            task: id, destination: fixture.sharedProject, user: fixture.user,
            undoTask: TaskID(UUID().uuidString.lowercased()),
            createdTask: TaskID(UUID().uuidString.lowercased()), editedTask: TaskID(fixture.sharedTask),
            tree: fixture.tree, child: fixture.child, titles: [shared, offline])
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try await Device(
            server: server, client: firstClient, user: fixture.user, confirmation: confirmation, directory: directory)
        let second = try await Device(
            server: server, client: secondClient, user: fixture.user, directory: directory, batchSize: 1)
        if fixture.restore == true {
            let repeating = try #require(fixture.web)
            let request = SyncRequest(device: repeating.device, cursor: 0, ops: repeating.ops)
            let result = try await secondClient.sync(request)
            try #require(result.applied == repeating.ops.count && result.rejected.isEmpty)
        }
        let title = "Synthetic private trip " + UUID().uuidString
        let note = "Synthetic private note " + UUID().uuidString
        let task = TaskItem(id: id, title: title, notes: note, createdAt: Date())
        _ = try await first.repository.perform(.create(id: .generate(), task: task))
        let ops = try await first.database.pendingOps(.sendable, limit: nil)
        try #require(!ops.isEmpty)
        let locked = await first.engine.sync()
        try #require(locked.outcome == .credentialsUnavailable)
        try #require(first.session.currentStatus == .locked)
        let pending = try await first.database.pendingOps(.sendable, limit: nil)
        try #require(pending.map(\.id) == ops.map(\.id))
        try await first.transport.unlock(.passphrase("Dayline cafe\u{301} 🔏"))
        let uploaded = await first.engine.sync()
        try #require(uploaded.outcome == .completed)
        try #require(first.session.currentStatus == .unlocked)
        try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
        // Inspect the real server's raw sync reply without the decrypting transport.
        let raw = try await secondClient.sync(SyncRequest(device: UUID().uuidString, cursor: 0, ops: []))
        let fields = raw.ops.filter { $0.entityId == id.rawValue }
        for field in ["title", "description"] {
            let op = try #require(fields.first { $0.field == field })
            guard case .string(let value) = op.value, value.hasPrefix("enc:v1:") else {
                Issue.record("Expected an encrypted content field")
                return
            }
        }
        let body = String(decoding: try JSONEncoder().encode(raw.ops), as: UTF8.self)
        try #require(!body.contains(title) && !body.contains(note))
        if fixture.restore == true {
            try await checkRestore(
                fixture, owner: client(fixture.ownerToken), member: first, fresh: second, raw: secondClient,
                personal: task, approved: shared, file: file)
            await first.session.close()
            await second.session.close()
            try Data("passed".utf8).write(to: file.appendingPathExtension("result"))
            return
        }
        try await second.transport.unlock(
            .recovery("QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"))
        let pulled = await second.engine.sync()
        try #require(pulled.outcome == .completed)
        let registers = try await second.database.fieldRegisters().filter { $0.entity == .task(id) }
        for (field, expected) in [("title", title), ("description", note)] {
            let stored = try #require(registers.first { $0.field == field })
            let text = try JSONDecoder().decode(String.self, from: stored.value)
            try #require(text == expected)
        }
        // Reverse the direction and check an edit to a server-confirmed task after relocking.
        try await first.transport.lock()
        let revised = "Second client edit " + UUID().uuidString
        let changes = TaskChanges(title: .init(old: title, new: revised))
        _ = try await second.repository.perform(.update(id: .generate(), taskID: id, changes: changes))
        let edited = await second.engine.sync()
        try #require(edited.outcome == .completed)
        try #require(try await second.database.pendingOps(.all, limit: nil).isEmpty)
        let page = try await firstClient.sync(SyncRequest(device: UUID().uuidString, cursor: 0, ops: []))
        let encoded = String(decoding: try JSONEncoder().encode(page.ops), as: UTF8.self)
        try #require(!encoded.contains(revised))
        let stillLocked = await first.engine.sync()
        try #require(stillLocked.outcome == .credentialsUnavailable)
        try await first.transport.unlock(.passphrase("Dayline cafe\u{301} 🔏"))
        let refreshed = await first.engine.sync()
        try #require(refreshed.outcome == .completed)
        let updated = try await first.database.fieldRegisters().first { $0.entity == .task(id) && $0.field == "title" }
        let data = try #require(updated?.value)
        try #require(try JSONDecoder().decode(String.self, from: data) == revised)
        // The second device can plan only one op, so its replacement cannot
        // appear in the same request as the oversized note.
        try await checkOversizedEdit(second, first, task: id, note: note)
        // The server should expose the copy, and only the copy, to the project owner.
        let owner = client(fixture.ownerToken)
        let destination = TaskPlacement(projectID: ProjectID(fixture.sharedProject))
        let initialMove = try await first.repository.perform(
            .move(id: .generate(), taskID: id, from: task.placement, to: destination))
        let cancelledCopy = try #require(await first.repository.replacement(of: id))
        let localUndo = try await first.repository.undo(initialMove)
        try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
        try #require(try await first.database.task(cancelledCopy) == nil)
        try #require(try await first.database.task(id)?.isDeleted == false)
        let confirmedMove = try await first.repository.undo(localUndo)
        let copy = try #require(await first.repository.replacement(of: id))
        try #require(copy != id && copy != cancelledCopy)
        let moved = await first.engine.sync()
        if moved.outcome != .completed {
            let fields = try await first.database.pendingOps(.all, limit: nil).map(\.field)
            Issue.record("Move paused at \(first.session.currentStatus), fields \(fields.sorted())")
        }
        try #require(moved.outcome == .completed)
        try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
        let sharedCopy = try await owner.task(id: copy)
        try #require(sharedCopy.title == revised && sharedCopy.notes == note + " corrected")
        let ownerDevice = UUID().uuidString
        let ownerPage = try await owner.sync(SyncRequest(device: ownerDevice, cursor: 0, ops: []))
        try #require(!ownerPage.hasMore)
        try #require(!ownerPage.ops.contains { $0.entityId == id.rawValue || $0.entityId == cancelledCopy.rawValue })

        // Once the owner has seen a copy, undo can only withdraw it. The original
        // content must never accompany the deletion or the newly approved restore.
        var cursor = ownerPage.cursor
        var command = confirmedMove
        for withdrawing in [true, false] {
            command = try await first.repository.undo(command)
            let result = await first.engine.sync()
            try #require(result.outcome == .completed)
            try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
            let delta = try await owner.sync(SyncRequest(device: ownerDevice, cursor: cursor, ops: []))
            try #require(!delta.hasMore)
            try #require(!delta.ops.contains { $0.entityId == id.rawValue || $0.entityId == cancelledCopy.rawValue })
            let changes = delta.ops.filter { $0.entityId == copy.rawValue }
            try #require(changes.count == 1)
            try #require(changes[0].field == "deleted_at")
            try #require((changes[0].value != .null) == withdrawing)
            cursor = delta.cursor
        }
        try await checkSharedUndo(confirmation, owner: owner, member: first)
        try await checkPrivateMove(confirmation, owner: owner, member: first, second: second, rawClient: secondClient)
        try await checkTree(fixture, owner: owner, member: first, second: second)
        try await checkSections(
            fixture, questions: confirmation.sections, owner: owner, member: first, second: second)
        try await checkMoveBetweenProjects(
            fixture, questions: confirmation.moves, owner: owner, member: first, second: second)
        try await checkSharing(fixture, owner: owner, member: first, shared: shared, offline: offline)
        if let web = fixture.web {
            try await checkBrowser(web, raw: secondClient, member: first, other: second, file: file)
        }
        let network = FlakyTransport(URLSessionTransport(timeout: 10) { $0.connectionProxyDictionary = [:] })
        let third = try await Device(
            server: server,
            client: OpenTodoClient(
                server: config, transport: network, auth: OpenTodoTokenAuth(token: .init(fixture.firstToken))),
            user: fixture.user, directory: directory)
        let fresh = try await Device(server: server, client: secondClient, user: fixture.user, directory: directory)
        try await checkRetryAndConflict(
            third, network: network, other: second, fresh: fresh, raw: secondClient,
            webUI: fixture.webUI == true ? file : nil)
        try await checkSchedulingChanges(third, peer: fresh)
        await third.session.close()
        await fresh.session.close()
        await first.session.close()
        await second.session.close()
        try #require(first.session.currentStatus == .blocked(.closed))
        try #require(second.session.currentStatus == .blocked(.closed))
        // The launcher distinguishes success from a skipped suite or a filter matching no tests.
        try Data("passed".utf8).write(to: file.appendingPathExtension("result"))
    }

    /// The launcher puts back a backup older than `personal` while an approved shared edit is
    /// still queued. The new generation must revoke that approval and pull again from zero
    /// without sending anything. Only after the explicit discard does the private task go out
    /// again, sealed, and nothing the project owner can see ever changes.
    private func checkRestore(
        _ fixture: Fixture, owner: OpenTodoClient, member: Device, fresh: Device, raw: OpenTodoClient,
        personal: TaskItem, approved: String, file: URL
    ) async throws {
        let lostProject = ProjectID(try #require(fixture.lostProject))
        let lostTask = TaskID(try #require(fixture.lostTask))
        let recurring = try #require(fixture.web)
        let recurringID = TaskID(recurring.task)
        let saved = try #require(try await member.database.task(recurringID))
        try #require(saved.title == recurring.title && saved.serverFacts.recurrence == "every day")
        try #require(try await member.database.task(lostTask)?.projectID == lostProject)
        try #require(try await member.database.read { try RestoreAccessLoss.notice($0) } == nil)
        let shared = TaskID(fixture.sharedTask)
        let account = member.session.intentAccount
        try #require(try await member.database.task(personal.id)?.title == personal.title)
        let original = try #require(try await member.database.task(shared))
        try #require(original.title == "Shared original" && original.notes == "Original shared note")
        let changes = TaskChanges(title: .init(old: original.title, new: approved))
        let edit = try await member.repository.perform(.update(id: .generate(), taskID: shared, changes: changes))
        let notes = TaskChanges(notes: .init(old: original.notes, new: "Held shared note"))
        let noteEdit = try await member.repository.perform(.update(id: .generate(), taskID: shared, changes: notes))
        let queued = try await member.database.pendingOps(.all, limit: nil)
        try #require(queued.map(\.commandID) == [edit, noteEdit])
        let approvals = try await member.database.read { try SharedIntentLedger.intents(for: account, in: $0) }
        try #require(Set(approvals.map(\.opID)) == Set(queued.map { $0.id.rawValue }))
        try #require(approvals.allSatisfy { $0.revokedAt == nil })
        let before = try #require(try await member.database.syncCheckpoint().generation)

        try Data("ready".utf8).write(to: file.appendingPathExtension("restore"), options: .atomic)
        let signal = file.appendingPathExtension("restored")
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while (try? Data(contentsOf: signal)) != Data("ready".utf8) {
            try #require(ContinuousClock.now < deadline, "The launcher did not restore the server")
            try await Task.sleep(for: .milliseconds(100))
        }
        // The server itself must have gone back before Dayline contacts it again.
        let restored = try await raw.sync(SyncRequest(device: UUID().uuidString, cursor: 0, ops: []))
        try #require(!restored.generation.isEmpty && restored.generation != before)
        try #require(!restored.hasMore && !restored.ops.contains { $0.entityId == personal.id.rawValue })
        try #require(try await owner.task(id: shared).title == original.title)
        let visible = try await serverOps(owner).map(\.id)

        // The answer naming the new generation counts no pulled ops, so these are from zero.
        let paused = await member.engine.sync()
        try #require(paused.outcome == .transferPaused && paused.opsSent == 0 && paused.opsPulled > 0)
        try #require(try await member.database.syncCheckpoint().generation == restored.generation)
        try #require(try await serverOps(raw).map(\.id) == restored.ops.map(\.id))
        let revoked = try await member.database.read { try SharedIntentLedger.intents(for: account, in: $0) }
        try #require(
            Set(revoked.map(\.opID)) == Set(approvals.map(\.opID)) && revoked.allSatisfy { $0.revokedAt != nil })
        let waiting = try await member.database.pendingOps(.command(edit), limit: nil)
        try #require(waiting.map(\.id) == [queued[0].id])
        try #require(try await member.database.task(shared)?.title == approved)
        // A task without access is purged. The private series must stay intact locally.
        try #require(try await member.database.task(lostTask) == nil)
        try #require(try await member.database.read { try $0.project(lostProject) } == nil)
        let warning = try #require(try await member.database.read { try RestoreAccessLoss.notice($0) })
        await member.repository.dismissRestoreAccessNotice(warning.id)
        try #require(try await member.database.read { try RestoreAccessLoss.notice($0) } == nil)
        var waitingSeries = saved
        waitingSeries.syncState = .notSynced
        try #require(try await member.database.task(recurringID) == waitingSeries)
        let offered = try #require(member.session.reviewableEdit)
        try #require(offered.proposal.isRevokedShared && offered.proposal.isTitle)
        try #require(offered.proposal.taskID == shared)

        try #require(try await member.transport.discardBlockedEdit(offered.id))
        try #require(member.session.reviewableEdit == nil)
        try #require(try await member.database.commandRecord(edit).outcome == .cancelled)
        try #require(try await member.database.task(shared)?.title == original.title)
        try #require(try await member.database.task(shared)?.notes == "Held shared note")
        let remaining = try await member.database.pendingOps(.command(noteEdit), limit: nil)
        try #require(remaining.map(\.id) == [queued[1].id])

        let again = await member.engine.sync()
        try #require(again.outcome == .transferPaused && again.opsSent == 0)
        let noteReview = try #require(member.session.reviewableEdit)
        try #require(noteReview.id != offered.id && noteReview.proposal.isRevokedShared && !noteReview.proposal.isTitle)
        try #require(noteReview.proposal.taskID == shared)
        let stale = try await member.transport.discardBlockedEdit(offered.id)
        try #require(!stale)
        try #require(try await member.transport.discardBlockedEdit(noteReview.id))
        try #require(try await member.database.task(shared)?.notes == original.notes)
        try #require(try await member.database.commandRecord(noteEdit).outcome == .cancelled)
        try #require(try await serverOps(raw).map(\.id) == restored.ops.map(\.id))
        try #require(try await member.database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        let replay = try await member.database.pendingOps(.all, limit: nil)
        try #require(replay.contains { $0.entity == .task(personal.id) && $0.field == "title" })
        let withheld = [fixture.sharedProject, fixture.sharedTask, fixture.tree, fixture.child]
        try #require(!replay.contains { withheld.contains($0.entity.id) })
        let excluded = [lostProject.rawValue, lostTask.rawValue]
        try #require(replay.contains { $0.entity == .task(recurringID) && $0.field == "recurrence" })
        try #require(!replay.contains { excluded.contains($0.entity.id) })

        let resumed = await member.engine.sync()
        try #require(resumed.outcome == .completed && resumed.opsSent == replay.count)
        try #require(resumed.opsAcknowledged == replay.count)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        try #require(member.session.currentStatus == .unlocked)
        // This replica never synced before the restore: it shows what the server now holds.
        try await fresh.transport.unlock(
            .recovery("QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"))
        let copied = await fresh.engine.sync()
        try #require(copied.outcome == .completed)
        try #require(try await fresh.database.syncCheckpoint().generation == restored.generation)
        let replica = try #require(try await fresh.database.task(personal.id))
        try #require(replica.title == personal.title && replica.notes == personal.notes)
        try #require(try await fresh.database.task(shared)?.title == original.title)
        try #require(try await fresh.database.task(recurringID) == saved)
        try #require(try await fresh.database.task(lostTask) == nil)
        try #require(try await fresh.database.read { try RestoreAccessLoss.notice($0) } == nil)

        // An ordinary edit goes through again.
        let next = "Edit after the restore " + UUID().uuidString
        let later = TaskChanges(title: .init(old: personal.title, new: next))
        try await member.repository.perform(.update(id: .generate(), taskID: personal.id, changes: later))
        let sent = await member.engine.sync()
        try #require(sent.outcome == .completed && sent.opsSent == 1)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        let received = await fresh.engine.sync()
        try #require(received.outcome == .completed)
        try #require(try await fresh.database.task(personal.id)?.title == next)

        let log = try await serverOps(raw)
        let text = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        let note = try #require(personal.notes)
        try #require(!log.contains { excluded.contains($0.entityId) })
        try #require(try await member.database.task(recurringID) == saved)
        for secret in [personal.title, note, next, approved, "Held shared note", recurring.title] {
            try #require(!text.contains(secret))
        }
        for (field, count) in [("title", 2), ("description", 1)] {
            let values = log.filter { $0.entityId == personal.id.rawValue && $0.field == field }.map(\.value)
            let sealed = values.filter { value in
                guard case .string(let envelope) = value else { return false }
                return envelope.hasPrefix("enc:v1:")
            }
            try #require(values.count == count && sealed.count == count)
        }
        try #require(try await serverOps(owner).map(\.id) == visible)
        try #require(try await owner.task(id: shared).title == original.title)

        // Simulate a preference already waiting when the second client enabled encryption.
        // Its old queue must not prevent a later encrypted pull or be reported as sent.
        let legacy = try await fresh.database.write { tx in
            try tx.enqueue(
                [LocalOp(entity: UserPreferences.entity, field: "future_preference", value: JSONCoding.encode("all"))],
                commandID: nil, now: Date())
        }
        try #require(legacy.count == 1)
        let latest = "Received during pause " + UUID().uuidString
        let update = TaskChanges(title: .init(old: next, new: latest))
        try await member.repository.perform(.update(id: .generate(), taskID: personal.id, changes: update))
        let uploaded = await member.engine.sync()
        try #require(uploaded.outcome == .completed && uploaded.opsAcknowledged == 1)
        let beforePause = try await serverOps(raw)
        let blocked = await fresh.engine.sync()
        try #require(blocked.outcome == .transferPaused && blocked.opsSent == 0 && blocked.opsPulled > 0)
        try #require(fresh.session.currentStatus == .transferPaused(.unsupportedWrite))
        try #require(try await fresh.database.task(personal.id)?.title == latest)
        let kept = try await fresh.database.pendingOps(.all, limit: nil)
        try #require(kept.map(\.id) == legacy.map(\.id) && kept.first?.value == legacy.first?.value)
        try #require(try await serverOps(raw).map(\.id) == beforePause.map(\.id))
        try #require(!String(decoding: try JSONEncoder().encode(beforePause), as: UTF8.self).contains(latest))

    }

    /// Each scheduling write and the following encrypted edit must reach a second client.
    private func checkSchedulingChanges(_ device: Device, peer: Device) async throws {
        let task = TaskItem(
            id: TaskID(UUID().uuidString.lowercased()), title: "Test edits " + UUID().uuidString, createdAt: Date())
        try await device.repository.perform(.create(id: .generate(), task: task))
        let created = await device.engine.sync()
        try #require(created.outcome == .completed)
        for step in 0..<7 {
            let current = try #require(try await device.database.task(task.id))
            switch step {
            case 0:
                let rule = try #require(RepeatRule.parse("every 2 weeks on friday"))
                let change = try #require(
                    Command.setRepeat(current, to: rule, today: CalendarDay(year: 2026, month: 12, day: 23)))
                try await device.repository.perform(change)
            case 1: try await device.repository.setKeepsOpenSubtasks(true)
            case 2: try await device.repository.setShowsOthersTasks(false)
            case 4:
                let entry = try #require(AppLinkEntry("obsidian:open"))
                try await device.repository.changeAppLinks(.allow(entry))
                try await device.repository.changeAppLinks(.stopAsking(entry))
            case 5, 6:
                let estimate = try #require(Command.setEstimate(current, to: step == 5 ? 90 : nil))
                try await device.repository.perform(estimate)
            default:
                try await device.repository.perform(.addLocationReminder(to: current, kind: .arrive, at: Date()))
            }
            let title = "After change " + UUID().uuidString
            let changes = TaskChanges(title: .init(old: current.title, new: title))
            try await device.repository.perform(.update(id: .generate(), taskID: task.id, changes: changes))
            let upload = await device.engine.sync()
            try #require(upload.outcome == .completed && upload.opsAcknowledged > 0)
            let pull = await peer.engine.sync()
            try #require(pull.outcome == .completed)
            let received = try #require(try await peer.database.task(task.id))
            try #require(received.title == title)
            let day = try #require(received.due?.date)
            try #require(day.isoWeekday == 5)
            try #require(received.serverFacts.recurrence == "every 2 weeks")
            try #require(received.estimateMinutes == (step == 5 ? 90 : nil))
            if step == 0 { try await checkOccurrence(of: task.id, device: device, peer: peer) }
            if step == 1 || step == 2 {
                let field = step == 1 ? "complete_subtasks" : "today_assignees"
                let register = try await peer.database.read {
                    try $0.fieldRegister(UserPreferences.entity, field: field)
                }
                try #require(register?.value == JSONCoding.encode(step == 1 ? "keep" : "mine"))
            }
            if step == 4 {
                let links = try await peer.repository.currentAppLinks()
                #expect(links.entries.map(\.scheme) == ["obsidian"])
                #expect(links.trusted.isEmpty)
            }
            if step == 3 {
                let reminders = try await peer.database.read { try $0.reminders(ofTask: task.id) }
                try #require(reminders.contains { $0.kind == .arrive })
            }
            try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
        }
        try await checkLinkRemoval(device, peer: peer)
    }

    /// A second device can withdraw a scheme while the confirmation sheet is on screen.
    /// When it returns it must ask again, even on the device that trusted it originally.
    @MainActor
    private func checkLinkRemoval(_ device: Device, peer: Device) async throws {
        let entry = try #require(AppLinkEntry("obsidian:open"))
        let link = try #require(AppLink("obsidian://open?vault=Example"))
        let model = AppLinksModel(repository: device.repository)
        let other = AppLinksModel(repository: peer.repository)
        try #require(await model.activate(link) == .open(link))
        guard case let .ask(question) = await other.activate(link) else {
            Issue.record("Trust must stay on the original device")
            return
        }
        try await peer.repository.changeAppLinks(.remove(entry))
        try #require(await peer.engine.sync().outcome == .completed)
        try #require(await device.engine.sync().outcome == .completed)
        try #require(await model.activate(link) == .refused)
        try #require(await other.confirm(question, stopsAsking: true) == .refused)
        try await peer.repository.changeAppLinks(.allow(entry))
        try #require(await peer.engine.sync().outcome == .completed)
        try #require(await device.engine.sync().outcome == .completed)
        for current in [model, other] {
            guard case .ask = await current.activate(link) else {
                Issue.record("An app added again needs a new confirmation")
                return
            }
        }
    }

    /// The encrypted server handles the date. Only an unlocked client can supply the
    /// record's title, sealed for the record rather than for the original task.
    private func checkOccurrence(of id: TaskID, device: Device, peer: Device) async throws {
        let series = try #require(try await device.database.task(id))
        let date = try #require(series.due?.date)
        let recordID = TaskID.occurrenceRecord(of: id, on: date)
        let next = date.adding(days: 14)
        let done = try await device.repository.perform(.complete(series, at: Date()))
        try await checkDate(next, id: id, device: device, peer: peer)
        let record = try #require(try await peer.database.task(recordID))
        #expect(record.completedAt != nil)
        #expect(record.title == series.title)
        _ = try await device.repository.undo(done)
        try await checkDate(date, id: id, device: device, peer: peer)

        let restored = try #require(try await device.database.task(id))
        let skip = try #require(OccurrenceAction.skip(restored, at: Date()))
        _ = try await device.repository.actOnOccurrence(skip)
        try await checkDate(next, id: id, device: device, peer: peer)
        _ = try await device.repository.undo(skip.id)
        try await checkDate(date, id: id, device: device, peer: peer)
    }

    private func checkDate(_ expected: CalendarDay, id: TaskID, device: Device, peer: Device) async throws {
        let upload = await device.engine.sync()
        try #require(upload.outcome == .completed)
        let pull = await peer.engine.sync()
        try #require(pull.outcome == .completed)
        try #require(try await device.database.task(id)?.due?.date == expected)
        try #require(try await peer.database.task(id)?.due?.date == expected)
        try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
    }

    /// Every page of the server's raw log, without a decrypting transport.
    private func serverOps(_ raw: OpenTodoClient) async throws -> [SyncOp] {
        let device = UUID().uuidString
        var cursor: Int64 = 0
        var ops: [SyncOp] = []
        while true {
            let page = try await raw.sync(SyncRequest(device: device, cursor: cursor, ops: []))
            ops += page.ops
            guard page.hasMore else { return ops }
            try #require(page.cursor > cursor)
            cursor = page.cursor
        }
    }

    /// Dayline must open what standard WebCrypto sealed in both formats, and the launcher
    /// opens Dayline's reply with WebCrypto again. Only ciphertext is written for that.
    private func checkBrowser(_ web: Web, raw: OpenTodoClient, member: Device, other: Device, file: URL) async throws {
        let task = TaskID(web.task)
        let sent = String(decoding: try JSONEncoder().encode(web.ops), as: UTF8.self)
        try #require(!sent.contains(web.title) && !sent.contains(web.notes))
        let formats = web.ops.compactMap { op -> String? in
            guard case .string(let value) = op.value, value.hasPrefix("enc:") else { return nil }
            return String(value.prefix(7))
        }
        try #require(formats.sorted() == ["enc:v1:", "enc:v2:"])
        let pushed = try await raw.sync(SyncRequest(device: web.device, cursor: 0, ops: web.ops))
        try #require(pushed.applied == web.ops.count && pushed.rejected.isEmpty)
        let pulled = await member.engine.sync()
        try #require(pulled.outcome == .completed)
        let opened = try #require(try await member.database.task(task))
        try #require(opened.title == web.title && opened.notes == web.notes && opened.projectID == nil)
        let changes = TaskChanges(title: .init(old: web.title, new: web.revisedTitle))
        try await member.repository.perform(.update(id: .generate(), taskID: task, changes: changes))
        let edited = await member.engine.sync()
        try #require(edited.outcome == .completed && edited.opsSent == 1)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        let served = try await serverOps(raw).filter { $0.entityId == web.task }
        let body = try JSONEncoder().encode(served)
        let text = String(decoding: body, as: UTF8.self)
        for secret in [web.title, web.notes, web.revisedTitle] { try #require(!text.contains(secret)) }
        let latest = try #require(served.filter { $0.field == "title" }.max { $0.ts < $1.ts })
        guard case .string(let envelope) = latest.value, envelope.hasPrefix("enc:v1:"), latest.device != web.device
        else {
            Issue.record("Dayline's revision of the browser task was not sealed")
            return
        }
        try body.write(to: file.appendingPathExtension("served"), options: .withoutOverwriting)
        let received = await other.engine.sync()
        try #require(received.outcome == .completed)
        let copy = try #require(try await other.database.task(task))
        try #require(copy.title == web.revisedTitle && copy.notes == web.notes)
    }

    @MainActor
    private func checkOfflineCopy(_ repository: LiveRepository, taskID: TaskID, text: String) async throws {
        let first = TaskLists(repository: repository).detailModel(taskID)
        let second = TaskLists(repository: repository).detailModel(taskID)
        let one = Task { await first.run() }
        let two = Task { await second.run() }
        defer {
            one.cancel()
            two.cancel()
        }
        try #require(await eventually { first.offlineNote?.text == text && second.offlineNote == first.offlineNote })
        let copy = try #require(first.offlineNote)
        try #require(first.unsavedNoteDraft == nil && first.noteConflict == nil)
        await first.discardOfflineNote(copy)
        try #require(await eventually { first.offlineNote == nil && second.offlineNote == nil })
        try #require(!first.discardOfflineNoteFailed)
    }

    /// The server stores an upload whose answer is lost. The retry must reuse the op IDs, so
    /// nothing is duplicated. Then an offline edit loses its title to a later remote edit,
    /// while independent changes survive. The web UI also writes the description when
    /// converting it to a document. In that case the earlier note loses on the same field.
    private func checkRetryAndConflict(
        _ device: Device, network: FlakyTransport, other: Device, fresh: Device, raw: OpenTodoClient, webUI: URL?
    ) async throws {
        try await device.transport.unlock(.passphrase("Dayline cafe\u{301} 🔏"))
        let initial = await device.engine.sync()
        try #require(initial.outcome == .completed)
        let id = TaskID(UUID().uuidString.lowercased())
        let title = "Interrupted private title " + UUID().uuidString
        let note = "Interrupted private note " + UUID().uuidString
        let task = TaskItem(id: id, title: title, notes: note, createdAt: Date())
        try await device.repository.perform(.create(id: .generate(), task: task))
        let queued = try await device.database.pendingOps(.sendable, limit: nil).map(\.id)
        try #require(!queued.isEmpty)
        network.set(.losingSyncReplies)
        let interrupted = await device.engine.sync()
        try #require(interrupted.outcome == .stopped(.offline) && network.lost == 1)
        try #require(try await device.database.pendingOps(.sendable, limit: nil).map(\.id) == queued)
        let stored = try await serverOps(raw).filter { $0.entityId == id.rawValue }
        try #require(Set(stored.map(\.field)).isSuperset(of: ["title", "description", "created_at"]))
        network.set(.online)
        let retried = await device.engine.sync()
        try #require(retried.outcome == .completed && retried.opsSent == queued.count)
        try #require(retried.opsAcknowledged == queued.count)
        try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
        let afterRetry = try await serverOps(raw).filter { $0.entityId == id.rawValue }
        try #require(Set(afterRetry.map(\.id)) == Set(stored.map(\.id)) && afterRetry.count == stored.count)
        let received = await other.engine.sync()
        try #require(received.outcome == .completed)
        try #require(try await other.database.task(id)?.title == title)

        network.set(.offline)
        let loser = "Offline private title " + UUID().uuidString
        let offlineNote = "Offline private note " + UUID().uuidString
        let offlineChanges = TaskChanges(
            title: .init(old: title, new: loser), notes: .init(old: note, new: offlineNote),
            priority: .init(old: 4, new: 2))
        try await device.repository.perform(.update(id: .generate(), taskID: id, changes: offlineChanges))
        let offline = await device.engine.sync()
        try #require(offline.outcome == .stopped(.offline) && network.refused > 0)
        let edits = try await device.database.pendingOps(.sendable, limit: nil)
        try #require(edits.count == 3)
        // Keep the remote edit strictly later on the hybrid clock.
        try await Task.sleep(for: .milliseconds(50))
        let winner = "Remote winning title " + UUID().uuidString
        if let webUI {
            // Only synthetic task data crosses this barrier. Keep the device offline until
            // the browser has seen the original note and received its upload response.
            let edit = ["title": title, "note": note, "winner": winner, "offlineNote": offlineNote, "id": id.rawValue]
            try JSONEncoder().encode(edit).write(to: webUI.appendingPathExtension("edit"), options: .atomic)
            let deadline = ContinuousClock.now.advanced(by: .seconds(90))
            while !FileManager.default.fileExists(atPath: webUI.appendingPathExtension("edited").path) {
                try #require(ContinuousClock.now < deadline, "The web app did not finish its edit")
                try await Task.sleep(for: .milliseconds(100))
            }
        } else {
            let remoteChanges = TaskChanges(title: .init(old: title, new: winner))
            try await other.repository.perform(.update(id: .generate(), taskID: id, changes: remoteChanges))
            let remote = await other.engine.sync()
            try #require(remote.outcome == .completed && remote.opsSent == 1)
        }
        network.set(.online)
        let merged = await device.engine.sync()
        try #require(merged.outcome == .completed && merged.opsSent == 3)
        try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
        try #require(device.session.currentStatus == .unlocked && device.session.reviewableEdit == nil)
        let local = try #require(try await device.database.task(id))
        let expectedNote = webUI == nil ? offlineNote : note
        try #require(local.title == winner && local.notes == expectedNote && local.priority == 2)
        try #require(local.serverFacts.hasNoteDocument == (webUI != nil))
        let back = await other.engine.sync()
        try #require(back.outcome == .completed)
        let mirrored = try #require(try await other.database.task(id))
        try #require(mirrored.title == winner && mirrored.notes == expectedNote && mirrored.priority == 2)
        // A replica with no history shows what the server itself kept.
        try await fresh.transport.unlock(
            .recovery("QCAY-FA4E-QWDI-PCEJ-RKFY-ZDMO-R6IJ-DEUT-SSKZ-NF4Y-TGNJ-XHE5-T2PQ-QLMG"))
        let copied = await fresh.engine.sync()
        try #require(copied.outcome == .completed)
        let replica = try #require(try await fresh.database.task(id))
        try #require(replica.title == winner && replica.notes == expectedNote && replica.priority == 2)
        let saved = try await device.database.read { try $0.recoveredNote(for: id) }
        try #require(saved?.text == (webUI == nil ? nil : offlineNote))
        try #require(try await fresh.database.read { try $0.recoveredNote(for: id) } == nil)
        if let saved {
            try await checkOfflineCopy(device.repository, taskID: id, text: saved.text)
            try #require(try await device.database.read { try $0.recoveredNote(for: id) } == nil)
            try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
            try #require(try await device.database.task(id)?.notes == expectedNote)
        }
        let log = try await serverOps(raw).filter { $0.entityId == id.rawValue }
        try #require(Set(log.map(\.id)).count == log.count)
        try #require(log.filter { $0.field == "title" }.count == 3)
        let descriptions = log.filter { $0.field == "description" }
        try #require(descriptions.count == (webUI == nil ? 2 : 3))
        if let webUI {
            let edit = try #require(edits.first { $0.field == "description" })
            let offlineOp = try #require(descriptions.first { $0.id == edit.id.rawValue })
            let document = try #require(log.first { $0.field == "notes_doc" })
            try #require(document.ts > offlineOp.ts)
            try #require(descriptions.contains { $0.ts == document.ts && $0.device == document.device })
            // The launcher independently opens the original sealed operation
            // from the server log and compares it with the offline text.
            try JSONEncoder().encode([offlineOp]).write(to: webUI.appendingPathExtension("offline"))
        }
        let text = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        for secret in [title, note, loser, offlineNote, winner] { try #require(!text.contains(secret)) }
        for op in log where ["title", "description", "notes_doc"].contains(op.field) {
            guard case .string(let value) = op.value, value.hasPrefix("enc:v1:") else {
                Issue.record("A retried or conflicting edit reached the server unsealed")
                return
            }
        }
    }

    private func checkOversizedEdit(_ first: Device, _ second: Device, task: TaskID, note: String) async throws {
        let huge = String(repeating: "abcde", count: 11_000)
        let longer = TaskChanges(notes: .init(old: note, new: huge))
        let blocked = try await first.repository.perform(.update(id: .generate(), taskID: task, changes: longer))
        let paused = await first.engine.sync()
        try #require(paused.opsSent == 0)
        try #require(first.session.currentStatus == .transferPaused(.valueTooLarge))
        try #require(try await first.database.pendingOps(.command(blocked), limit: nil).count == 1)
        let short = note + " corrected"
        let shorter = TaskChanges(notes: .init(old: huge, new: short))
        try await first.repository.perform(.update(id: .generate(), taskID: task, changes: shorter))
        let retried = await first.engine.sync()
        try #require(retried.outcome == .completed && retried.opsSent == 1)
        try #require(try await first.database.commandRecord(blocked).outcome == .cancelled)
        try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
        let received = await second.engine.sync()
        try #require(received.outcome == .completed)
        try #require(try await second.database.task(task)?.notes == short)
        try await checkDiscard(first, second, task: task, note: short, huge: huge)
    }

    private func checkDiscard(_ first: Device, _ second: Device, task: TaskID, note: String, huge: String) async throws
    {
        let changes = TaskChanges(notes: .init(old: note, new: huge))
        let edit = try await first.repository.perform(.update(id: .generate(), taskID: task, changes: changes))
        let pause = await first.engine.sync()
        try #require(pause.opsSent == 0 && pause.outcome == .transferPaused)
        let stale = try #require(first.session.reviewableEdit)
        try #require(stale.proposal.taskID == task && !stale.proposal.isTitle)
        let retry = await first.engine.sync()
        try #require(retry.opsSent == 0 && retry.outcome == .transferPaused)
        let offered = try #require(first.session.reviewableEdit)
        try #require(offered.id != stale.id)
        let cursor = try await first.database.syncCheckpoint()
        let staleApplied = try await first.transport.discardBlockedEdit(stale.id)
        try #require(!staleApplied)
        try #require(try await first.database.task(task)?.notes == huge)
        try #require(try await first.transport.discardBlockedEdit(offered.id))
        try #require(first.session.reviewableEdit == nil)
        try #require(try await first.database.syncCheckpoint() == cursor)
        try #require(try await first.database.commandRecord(edit).outcome == .cancelled)
        try #require(try await first.database.task(task)?.notes == note)
        await #expect(throws: CommandError.alreadyUndone(edit)) {
            _ = try await first.repository.undo(edit)
        }
        try #require(try await first.database.pendingOps(.all, limit: nil).isEmpty)
        let resumed = await first.engine.sync()
        try #require(resumed.outcome == .completed && resumed.opsSent == 0)
        try #require(first.session.currentStatus == .unlocked)
        let other = await second.engine.sync()
        try #require(other.outcome == .completed)
        try #require(try await second.database.task(task)?.notes == note)
    }

    private func checkSharedUndo(_ fixture: ConfirmFixture, owner: OpenTodoClient, member: Device) async throws {
        let task = TaskItem(
            id: fixture.undoTask, title: "Temporary", notes: "Temporary note",
            projectID: ProjectID(fixture.destination), createdAt: Date())
        let creation = try await member.repository.perform(.create(id: .generate(), task: task))
        let uploaded = await member.engine.sync()
        try #require(uploaded.outcome == .completed)
        try #require(try await owner.task(id: task.id).notes == task.notes)
        let device = UUID().uuidString
        let before = try await owner.sync(SyncRequest(device: device, cursor: 0, ops: []))
        try #require(!before.hasMore)
        var cursor = before.cursor
        var command = creation
        for restoring in [false, true, false, true] {
            command = try await member.repository.undo(command)
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.opsSent == 1)
            let after = try await owner.sync(SyncRequest(device: device, cursor: cursor, ops: []))
            let changes = after.ops.filter { $0.entityId == task.id.rawValue }
            try #require(!after.hasMore && changes.count == 1)
            try #require(changes[0].field == "deleted_at" && (changes[0].value == .null) == restoring)
            if restoring { try #require(try await owner.task(id: task.id).notes == task.notes) }
            cursor = after.cursor
        }
        let current = try #require(try await member.database.task(task.id))
        let rule = try RepeatRule(parsing: "every day")
        let change = try #require(Command.setRepeat(current, to: rule, today: ConfirmFixture.day))
        let edit = try await member.repository.perform(change)
        try #require(await member.engine.sync().outcome == .completed)
        // The REST task model omits recurrence. Check the actual registers received by the owner.
        let daily = try await owner.sync(SyncRequest(device: device, cursor: cursor, ops: []))
        let added = daily.ops.filter { $0.entityId == task.id.rawValue }
        try #require(!daily.hasMore && added.count == 2)
        try #require(added.contains { $0.field == "recurrence" && $0.value == .string("every day") })
        try #require(try await owner.task(id: task.id).due?.date == ConfirmFixture.day)
        _ = try await member.repository.undo(edit)
        try #require(await member.engine.sync().outcome == .completed)
        let restored = try await owner.sync(SyncRequest(device: device, cursor: daily.cursor, ops: []))
        let cleared = restored.ops.filter { $0.entityId == task.id.rawValue }
        try #require(!restored.hasMore && cleared.count == 2)
        try #require(cleared.contains { $0.field == "recurrence" && $0.value == .null })
        try #require(try await owner.task(id: task.id).due == nil)
        // A direct deletion and a restore from Trash use different approvals from undoing creation.
        cursor = restored.cursor
        let unscheduled = try #require(try await member.database.task(task.id))
        for restoring in [false, true] {
            if restoring {
                try await member.repository.restore(.task(task.id))
            } else {
                try await member.repository.perform(.delete(unscheduled))
            }
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.opsSent == 1)
            let page = try await owner.sync(SyncRequest(device: device, cursor: cursor, ops: []))
            let changes = page.ops.filter { $0.entityId == task.id.rawValue }
            try #require(!page.hasMore && changes.count == 1)
            try #require(changes[0].field == "deleted_at" && (changes[0].value == .null) == restoring)
            cursor = page.cursor
        }
        try #require(try await owner.task(id: task.id).notes == task.notes)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        try await checkSharedOccurrence(task.id, owner: owner, member: member)
    }

    /// Skip first so the same date can be completed after undo. A regular skip makes no record.
    private func checkSharedOccurrence(_ id: TaskID, owner: OpenTodoClient, member: Device) async throws {
        let day = ConfirmFixture.day
        let unscheduled = try #require(try await member.database.task(id))
        let rule = try RepeatRule(parsing: "every day")
        let change = try #require(Command.setRepeat(unscheduled, to: rule, today: day))
        try await member.repository.perform(change)
        try #require(await member.engine.sync().outcome == .completed)
        for completing in [false, true] {
            let series = try #require(try await member.database.task(id))
            let command: CommandID
            if completing {
                command = try await member.repository.perform(.complete(series, at: Date()))
            } else {
                let skip = try #require(OccurrenceAction.skip(series, at: Date()))
                command = try await member.repository.actOnOccurrence(skip)
            }
            try #require(await member.engine.sync().outcome == .completed)
            try #require(try await owner.task(id: id).due?.date == day.adding(days: 1))
            if completing {
                let record = try await owner.task(id: .occurrenceRecord(of: id, on: day))
                try #require(record.projectID == series.projectID)
                try #require(record.completedAt != nil)
                try #require(record.title == series.title && record.notes == series.notes)
            }
            _ = try await member.repository.undo(command)
            try #require(await member.engine.sync().outcome == .completed)
            try #require(try await owner.task(id: id).due?.date == day)
            try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        }
    }

    private func checkPrivateMove(
        _ fixture: ConfirmFixture, owner: OpenTodoClient, member: Device, second: Device, rawClient: OpenTodoClient
    ) async throws {
        let task = TaskItem(
            id: fixture.createdTask, title: "New task", notes: "Shared note",
            projectID: ProjectID(fixture.destination), createdAt: Date())
        try await member.repository.perform(.create(id: .generate(), task: task))
        let created = await member.engine.sync()
        try #require(created.outcome == .completed)
        try #require(try await owner.task(id: task.id).notes == task.notes)
        let changes = TaskChanges(title: .init(old: task.title, new: "Updated task"), priority: .init(old: 4, new: 2))
        try await member.repository.perform(.update(id: .generate(), taskID: task.id, changes: changes))
        let updated = await member.engine.sync()
        try #require(updated.outcome == .completed)
        let visible = try await owner.task(id: task.id)
        try #require(visible.title == "Updated task" && visible.priority == 2)
        let completion = try await member.repository.perform(.complete(visible, at: Date()))
        let completed = await member.engine.sync()
        try #require(completed.outcome == .completed)
        try #require(try await owner.task(id: task.id).completedAt != nil)
        _ = try await member.repository.undo(completion)
        let reopened = await member.engine.sync()
        try #require(reopened.outcome == .completed)
        try #require(try await owner.task(id: task.id).completedAt == nil)
        let move = try await member.repository.perform(
            .move(id: .generate(), taskID: task.id, from: task.placement, to: TaskPlacement()))
        let copy = try #require(await member.repository.replacement(of: task.id))
        let moved = await member.engine.sync()
        try #require(moved.outcome == .completed)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        let shared = try await owner.sync(SyncRequest(device: UUID().uuidString, cursor: 0, ops: []))
        try #require(!shared.hasMore && !shared.ops.contains { $0.entityId == copy.rawValue })
        try #require(
            shared.ops.contains {
                $0.entityId == task.id.rawValue && $0.field == "deleted_at" && $0.value != .null
            })
        let received = await second.engine.sync()
        try #require(received.outcome == .completed)
        let local = try #require(try await second.database.task(copy))
        try #require(local.projectID == nil && local.title == "Updated task" && local.notes == task.notes)
        let personal = try await rawClient.sync(SyncRequest(device: UUID().uuidString, cursor: 0, ops: []))
        for field in ["title", "description"] {
            let op = try #require(personal.ops.first { $0.entityId == copy.rawValue && $0.field == field })
            guard case .string(let value) = op.value, value.hasPrefix("enc:v1:") else {
                Issue.record("Private copy was not sealed")
                return
            }
        }
        let restored = try await member.repository.undo(move)
        let restoring = await member.engine.sync()
        try #require(restoring.outcome == .completed && restoring.opsSent == 2)
        let after = try await owner.sync(SyncRequest(device: UUID().uuidString, cursor: shared.cursor, ops: []))
        try #require(!after.hasMore && !after.ops.contains { $0.entityId == copy.rawValue })
        let visibleChanges = after.ops.filter { $0.entityId == task.id.rawValue }
        try #require(visibleChanges.count == 1 && visibleChanges[0].field == "deleted_at")
        try #require(visibleChanges[0].value == .null)
        try #require(try await owner.task(id: task.id).notes == task.notes)
        try #require(try await member.database.task(copy)?.isDeleted == true)
        _ = try await member.repository.undo(restored)
        let repeated = await member.engine.sync()
        try #require(repeated.outcome == .completed)
        let nextCopy = try #require(await member.repository.replacement(of: task.id))
        try #require(nextCopy != copy)
        let again = try await owner.sync(SyncRequest(device: UUID().uuidString, cursor: after.cursor, ops: []))
        try #require(!again.ops.contains { $0.entityId == nextCopy.rawValue || $0.entityId == copy.rawValue })
        try #require(
            again.ops.contains { $0.entityId == task.id.rawValue && $0.field == "deleted_at" && $0.value != .null })
    }

    /// Go through the same repository as the editor, including confirmation and recording.
    /// Revoke access while the next change is queued. Only the first edit may reach the owner.
    private func checkTree(_ fixture: Fixture, owner: OpenTodoClient, member: Device, second: Device) async throws {
        let root = try #require(try await member.database.task(TaskID(fixture.tree)))
        let child = try #require(try await member.database.task(TaskID(fixture.child)))
        try #require(child.parentID == root.id)
        let move = try await member.repository.perform(
            .move(id: .generate(), taskID: root.id, from: root.placement, to: TaskPlacement()))
        let copy = try #require(await member.repository.replacement(of: root.id))
        let moved = await member.engine.sync()
        try #require(moved.outcome == .completed)
        let pulled = await second.engine.sync()
        try #require(pulled.outcome == .completed)
        let copies = try await second.database.subtasksSnapshot(of: copy)
        try #require(copies.count == 1 && copies[0].title == child.title)
        let privateIDs = [copy.rawValue, copies[0].id.rawValue]
        let originals = [fixture.tree, fixture.child]
        let device = UUID().uuidString
        let before = try await owner.sync(SyncRequest(device: device, cursor: 0, ops: []))
        try #require(!before.hasMore && !before.ops.contains { privateIDs.contains($0.entityId) })
        for id in originals {
            try #require(before.ops.contains { $0.entityId == id && $0.field == "deleted_at" && $0.value != .null })
        }
        _ = try await member.repository.undo(move)
        let restored = await member.engine.sync()
        try #require(restored.outcome == .completed && restored.opsSent == 4)
        let after = try await owner.sync(SyncRequest(device: device, cursor: before.cursor, ops: []))
        try #require(!after.hasMore && !after.ops.contains { privateIDs.contains($0.entityId) })
        for id in originals {
            let changes = after.ops.filter { $0.entityId == id }
            try #require(changes.count == 1 && changes[0].field == "deleted_at" && changes[0].value == .null)
        }
        try #require(try await owner.task(id: child.id).parentID == root.id)
        for id in privateIDs { try #require(try await member.database.task(TaskID(id))?.isDeleted == true) }
    }

    /// The member who changes sections, and the two clients that must see each change: the
    /// project's owner, an ordinary account, and the member's other encrypted device.
    private struct SectionRun {
        typealias Item = SharedDisclosureRequest.SectionChange.Item
        typealias Kind = SharedDisclosureRequest.SectionChange.Kind

        let questions: SectionQuestions
        let project: ProjectID
        let task: TaskItem
        let ownerID: String
        let owner: OpenTodoClient
        let member: Device
        let second: Device
        let reader = UUID().uuidString
        var cursor: Int64 = 0

        /// Announces one change of a section. `writes` gets the time the change is planned at.
        func expect(
            _ kind: Kind, _ section: SectionID, title: String, order: [Item] = [], tasks: [Item] = [],
            writes: @escaping @Sendable (Int64) -> [FieldWrite]
        ) {
            let change = SharedDisclosureRequest.SectionChange(
                kind: kind, sectionID: section, order: order, tasks: tasks)
            announce(.changeSection(change), title: title, task: TaskID(""), count: tasks.count, writes: writes)
        }

        /// Announces a new section, after the one at `last` or as the first of the project.
        func expectCreation(of section: SectionID, name: String, after last: Double?) {
            let id = section.rawValue
            let project = project.rawValue
            expect(.create, section, title: name) { time in
                let position = last.map { $0 + 1_000 } ?? Double(time)
                return [
                    FieldWrite(.section, id, "name", .string(name), previous: nil),
                    FieldWrite(.section, id, "project_id", .string(project), previous: nil),
                    FieldWrite(.section, id, "position", .number(position), previous: nil),
                    FieldWrite(.section, id, "created_at", .milliseconds(time), previous: nil),
                    FieldWrite(.section, id, "deleted_at", .null, previous: nil),
                ]
            }
        }

        /// Announces that the task leaves `from` for `to`, both sections of its project or none.
        func expectMove(from: Item?, to: Item?) {
            var before = task
            before.sectionID = from.map { SectionID($0.id) }
            var after = task
            after.sectionID = to.map { SectionID($0.id) }
            let writes = [TaskField.projectID, .sectionID, .parentID].map { field in
                FieldWrite(
                    .task, task.id.rawValue, field.rawValue, .json(field.value(of: after)),
                    previous: .json(field.value(of: before)))
            }
            let place = SharedDisclosureRequest.Placement(
                isReorder: false, sectionID: after.sectionID, section: to?.name)
            announce(.placeTask(place), title: task.title, task: task.id, count: 1) { _ in writes }
        }

        private func announce(
            _ operation: SharedDisclosureRequest.Operation, title: String, task: TaskID, count: Int,
            writes: @escaping @Sendable (Int64) -> [FieldWrite]
        ) {
            questions.announce(
                SectionQuestions.Change(
                    operation: operation, title: title, task: task, count: count,
                    account: member.session.intentAccount, owner: ownerID, writes: writes))
        }

        /// Sends the one change that was just approved as `command`. The owner must receive each
        /// approved value once, readable, and nothing else from this member.
        @discardableResult
        mutating func deliver(
            _ command: CommandID, sections: [Item], section: Item?
        ) async throws -> SharedDisclosureRequest {
            let answers = questions.take()
            try #require(answers.declined == 0 && answers.approved.map(\.commandID) == [command])
            let request = answers.approved[0]
            let approved = try request.contentRevision.map { write in
                let value = try JSONDecoder().decode(JSONValue.self, from: LocalStructure.value(write.value))
                return Self.content(write.entity.rawValue, write.id, write.field, value)
            }
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.refused.isEmpty)
            try #require(sent.opsSent == approved.count && sent.opsAcknowledged == approved.count)
            let changes = try await ownerChanges()
            try #require(changes.count == approved.count && Set(changes) == Set(approved))
            try await checkClients(sections, section: section)
            return request
        }

        /// Checks that nothing left the device, and that nobody was asked since the last answers.
        mutating func expectNothingSent(sections: [Item], section: Item?) async throws {
            let answers = questions.take()
            try #require(answers.approved.isEmpty && answers.declined == 0)
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.opsSent == 0)
            let changes = try await ownerChanges()
            try #require(changes.isEmpty)
            try await checkClients(sections, section: section)
        }

        /// What this member wrote that reached the owner since the last call, from the server's log.
        mutating func ownerChanges() async throws -> [SyncOp] {
            var next = cursor
            var ops: [SyncOp] = []
            var hasMore = true
            while hasMore {
                let page = try await owner.sync(SyncRequest(device: reader, cursor: next, ops: []))
                try #require(!page.hasMore || page.cursor > next)
                ops += page.ops
                next = page.cursor
                hasMore = page.hasMore
            }
            cursor = next
            let author = member.session.intentAccount.user
            return ops.filter { $0.actor == author }
                .map { Self.content($0.entity, $0.entityId, $0.field, $0.value) }
        }

        /// The sections in their order and the task's place, as the server answers the owner and as
        /// both encrypted devices store them. Nothing waits, and no approval is left.
        func checkClients(_ sections: [Item], section: Item?) async throws {
            let place = section.map { SectionID($0.id) }
            let served = try await owner.sectionList().items
                .filter { $0.projectID == project.rawValue && $0.deletedAt == nil }
            let listed = Self.ordered(served.map { (id: $0.id, name: $0.name ?? "", position: $0.position ?? 0) })
            try #require(listed == sections)
            let shown = try await owner.task(id: task.id)
            try #require(shown.sectionID == place && shown.projectID == project && shown.title == task.title)

            let pulled = await second.engine.sync()
            try #require(pulled.outcome == .completed && pulled.opsSent == 0)
            for device in [member, second] {
                let all = try await device.database.read { try $0.allSections() }
                let live = all.filter { $0.projectID == project && $0.deletedAt == nil }
                let stored = Self.ordered(live.map { (id: $0.id.rawValue, name: $0.name, position: $0.position) })
                try #require(stored == sections)
                let local = try #require(try await device.database.task(task.id))
                try #require(local.sectionID == place && local.projectID == project && local.title == task.title)
                try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
            }
            try #require(try await member.database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        }

        private static func ordered(_ rows: [(id: String, name: String, position: Double)]) -> [Item] {
            rows.sorted { ($0.position, $0.id) < ($1.position, $1.id) }.map { Item(id: $0.id, name: $0.name) }
        }

        /// An op without its ID, clock, device, author and place in the log.
        private static func content(_ entity: String, _ id: String, _ field: String, _ value: JSONValue) -> SyncOp {
            SyncOp(id: "", entity: entity, entityId: id, field: field, value: value, ts: 0, device: "")
        }
    }

    /// Creates, renames, reorders, deletes and restores sections of the shared project, and moves
    /// the owner's task into a section and out of it. Each change is approved on its own and
    /// checked on all three clients before the next one. Leaves the project without sections.
    private func checkSections(
        _ fixture: Fixture, questions: SectionQuestions, owner: OpenTodoClient, member: Device, second: Device
    ) async throws {
        typealias Item = SectionRun.Item
        let project = ProjectID(fixture.sharedProject)
        let repository = member.repository
        try #require(await member.engine.sync().outcome == .completed)
        let task = try #require(try await member.database.task(TaskID(fixture.sharedTask)))
        let ownerID = try #require(try await owner.me().user?.id)
        var run = SectionRun(
            questions: questions, project: project, task: task, ownerID: ownerID, owner: owner, member: member,
            second: second)
        _ = try await run.ownerChanges()
        try await run.checkClients([], section: nil)

        let kitchenID = SectionID.generate()
        let hallID = SectionID.generate()
        let kitchen = Item(id: kitchenID.rawValue, name: "Kitchen")
        let scullery = Item(id: kitchenID.rawValue, name: "Scullery")
        let hall = Item(id: hallID.rawValue, name: "Hall")
        run.expectCreation(of: kitchenID, name: "Kitchen", after: nil)
        let first = try await repository.perform(
            StructureCommand(.createSection(kitchenID, projectID: project, name: "Kitchen")))
        try await run.deliver(first, sections: [kitchen], section: nil)

        let row = try #require(try await member.database.read { try $0.section(kitchenID) })
        let top = row.position
        run.expectCreation(of: hallID, name: "Hall", after: top)
        let creation = try await repository.perform(
            StructureCommand(.createSection(hallID, projectID: project, name: "Hall")))
        try await run.deliver(creation, sections: [kitchen, hall], section: nil)

        run.expect(.rename(from: "Kitchen"), kitchenID, title: "Scullery") { _ in
            [FieldWrite(.section, kitchenID.rawValue, "name", .string("Scullery"), previous: .string("Kitchen"))]
        }
        let rename = try await repository.perform(StructureCommand(.renameSection(kitchenID, name: "Scullery")))
        try await run.deliver(rename, sections: [scullery, hall], section: nil)

        run.expect(.reorder, hallID, title: "Hall", order: [hall, scullery]) { _ in
            [FieldWrite(.section, hallID.rawValue, "position", .number(top - 1_000), previous: .number(top + 1_000))]
        }
        let reorder = try await repository.perform(StructureCommand(.moveSection(hallID, .up)))
        let sections = [hall, scullery]
        try await run.deliver(reorder, sections: sections, section: nil)

        // Into the section, out of it, and back in by undoing the last move.
        let inside = TaskPlacement(projectID: project, sectionID: kitchenID)
        let outside = TaskPlacement(projectID: project)
        run.expectMove(from: nil, to: scullery)
        let entering = try await repository.perform(
            .move(id: .generate(), taskID: task.id, from: outside, to: inside))
        try await run.deliver(entering, sections: sections, section: scullery)
        run.expectMove(from: scullery, to: nil)
        let leaving = try await repository.perform(
            .move(id: .generate(), taskID: task.id, from: inside, to: outside))
        try await run.deliver(leaving, sections: sections, section: nil)
        run.expectMove(from: nil, to: scullery)
        let returning = try await repository.undo(leaving)
        try await run.deliver(returning, sections: sections, section: scullery)

        // The deletion takes the open task out. Its undo and redo each need an approval of their own.
        let content = [Item(id: task.id.rawValue, name: task.title)]
        let filed = FieldValue.string(kitchenID.rawValue)
        run.expect(.delete, kitchenID, title: "Scullery", tasks: content) { time in
            [
                FieldWrite(.section, kitchenID.rawValue, "deleted_at", .milliseconds(time), previous: .null),
                FieldWrite(.task, task.id.rawValue, "section_id", .null, previous: filed),
            ]
        }
        let deletion = try await repository.perform(StructureCommand(.deleteSection(kitchenID)))
        let deleted = try await run.deliver(deletion, sections: [hall], section: nil)
        let deletedAt = try #require(deleted.contentRevision.first { $0.field == "deleted_at" }).value
        run.expect(.restore, kitchenID, title: "Scullery", tasks: content) { _ in
            [
                FieldWrite(.task, task.id.rawValue, "section_id", filed, previous: .null),
                FieldWrite(.section, kitchenID.rawValue, "deleted_at", .null, previous: deletedAt),
            ]
        }
        let restoration = try await repository.undo(deletion)
        try await run.deliver(restoration, sections: sections, section: scullery)
        run.expect(.delete, kitchenID, title: "Scullery", tasks: content) { _ in
            [
                FieldWrite(.section, kitchenID.rawValue, "deleted_at", deletedAt, previous: .null),
                FieldWrite(.task, task.id.rawValue, "section_id", .null, previous: filed),
            ]
        }
        let redo = try await repository.undo(restoration)
        try await run.deliver(redo, sections: [hall], section: nil)

        // An approved rename that is taken back before it is sent never reaches anyone.
        run.expect(.rename(from: "Hall"), hallID, title: "Attic") { _ in
            [FieldWrite(.section, hallID.rawValue, "name", .string("Attic"), previous: .string("Hall"))]
        }
        let unsent = try await repository.perform(StructureCommand(.renameSection(hallID, name: "Attic")))
        var answers = questions.take()
        try #require(answers.declined == 0 && answers.approved.map(\.commandID) == [unsent])
        _ = try await repository.undo(unsent)
        try await run.expectNothingSent(sections: [hall], section: nil)

        // That approval does not cover the same rename again, nor any other change.
        await #expect(throws: SharedDisclosureError.declined) {
            _ = try await repository.perform(StructureCommand(.renameSection(hallID, name: "Attic")))
        }
        await #expect(throws: SharedDisclosureError.declined) {
            _ = try await repository.perform(
                .move(
                    id: .generate(), taskID: task.id, from: outside,
                    to: TaskPlacement(projectID: project, sectionID: hallID)))
        }
        answers = questions.take()
        try #require(answers.approved.isEmpty && answers.declined == 2)
        try await run.expectNothingSent(sections: [hall], section: nil)

        // Undoing a creation that was sent deletes the section for everybody.
        run.expect(.delete, hallID, title: "Hall") { time in
            [FieldWrite(.section, hallID.rawValue, "deleted_at", .milliseconds(time), previous: .null)]
        }
        let removal = try await repository.undo(creation)
        try await run.deliver(removal, sections: [], section: nil)
    }

    /// One move and its Undo share the same view of the owner's log.
    private struct MoveRun {
        typealias Shared = SharedDisclosureRequest.SharedProject

        let suite: EncryptedLoopbackTests
        let user: String
        let owner: OpenTodoClient
        let member: Device
        let second: Device
        let questions: MoveQuestions
        let source: Shared
        let originals: [TaskID]
        let move: Command
        var seen: Set<String>

        /// What this member wrote that reached the owner since the last call, by task and field.
        mutating func ownerChanges() async throws -> [String: [String: JSONValue]] {
            let log = try await suite.serverOps(owner)
            let new = log.filter { !seen.contains($0.id) && $0.actor == user }
            seen = Set(log.map(\.id))
            var changes: [String: [String: JSONValue]] = [:]
            for op in new {
                let earlier = changes[op.entityId, default: [:]].updateValue(op.value, forKey: op.field)
                try #require(op.entity == "task" && earlier == nil)
            }
            return changes
        }

        /// The question about `tasks`, the root first, going from one project to the other.
        func question(
            _ tasks: [TaskItem], from: Shared, to: Shared, writes: @escaping @Sendable ([FieldWrite]) -> Bool
        ) -> MoveQuestions.Question {
            let account = member.session.intentAccount
            let request = SharedDisclosureRequest(
                operation: .moveTaskBetweenSharedProjects(from: from), accountID: account.accountID,
                server: account.server, user: account.user, commandID: .generate(), taskID: tasks[0].id,
                sourceProjectID: from.projectID, destinationProjectID: to.projectID, ownerID: to.ownerID,
                title: tasks[0].title, taskCount: tasks.count, destinationName: to.name, contentRevision: [],
                contents: tasks.map { SharedDisclosureRequest.Contents($0) })
            return MoveQuestions.Question(request: request, writes: writes)
        }

        /// The question about the move was asked once, and nothing was written or sent.
        mutating func expectNothingMoved() async throws {
            let asked = questions.take()
            try #require(asked.unexpected == 0 && asked.answered.map(\.commandID) == [move.id])
            try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.opsSent == 0)
            let changes = try await ownerChanges()
            try #require(changes.isEmpty)
            let copy = await member.repository.replacement(of: originals[0])
            try #require(copy == nil)
            try await suite.checkMovedTask(
                originals, in: source.projectID, deleted: [], owner: owner, member: member, second: second)
        }

        /// The deletions of `leaving` wait here, and everybody else still has both trees.
        func expectBothTrees(_ staying: [TaskID], leaving: [TaskID], after command: CommandID) async throws {
            let waiting = try await member.database.pendingOps(.all, limit: nil)
            try #require(waiting.count == leaving.count)
            try #require(Set(waiting.map(\.entity)) == Set(leaving.map { EntityRef.task($0) }))
            for op in waiting {
                let value = try JSONDecoder().decode(JSONValue.self, from: op.value)
                try #require(op.field == "deleted_at" && value != .null && op.commandID != command)
            }
            let pulled = await second.engine.sync()
            try #require(pulled.outcome == .completed && pulled.opsSent == 0)
            let received = try await suite.storedTasks(staying + leaving, on: second)
            try #require(received.count == staying.count + leaving.count)
            try #require(received.allSatisfy { !$0.isDeleted })
            for id in staying + leaving {
                let shown = try await owner.task(id: id)
                try #require(!shown.isDeleted)
            }
        }

        /// Sends the waiting deletions of `tasks`. One run pulls first and then sends them. The
        /// owner receives them and nothing else.
        mutating func sendDeletions(of tasks: [TaskID]) async throws {
            let sent = await member.engine.sync()
            try #require(sent.outcome == .completed && sent.refused.isEmpty && sent.exchanges > 1)
            try #require(sent.opsSent == tasks.count && sent.opsAcknowledged == tasks.count)
            let changes = try await ownerChanges()
            try #require(Set(changes.keys) == Set(tasks.map(\.rawValue)))
            for change in changes.values {
                let deletedAt = try #require(change["deleted_at"])
                try #require(change.count == 1 && deletedAt != .null)
            }
        }
    }

    /// Moves the owner's task with its subtask to the second shared project and back. A declined
    /// question and a move cancelled while it is asked copy nothing. After that the owner must have
    /// every copy before an original is deleted, and every original again before a copy is. The
    /// member's other encrypted client must see the same. Ends the sharing of the second project,
    /// so that the later checks start with a single one, as before.
    private func checkMoveBetweenProjects(
        _ fixture: Fixture, questions: MoveQuestions, owner: OpenTodoClient, member: Device, second: Device
    ) async throws {
        typealias Shared = SharedDisclosureRequest.SharedProject
        let repository = member.repository
        let ownerID = try #require(try await owner.me().user?.id)
        let targetID = ProjectID(try #require(fixture.moveProject))
        let source = Shared(
            projectID: ProjectID(fixture.sharedProject), ownerID: ownerID, name: "Synthetic shared project")
        let target = Shared(projectID: targetID, ownerID: ownerID, name: "Synthetic second project")
        let originals = [TaskID(try #require(fixture.moveTask)), TaskID(try #require(fixture.moveChild))]
        try #require(await member.engine.sync().outcome == .completed)
        try await checkMovedTask(
            originals, in: source.projectID, deleted: [], owner: owner, member: member, second: second)
        let before = try await storedTasks(originals, on: member)
        let move = try #require(Command.move(before[0], toProject: target.projectID))

        var run = MoveRun(
            suite: self, user: fixture.user, owner: owner, member: member, second: second, questions: questions,
            source: source, originals: originals, move: move, seen: Set(try await serverOps(owner).map(\.id)))

        // The question shows a new copy of each task and the deletion of each original.
        let moving = originals.map(\.rawValue)
        let there = run.question(before, from: source, to: target) { writes in
            let copied = Set(writes.filter { $0.previous == nil }.map(\.id))
            let deletions = writes.filter { $0.previous != nil }
            guard writes.allSatisfy({ $0.entity == .task }), copied.count == moving.count,
                copied.isDisjoint(with: moving), deletions.map(\.id) == moving
            else { return false }
            return deletions.allSatisfy { $0.field == "deleted_at" && $0.previous == .null && $0.value != .null }
        }
        questions.announce(there, answer: .no)
        await #expect(throws: SharedDisclosureError.declined) {
            _ = try await repository.perform(move)
        }
        try await run.expectNothingMoved()

        // Cancelled while the question is open. A yes that comes after that counts for nothing.
        questions.announce(there, answer: .yesOnceCancelled)
        let cancelled = Task { try await repository.perform(move) }
        let wasAsked = await eventually { questions.isOpen }
        cancelled.cancel()
        try #require(wasAsked)
        await #expect(throws: CancellationError.self) {
            _ = try await cancelled.value
        }
        try await run.expectNothingMoved()

        // The same command again, now confirmed. The copies arrive first and as they were approved.
        questions.announce(there, answer: .yes)
        try await repository.perform(move)
        var asked = questions.take()
        try #require(asked.unexpected == 0 && asked.answered.map(\.commandID) == [move.id])
        let root = try #require(await repository.replacement(of: originals[0]))
        let child = try #require(await repository.replacement(of: originals[1]))
        let copies = [root, child]
        try #require(Set(copies + originals).count == 4)
        let approved = asked.answered[0].contentRevision
        let planned = StructurePlanner.taskCopies(in: approved)
        var copyOf: [String: String] = [:]
        for (original, copy) in zip(originals, copies) {
            let id = try #require(planned[original.rawValue])
            copyOf[id] = copy.rawValue
        }
        var expected: [String: [String: JSONValue]] = [:]
        for write in approved where write.previous == nil {
            let copy = try #require(copyOf[write.id])
            var value = try JSONDecoder().decode(JSONValue.self, from: LocalStructure.value(write.value))
            if write.field == "parent_id", case .string(let parent) = value {
                value = .string(try #require(copyOf[parent]))
            }
            expected[copy, default: [:]][write.field] = value
        }
        let uploaded = try await run.ownerChanges()
        let parent = try #require(uploaded[root.rawValue])
        let subtask = try #require(uploaded[child.rawValue])
        // The moved task is placed by the time of the move, which the question can't know.
        let position: JSONValue = try #require(parent["position"])
        try #require(position != .null)
        expected[root.rawValue]?["position"] = position
        try #require(uploaded == expected)
        try #require(parent["title"] == .string("Moved parent"))
        try #require(parent["description"] == .string("Moved shared note"))
        try #require(subtask["title"] == .string("Moved child"))
        try #require(subtask["parent_id"] == .string(root.rawValue))
        for copy in [parent, subtask] {
            try #require(copy["project_id"] == .string(target.projectID.rawValue))
        }
        try await run.expectBothTrees(copies, leaving: originals, after: move.id)
        try await run.sendDeletions(of: originals)
        try await checkMovedTask(
            copies, in: target.projectID, deleted: originals, owner: owner, member: member, second: second)

        // The undo asks again. The originals come back before the copies go.
        let trashed = try await storedTasks(originals, on: member)
        let restores = trashed.map { task in
            FieldWrite(
                .task, task.id.rawValue, "deleted_at", .null, previous: .json(TaskField.deletedAt.value(of: task)))
        }
        let back = run.question(trashed, from: target, to: source) { $0 == restores }
        questions.announce(back, answer: .yes)
        let undone = try await repository.undo(move.id)
        asked = questions.take()
        try #require(asked.unexpected == 0 && asked.answered.map(\.commandID) == [undone])
        let restored = try await run.ownerChanges()
        try #require(Set(restored.keys) == Set(moving))
        try #require(restored.values.allSatisfy { $0 == ["deleted_at": .null] })
        try await run.expectBothTrees(originals, leaving: copies, after: undone)
        try await run.sendDeletions(of: copies)
        try await checkMovedTask(
            originals, in: source.projectID, deleted: copies, owner: owner, member: member, second: second)
        let contents = before.map { SharedDisclosureRequest.Contents($0) }
        for device in [member, second] {
            let after = try await storedTasks(originals, on: device)
            try #require(after.map { SharedDisclosureRequest.Contents($0) } == contents)
        }

        let path = "/api/v1/projects/\(target.projectID.rawValue)/members/\(fixture.user)"
        try await owner.send(Endpoint(method: .delete, path: path, expectsJSON: false, decode: { _ in }))
        for device in [member, second] {
            let removed = await device.engine.sync()
            try #require(removed.outcome == .completed && removed.opsSent == 0)
            try #require(try await device.database.read { try $0.project(targetID) } == nil)
            try #require(try await storedTasks(copies, on: device).isEmpty)
            try #require(try await storedTasks(originals, on: device).count == originals.count)
        }
    }

    /// The task and its subtask `live` are in `project` and `deleted` are in the Trash, on both
    /// encrypted clients. The owner reads the live ones. Nothing waits, and no approval is left.
    private func checkMovedTask(
        _ live: [TaskID], in project: ProjectID, deleted: [TaskID], owner: OpenTodoClient, member: Device,
        second: Device
    ) async throws {
        let pulled = await second.engine.sync()
        try #require(pulled.outcome == .completed && pulled.opsSent == 0)
        for device in [member, second] {
            let tasks = try await storedTasks(live, on: device)
            try #require(tasks.map(\.id) == live && tasks.map(\.title) == ["Moved parent", "Moved child"])
            try #require(tasks[0].notes == "Moved shared note" && tasks[1].parentID == live[0])
            try #require(tasks.allSatisfy { !$0.isDeleted && $0.projectID == project })
            let trashed = try await storedTasks(deleted, on: device)
            try #require(trashed.map(\.id) == deleted && trashed.allSatisfy(\.isDeleted))
            try #require(try await device.database.pendingOps(.all, limit: nil).isEmpty)
        }
        let shown = try await owner.task(id: live[0])
        try #require(shown.title == "Moved parent" && shown.notes == "Moved shared note")
        try #require(!shown.isDeleted && shown.projectID == project)
        let subtask = try await owner.task(id: live[1])
        try #require(subtask.title == "Moved child" && subtask.parentID == live[0])
        try #require(!subtask.isDeleted && subtask.projectID == project)
        try #require(try await member.database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    /// The tasks as the repository reads them, deleted ones included. Unknown ones are left out.
    private func storedTasks(_ ids: [TaskID], on device: Device) async throws -> [TaskItem] {
        try await device.database.read { tx in
            try ids.compactMap { try WriteSafety.current($0, in: tx) }
        }
    }

    private func checkSharing(
        _ fixture: Fixture, owner: OpenTodoClient, member: Device, shared: String, offline: String
    ) async throws {
        let task = TaskID(fixture.sharedTask)
        let project = fixture.sharedProject
        func queue(_ title: String) async throws -> CommandID {
            let previous = try #require(try await member.database.task(task))
            let changes = TaskChanges(title: .init(old: previous.title, new: title))
            return try await member.repository.perform(.update(id: .generate(), taskID: task, changes: changes))
        }
        _ = try await queue(shared)
        let sent = await member.engine.sync()
        try #require(sent.outcome == .completed && sent.opsSent == 1)
        let visible = try await owner.task(id: task)
        try #require(visible.title == shared)

        let edit = try await queue(offline)
        var firstReview: UUID?
        let path = "/api/v1/projects/\(project)/members/\(fixture.user)"
        // Losing write access revokes the approval for this specific offline change.
        // Reinstatement must pull the role back in without ever uploading the edit.
        for role in ["viewer", "editor"] {
            try await owner.send(
                Endpoint(method: .patch, path: path, body: try JSONEncoder().encode(["role": role]), decode: { _ in }))
            let paused = await member.engine.sync()
            try #require(paused.opsSent == 0 && paused.outcome == .transferPaused)
            let current = try await member.database.read { tx in
                try TeamDirectory.read(tx).first { $0.projectID.rawValue == project }?.role
            }
            try #require(current == ProjectRole(role))
            let account = member.session.intentAccount
            let records = try await member.database.read { try SharedIntentLedger.intents(for: account, in: $0) }
            try #require(records.count == 1 && records.first?.revokedAt != nil)
            try #require(try await owner.task(id: task).title == shared)
            let offered = try #require(member.session.reviewableEdit)
            try #require(offered.proposal.isRevokedShared && offered.proposal.isTitle)
            try #require(offered.proposal.taskID == task)
            if let firstReview {
                try #require(firstReview != offered.id)
                let stale = try await member.transport.discardBlockedEdit(firstReview)
                try #require(!stale)
                try #require(try await member.database.task(task)?.title == offline)
                try await discardRevokedTitle(member, edit: edit, review: offered.id, task: task, shared: shared)
            } else {
                firstReview = offered.id
            }
        }
        try #require(try await owner.task(id: task).title == shared)

        // Removing the member must still purge a second pending edit and its review.
        _ = try await queue(offline)
        try await owner.send(
            Endpoint(method: .patch, path: path, body: try JSONEncoder().encode(["role": "viewer"]), decode: { _ in }))
        let denied = await member.engine.sync()
        try #require(denied.opsSent == 0 && denied.outcome == .transferPaused)
        let beforeRemoval = try #require(member.session.reviewableEdit)
        try await owner.send(
            Endpoint(
                method: .delete, path: path,
                expectsJSON: false, decode: { _ in }))
        let revoked = await member.engine.sync()
        try #require(revoked.opsSent == 0)
        try #require(member.session.reviewableEdit == nil)
        let obsolete = try await member.transport.discardBlockedEdit(beforeRemoval.id)
        try #require(!obsolete)
        let unchanged = try await owner.task(id: task)
        try #require(unchanged.title == shared)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        try #require(try await member.database.read { try PurgedUnsentChanges.count($0) } == 1)
        try #require(try await member.database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
    }

    private func discardRevokedTitle(
        _ member: Device, edit: CommandID, review: UUID, task: TaskID, shared: String
    ) async throws {
        let checkpoint = try await member.database.syncCheckpoint()
        try #require(try await member.transport.discardBlockedEdit(review))
        try #require(member.session.reviewableEdit == nil)
        try #require(try await member.database.syncCheckpoint() == checkpoint)
        try #require(try await member.database.task(task)?.title == shared)
        try #require(try await member.database.commandRecord(edit).outcome == .cancelled)
        try #require(try await member.database.pendingOps(.all, limit: nil).isEmpty)
        try #require(try await member.database.read { try $0.syncMetadata(SharedIntentLedger.key) } == nil)
        // A later edit can even put the same text back. Once SQLite has forgotten the
        // cancellation, the old undo must still be inert for this account's session.
        let restored = try #require(try await member.database.task(task))
        try await member.database.write { tx in
            try tx.cancelIfEmpty(Set((0..<1_000).map { _ in CommandID.generate() }))
            var updated = restored
            updated.title = "Another edit"
            try tx.upsertTask(updated)
        }
        try #require(try await member.database.commandRecord(edit).outcome == nil)
        await #expect(throws: CommandError.alreadyUndone(edit)) {
            _ = try await member.repository.undo(edit)
        }
        try #require(try await member.database.task(task)?.title == "Another edit")
        try await member.database.write { try $0.upsertTask(restored) }
        let resumed = await member.engine.sync()
        try #require(resumed.outcome == .completed && resumed.opsSent == 0)
        try #require(member.session.currentStatus == .unlocked)
    }
}
#endif
