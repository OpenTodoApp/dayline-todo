import Foundation
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoAPI

@Suite("Ordinary accounts and remote encryption changes")
struct OrdinaryAccountTests {
    private let ordinary = #"{"user":{"id":"a"},"encryption":{"enabled":false}}"#
    private let encrypted = #"{"user":{"id":"a"},"encryption":{"enabled":true}}"#

    @Test("Never send private data with an enabled, unknown or mismatched profile")
    func blocked() async throws {
        for profile in [
            encrypted, #"{"user":{"id":"a"}}"#, #"{"user":{"id":"a"},"encryption":{"enabled":0}}"#,
            #"{"user":{"id":"b"},"encryption":{"enabled":false}}"#, #"{"encryption":{"enabled":false}}"#,
        ] {
            let wire = StubTransport(always: Reply.json(200, profile))
            let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
            let sync = SyncRequest(device: "test", cursor: 9, ops: [])
            #expect(await caught { _ = try await client.sync(sync) } != nil)
            for endpoint in [
                Endpoint(method: .get, path: "/api/v1/maps/search", query: [.init("q", "private")]) {
                    _ in true
                },
                Endpoint(method: .post, path: "/api/v1/quick-add/parse", body: Data("private".utf8)) { _ in true },
            ] {
                #expect(await caught { _ = try await client.send(endpoint) } != nil)
            }
            #expect(wire.requests.count == 3)
            #expect(wire.requests.allSatisfy { $0.url.path.hasSuffix("/me") && $0.body == nil && $0.url.query == nil })
        }
    }

    @Test("Check again before a retry when encryption was enabled in the meantime")
    func retry() async throws {
        let wire = StubTransport([
            Reply.json(200, ordinary), Reply.json(503, "{}"), Reply.json(200, encrypted),
        ])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
        let sync = SyncRequest(device: "test", cursor: 1, ops: [])
        #expect(await caught { _ = try await client.sync(sync) } as? AppError == .expired)
        #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "sync", "me"])
        #expect(Set(wire.requests.compactMap { $0.headers["Authorization"] }).count == 1)
    }

    @Test("Ordinary queries go through after a positive profile check")
    func ordinarySearch() async throws {
        let wire = StubTransport([Reply.json(200, ordinary), Reply.json(200, "{}")])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
        let probe = Endpoint(method: .get, path: "/api/v1/maps/search", query: [.init("q", "park")]) {
            _ in true
        }
        let result = try await client.send(probe)
        #expect(result)
        #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "search"])
    }

    // MARK: - What the checks report (OrdinaryAccountCheck)

    private let search = Endpoint(method: .get, path: "/api/v1/maps/search", query: [.init("q", "park")]) { _ in true }

    @Test("An explicit false is reported with its server and user, without a request of its own")
    func confirms() async throws {
        for expected in ["a", nil] as [String?] {
            let wire = StubTransport([Reply.json(200, ordinary), Reply.json(200, "{}")])
            let check = OrdinaryAccountCheck()
            let client = makeClient(wire).requiringOrdinaryAccount(userID: expected, reportingTo: check)
            #expect(check.confirmed == nil)
            _ = try await client.send(search)
            #expect(check.confirmed == OrdinaryProfile(server: testServer, userID: "a"))
            #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "search"])
        }
    }

