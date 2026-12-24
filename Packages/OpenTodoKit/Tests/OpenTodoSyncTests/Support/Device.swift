import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Synchronization

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A clock the test moves by hand; sleeping returns at once unless a ``ManualSleeper``
/// is used. It has a wall clock and a monotonic clock: time that passes moves both, a
/// user or a time server that sets the device's clock moves only the wall clock.
final class TestClock: Sendable {
    private struct Time {
        var date: Date
        var elapsed: Duration
    }

    private let time: Mutex<Time>
    /// Where the monotonic clock starts.
    private let origin = ContinuousClock.now

    init(_ date: Date = Fixtures.referenceDate) {
        self.time = Mutex(Time(date: date, elapsed: .zero))
    }

    var now: Date { time.withLock { $0.date } }
    var monotonicNow: ContinuousClock.Instant { origin.advanced(by: time.withLock { $0.elapsed }) }

    /// Time passes: both clocks move. Time never runs backwards, so a negative value only
    /// sets the wall clock back, as ``adjustWallClock(by:)`` does.
    func advance(by seconds: TimeInterval) {
        time.withLock { time in
            time.date = time.date.addingTimeInterval(seconds)
            time.elapsed += .seconds(max(0, seconds))
        }
    }

    /// The user or a time server sets the device's clock: the monotonic clock stays.
    func adjustWallClock(by seconds: TimeInterval) {
        time.withLock { $0.date = $0.date.addingTimeInterval(seconds) }
    }

    var engineClock: SyncEngineClock {
        engineClock(sleep: { _ in })
    }

    /// Both clocks of this one, sleeping with `sleep` (a ``ManualSleeper``'s).
    func engineClock(sleep: @escaping @Sendable (TimeInterval) async throws -> Void) -> SyncEngineClock {
        SyncEngineClock(now: { self.now }, monotonicNow: { self.monotonicNow }, sleep: sleep)
    }
}

/// One installation: a store whose writes can be made to fail at a ``WriteStep`` (a
/// crash inside a transaction: nothing of it is kept), its clock, and its engine.
final class Device: Sendable {
    let deviceID: String
    let store: any LocalStore
    let clock: TestClock
    private let box: FaultBox

    init(_ deviceID: String, clock: TestClock = TestClock()) {
        self.deviceID = deviceID
        self.clock = clock
        let box = FaultBox()
        self.store = InMemoryLocalStore(deviceID: deviceID, faultInjector: { step in try box.check(step) })
        self.box = box
    }

    /// The same with the app's SQLite store (GRDB, in memory): like the app's, a write that a
    /// cancelled task starts is rolled back there. The store picks its own device ID.
    init(sqlite deviceID: String, clock: TestClock = TestClock()) throws {
        self.deviceID = deviceID
        self.clock = clock
        let box = FaultBox()
        self.store = try SQLiteLocalStore.inMemory(faultInjector: { step in try box.check(step) })
        self.box = box
    }

    /// The next transaction that reaches `step` fails there (and is rolled back).
    func crash(at step: WriteStep?) {
        box.arm(step)
    }

    /// A new engine on this device's store, as after a restart; `versionCheck` reads the
    /// server's version (issue #31), `nil` never; `ownership` proves the account's own projects
    /// after a restore (issue #81), `nil` never.
    func engine(
        _ transport: any SyncTransport, versionCheck: (any ServerVersionCheck)? = nil,
        ownership: (any ProjectOwnershipSource)? = nil,
        configuration: SyncEngineConfiguration = .tests, clock: SyncEngineClock? = nil
    ) -> SyncEngine {
        SyncEngine(
            store: store, transport: transport, versionCheck: versionCheck, ownership: ownership,
            clock: clock ?? self.clock.engineClock, configuration: configuration)
    }

    // MARK: Local edits, as the repository makes them

    /// Creates a task: a row and one op per modelled field (the planning fields only when
    /// set, as the repository does). Returns the number of ops.
    @discardableResult
    func createTask(_ id: String, title: String, projectID: String? = nil) async throws -> Int {
        let now = clock.now
        var draft = TaskItem(id: TaskID(id), title: title, createdAt: now)
        draft.projectID = projectID.map { ProjectID($0) }
        draft.position = Double(JSONCoding.milliseconds(now))
        let task = draft
        let ops = TaskField.allCases.filter { $0.isWritten(creating: task) }.map { field in
            LocalOp(entity: .task(task.id), field: field.rawValue, value: field.value(of: task))
        }
        _ = try await store.write { tx in
            try tx.applyLocalChange(LocalChange(commandID: .generate(), tasks: [task], ops: ops, now: now))
        }
        return ops.count
    }

