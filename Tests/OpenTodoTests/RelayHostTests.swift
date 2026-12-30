#if os(iOS)
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import Testing
import UIKit
@testable import OpenTodo

@Suite("Dayline push delivery and selection of the account")
struct RelayHostTests {
    private func context(
        relay: String? = "https://push.dayline-todo.app", environment: String? = "production",
        server: String = "https://todo.example.com", id: String = "a", user: String? = "person",
        status: AccountStatus = .active
    ) throws -> RelayContext? {
        let account = StoredAccount(
            id: AccountID(rawValue: id),
            account: SignedInAccount(
                server: try ServerAddress(parsing: server), connectionMode: .tunnelOnly, userID: user),
            status: status, signedInAt: Date(timeIntervalSince1970: 0))
        return RelayContext(account: account, relay: relay, environment: environment)
    }

    @Test("Only configured builds and direct, identified HTTPS accounts can start enrollment")
    func configuration() throws {
        #expect(try context(relay: nil) == nil)
        #expect(try context(relay: "") == nil)
        #expect(try context(relay: "https://push.dayline-todo.app/") == nil)
        #expect(try context(relay: "https://push.dayline-todo.app.example.com") == nil)
        #expect(try context(environment: "") == nil)
        #expect(try context(environment: "sandbox") == nil)
        #expect(try context(user: nil) == nil)
        #expect(try context(server: "https://todo.example.com/subpath") == nil)
        #expect(try context(status: .tokenRejected) == nil)
        #expect(try context(status: .accessExpired) == nil)
    }

    @Test("Every owner field matters, including the exact device used by sync")
    func ownership() throws {
        let base = try #require(try context())
        let owner = base.owner(deviceID: "opentodo-apple:abc")
        #expect(owner.deviceID == "opentodo-apple:abc")
        #expect(owner.relay == "https://push.dayline-todo.app")
        #expect(owner != base.owner(deviceID: "abc"))
        for other in try [
            context(environment: "development"), context(server: "https://two.example.com"),
            context(id: "b"), context(user: "other"),
        ] {
            let alternative = try #require(other)
            #expect(owner != alternative.owner(deviceID: owner.deviceID))
        }
    }

    @Test("Only a matching enrollment survives waiting for the launch-time unlock")
    func unlock() throws {
        let account = try #require(try context())
        let owner = account.owner(deviceID: "device")
        #expect(account.waitsForUnlock(.locked, saved: owner))
        #expect(account.waitsForUnlock(.waiting, saved: owner))
        #expect(!account.waitsForUnlock(.withheld, saved: owner))
        #expect(!account.waitsForUnlock(.contentFree, saved: owner))
        let other = try #require(try context(user: "elsewhere"))
        #expect(!other.waitsForUnlock(.locked, saved: owner))
        #expect(!other.waitsForUnlock(.waiting, saved: owner))
    }

    @Test("The two version 1 wakes have different effects, with no route from remote data")
    func payload() {
        let refresh = ["content-available": 1]
        let due: [String: Any] = [
            "alert": ["title-loc-key": "PUSH_DUE_TITLE", "loc-key": "PUSH_DUE_BODY"],
            "sound": "default", "mutable-content": 1, "category": "opentodo.reminder",
        ]
        #expect(RelayWake(["v": 1, "aps": refresh]) == .refresh)
        #expect(RelayWake(["v": 1, "aps": due]) == .due)
        #expect(RelayWake(["v": 2, "aps": refresh]) == nil)
        #expect(RelayWake(["v": true, "aps": refresh]) == nil)
        #expect(RelayWake(["v": 1, "aps": ["content-available": true]]) == nil)
        #expect(RelayWake(["v": 1, "aps": ["alert": "arbitrary"]]) == nil)
        #expect(RelayWake(["v": 1, "aps": ["alert": "arbitrary", "content-available": 1]]) == nil)
        #expect(RelayWake(["v": 1, "aps": ["category": "opentodo.reminder"]]) == nil)
    }

    @Test("A late wake completion cannot complete a second time")
    @MainActor
    func deadline() async {
        let done = await RelayRefresh.run { .newData }
        #expect(done == .newData)
        let late = await RelayRefresh.run(limit: .milliseconds(5)) {
            try? await Task.sleep(for: .seconds(30))
            return .newData
        }
        #expect(late == .failed)
        await Task.yield()
    }

    @Test("The latest schedule replaces an older failed PUT even after a restore")
    @MainActor
    func latestSchedule() async {
        let id = AccountID(rawValue: "A")
        let old = ReminderCoverage(account: id, state: .scheduled, cursor: 9, untilMilliseconds: 10_000)
        let new = ReminderCoverage(account: id, state: .scheduled, cursor: 7, untilMilliseconds: 500)
        var attempts: [ReminderCoverage] = []
        var delays: [Duration] = []
        var replace: (() -> Void)?
        let schedule = RelaySchedule(
            send: { report in
                attempts.append(report)
                if attempts.count == 1 { throw RelayClientError.network(.networkConnectionLost) }
            },
            failed: { _ in },
            pause: { duration in
                delays.append(duration)
                replace?()
            })
        replace = { [weak schedule] in schedule?.submit(new) }
        schedule.submit(old)
        await schedule.waitUntilIdle()
        schedule.retry()
        await schedule.waitUntilIdle()
        #expect(attempts == [old, new])
        #expect(delays == [.seconds(2)])
    }

    @Test("Retries stop after three waits and the unsent schedule survives until foreground")
    @MainActor
    func retrySchedule() async {
        let value = ReminderCoverage(account: AccountID(rawValue: "A"), state: .unavailable)
        var attempts = 0
        var delays: [Duration] = []
        let schedule = RelaySchedule(
            send: { _ in
                attempts += 1
                if attempts < 5 { throw RelayClientError.http(503) }
            },
            failed: { _ in }, pause: { delays.append($0) })
        schedule.submit(value)
        await schedule.waitUntilIdle()
        #expect(attempts == 4)
        #expect(delays == [.seconds(2), .seconds(10), .seconds(60)])
        schedule.retry()
        await schedule.waitUntilIdle()
        #expect(attempts == 5)
    }

    @Test("An ended session or an opt-out cannot retry an earlier account's report")
    @MainActor
    func stopped() async {
        let value = ReminderCoverage(account: AccountID(rawValue: "A"), state: .unavailable)
        var attempts = 0
        let schedule = RelaySchedule(
            send: { _ in
                attempts += 1
                throw RelayClientError.sessionRequired
            },
            failed: { _ in }, pause: { _ in Issue.record("Retried an expired session") })
        schedule.submit(value)
        await schedule.waitUntilIdle()
        schedule.stop()
        schedule.submit(value)
        schedule.retry()
        await schedule.waitUntilIdle()
        #expect(attempts == 1)
    }
}
#endif