    @Test("An unknown, malformed or anonymous profile and a failed check confirm nothing and take an earlier one back")
    func takesBack() async throws {
        let answers: [StubTransport.Handler] = [
            Reply.json(200, #"{"user":{"id":"a"}}"#),
            Reply.json(200, #"{"user":{"id":"a"},"encryption":{"enabled":0}}"#),
            Reply.json(200, #"{"user":{"id":"a"},"encryption":null}"#),
            Reply.json(200, #"{"encryption":{"enabled":false}}"#),
            Reply.json(200, #"{"user":{"id":""},"encryption":{"enabled":false}}"#),
            Reply.openTodoError(401, "unauthorized"), Reply.openTodoError(503, "busy"),
            Reply.fail(.notConnectedToInternet),
        ]
        for answer in answers {
            let wire = StubTransport([
                answer, Reply.json(200, ordinary), Reply.json(200, "{}"), answer,
                Reply.json(200, ordinary), Reply.json(200, "{}"),
            ])
            let check = OrdinaryAccountCheck()
            let client = makeClient(wire).requiringOrdinaryAccount(userID: "a", reportingTo: check)
            #expect(await caught { _ = try await client.send(search) } != nil)
            #expect(check.confirmed == nil)
            _ = try await client.send(search)
            #expect(check.confirmed != nil)
            #expect(await caught { _ = try await client.send(search) } != nil)
            #expect(check.confirmed == nil)
            _ = try await client.send(search)
            #expect(check.confirmed != nil, "Nothing was contradicted: the next answer counts")
        }
    }

    @Test("A later ordinary answer cannot authorize a private request on the refused sign-in")
    func contradicted() async throws {
        for answer in [
            encrypted, #"{"user":{"id":"b"},"encryption":{"enabled":false}}"#,
            #"{"encryption":{"enabled":true}}"#, #"{"user":{"id":"b"}}"#,
        ] {
            let wire = StubTransport([
                Reply.json(200, ordinary), Reply.json(200, "{}"), Reply.json(200, answer),
                Reply.json(200, ordinary), Reply.json(200, ordinary), Reply.json(200, "{}"),
            ])
            let check = OrdinaryAccountCheck()
            let client = makeClient(wire).requiringOrdinaryAccount(userID: "a", reportingTo: check)
            _ = try await client.send(search)
            #expect(check.confirmed != nil)
            #expect(await caught { _ = try await client.send(search) } as? AppError == .expired)
            #expect(check.confirmed == nil)
            #expect(await caught { _ = try await client.send(search) } as? AppError == .expired)
            #expect(check.confirmed == nil)
            #expect(wire.requests.map { $0.url.lastPathComponent } == ["me", "search", "me", "me"])

            check.reset()
            _ = try await client.send(search)
            #expect(check.confirmed?.userID == "a")
        }
    }

    @Test("Encryption is told apart from every other refusal, once, whichever request asked (issue #128)")
    func reportsEncryption() async throws {
        let answers: [(String, Bool)] = [
            (encrypted, true), (#"{"encryption":{"enabled":true}}"#, true),
            // Another user's, and what does not say it.
            (#"{"user":{"id":"b"},"encryption":{"enabled":true}}"#, false),
            (#"{"user":{"id":"b"},"encryption":{"enabled":false}}"#, false), (ordinary, false),
            (#"{"user":{"id":"a"}}"#, false), (#"{"user":{"id":"a"},"encryption":null}"#, false),
            (#"{"user":{"id":"a"},"encryption":{"enabled":1}}"#, false),
            (#"{"user":{"id":"a"},"encryption":{"enabled":"true"}}"#, false),
        ]
        for (answer, isReport) in answers {
            let wire = StubTransport([Reply.json(200, answer), Reply.json(200, "{}")])
            let check = OrdinaryAccountCheck()
            let calls = Mutex(0)
            check.onEncryptionReport { [weak check] reported in
                #expect(reported === check)
                calls.withLock { $0 += 1 }
            }
            let client = makeClient(wire).requiringOrdinaryAccount(userID: "a", reportingTo: check)
            _ = await caught { _ = try await client.send(search) }
            #expect(calls.withLock { $0 } == (isReport ? 1 : 0), "\(answer)")
            #expect(check.takeReportedEncryption() == isReport, "\(answer)")
            #expect(!check.takeReportedEncryption(), "Only once")
        }
    }

    @Test("A report from before a new sign-in says nothing about it")
    func staleReport() throws {
        let check = OrdinaryAccountCheck()
        let calls = Mutex(0)
        check.onEncryptionReport { _ in calls.withLock { $0 += 1 } }
        let before = check.signIn
        #expect(throws: AppError.expired) { try check.authorize(before, matches: false, reportsEncryption: true) }
        check.reset()
        #expect(!check.takeReportedEncryption())
        // Its answer arrives only now.
        #expect(throws: CancellationError.self) {
            try check.authorize(before, matches: false, reportsEncryption: true)
        }
        #expect(!check.takeReportedEncryption())
        #expect(calls.withLock { $0 } == 1)
        try check.authorize(check.signIn, matches: true)
    }

    @Test("Even without a profile observer a refused client cannot send a queued title on retry")
    func protectedRetry() async {
        let wire = StubTransport([Reply.json(200, encrypted), Reply.json(200, ordinary), Reply.json(200, "{}")])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a")
        let op = SyncOp(
            id: "pending-title", entity: "task", entityId: "t", field: "title", value: .string("Synthetic title"),
            ts: 1, device: "test")
        let request = SyncRequest(device: "test", cursor: 9, ops: [op])
        for _ in 0..<2 {
            #expect(await caught { _ = try await client.sync(request) } as? AppError == .expired)
        }
        #expect(wire.requests.allSatisfy { $0.url.lastPathComponent == "me" && $0.body == nil })
    }

    @Test("A check that was under way when the sign-in changed does not count; the next one does")
    func stale() async throws {
        let check = OrdinaryAccountCheck()
        let answer = Reply.json(200, ordinary)
        let wire = StubTransport([
            { request in
                check.reset()
                return try answer(request)
            }, answer, Reply.json(200, "{}"),
        ])
        let client = makeClient(wire).requiringOrdinaryAccount(userID: "a", reportingTo: check)
        #expect(await caught { _ = try await client.send(search) } is CancellationError)
        #expect(check.confirmed == nil)
        #expect(wire.requests.map { $0.url.lastPathComponent } == ["me"])
        _ = try await client.send(search)
        #expect(check.confirmed != nil)
        check.reset()
        #expect(check.confirmed == nil)
    }

    @Test("Of checks that overlap, the newest counts; a report of encryption counts in any order")
    func overlapping() {
        let profile = OrdinaryProfile(server: testServer, userID: "a")
        let check = OrdinaryAccountCheck()
        let (first, second) = (check.begin(), check.begin())
        check.end(second, confirming: nil)
        check.end(first, confirming: profile)
        #expect(check.confirmed == nil, "The older answer came last")

        let (third, fourth) = (check.begin(), check.begin())
        check.end(fourth, confirming: profile)
        check.end(third, confirming: nil)
        #expect(check.confirmed == profile)

        let (fifth, sixth) = (check.begin(), check.begin())
        let signIn = check.signIn
        #expect(throws: AppError.expired) { try check.authorize(signIn, matches: false) }
        #expect(throws: AppError.expired) { try check.authorize(signIn, matches: true) }
        check.end(fifth, confirming: nil)
        check.end(sixth, confirming: profile)
        #expect(check.confirmed == nil)

        check.reset(signedIn: false)
        #expect(throws: AppError.expired) { try check.authorize(check.signIn, matches: true) }
        check.reset()
        #expect(throws: CancellationError.self) { try check.authorize(signIn, matches: false) }
        #expect(throws: Never.self) { try check.authorize(check.signIn, matches: true) }
    }
}