    /// Writes one field of a task (row and op), as an edit on this device.
    func edit(_ id: String, _ field: TaskField, _ value: Data) async throws {
        let now = clock.now
        _ = try await store.write { tx in
            var task = try tx.task(TaskID(id)) ?? TaskItem(id: TaskID(id), title: "", createdAt: now)
            try field.apply(value, to: &task)
            try tx.applyLocalChange(
                LocalChange(
                    commandID: .generate(), tasks: [task],
                    ops: [LocalOp(entity: .task(TaskID(id)), field: field.rawValue, value: value)], now: now))
        }
    }

    /// Writes any field of any entity as an op (rows untouched).
    func op(_ entity: EntityRef, _ field: String, _ value: Data) async throws {
        let now = clock.now
        _ = try await store.write { tx in
            try tx.applyLocalChange(
                LocalChange(
                    commandID: .generate(), ops: [LocalOp(entity: entity, field: field, value: value)], now: now))
        }
    }

    /// Every task row, as its stored field values (sync state ignored), by ID.
    func taskValues() async throws -> [String: [String: Data]] {
        let ids = try await store.write { tx in
            try tx.fieldRegisters().filter { $0.entity.kind == .task }.map(\.entity.id)
        }
        var result: [String: [String: Data]] = [:]
        for id in Set(ids) {
            guard let task = try await store.task(TaskID(id)) else { continue }
            result[id] = Dictionary(uniqueKeysWithValues: TaskField.allCases.map { ($0.rawValue, $0.value(of: task)) })
        }
        return result
    }

    /// The task rows of every task this store has a row for.
    func tasks() async throws -> [TaskItem] {
        try await store.write { tx in
            let ids = Set(try tx.fieldRegisters().map(\.entity).filter { $0.kind == .task }.map(\.id))
                .union(try tx.pendingOps(.all, limit: nil).map(\.entity).filter { $0.kind == .task }.map(\.id))
            return try ids.sorted().compactMap { try tx.task(TaskID($0)) }
        }
    }

    /// The project row, tombstoned or not.
    func project(_ id: String) async throws -> Project? {
        try await store.write { tx in try tx.project(ProjectID(id)) }
    }

    /// Registers as `entity/id/field → value`.
    func registerValues() async throws -> [String: Data] {
        var result: [String: Data] = [:]
        for register in try await store.fieldRegisters() {
            result["\(register.entity.kind.rawValue)/\(register.entity.id)/\(register.field)"] = register.value
        }
        return result
    }
}

/// The armed crash point of a ``Device``'s store.
final class FaultBox: Sendable {
    private let step = Mutex<WriteStep?>(nil)

    func arm(_ step: WriteStep?) {
        self.step.withLock { $0 = step }
    }

    func check(_ reached: WriteStep) throws {
        let fire = step.withLock { armed -> Bool in
            guard armed == reached else { return false }
            armed = nil
            return true
        }
        if fire { throw SimulatedCrash() }
    }
}

struct SimulatedCrash: Error {}

extension SyncEngineConfiguration {
    /// No automatic runs, no jitter: tests drive every run.
    static var tests: SyncEngineConfiguration {
        SyncEngineConfiguration(
            automaticSync: false, jitter: { 0.5 }, timeZone: { TimeZone(identifier: "Europe/Berlin")! })
    }
}

/// The server's registers as `entity/id/field → value JSON`, comparable with
/// ``Device/registerValues()``.
func serverRegisterValues(_ server: FakeSyncServer) -> [String: Data] {
    var result: [String: Data] = [:]
    for (key, register) in server.registers {
        result["\(key.entity)/\(key.entityId)/\(key.field)"] = JSONCoding.encode(register.value)
    }
    return result
}

/// A deterministic random source (SplitMix64), so property tests replay from a seed.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &+ 0x9E37_79B9_7F4A_7C15
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
