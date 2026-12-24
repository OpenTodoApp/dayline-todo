import Foundation
import OpenTodoModel
import Testing
@testable import OpenTodoAPI

private let emptyTasks = #"{"tasks":[]}"#
private let oneTask = #"{"id":"t1","title":"Water the plants","created_at":1765000000000,"position":1}"#

@Suite("Client: credentials and redirects")
struct ClientCredentialTests {
    @Test("Token and Access credential go to the configured host")
    func credentialsAttached() async throws {
        let transport = StubTransport([Reply.json(200, emptyTasks)])
        _ = try await makeClient(transport).tasks()
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://opentodo.example.com/api/v1/tasks")
        #expect(request.headers["authorization"] == "Bearer \(testToken.exposedValue)")
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
        #expect(request.headers["accept"] == "application/json")
    }

    @Test("Service-token headers in mode C")
    func serviceToken() async throws {
        let transport = StubTransport([Reply.json(200, emptyTasks)])
        let client = makeClient(transport, access: .serviceToken(clientID: "id.access", clientSecret: "secret-value"))
        _ = try await client.tasks()
        let request = try #require(transport.requests.first)
        #expect(request.headers["CF-Access-Client-Id"] == "id.access")
        #expect(request.headers["CF-Access-Client-Secret"] == "secret-value")
        #expect(request.headers["cf-access-token"] == nil)
    }

    @Test("Health sends the Access credential but not the OpenTodo token")
    func healthWithoutToken() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-health-200")])
        let health = try await makeClient(transport).health()
        #expect(health.version == "1.15.0")
        let request = try #require(transport.requests.first)
        #expect(request.headers["authorization"] == nil)
        #expect(request.headers["cf-access-token"] == testAccessJWT.exposedValue)
    }

    @Test("Version checks in an open session can see the version hidden from anonymous probes")
    func signedInHealth() async throws {
        let transport = StubTransport([Reply.json(200, #"{"status":"ok","version":"1.25.1"}"#)])
        let health = try await makeClient(transport).health(authenticated: true)
        #expect(health.version == "1.25.1")
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://opentodo.example.com/api/v1/health")
        #expect(request.headers["authorization"] == "Bearer \(testToken.exposedValue)")
    }

    @Test("Redirect to another host: not followed, nothing sent there, contract error")
    func redirectToOtherHost() async throws {
        let transport = StubTransport(always: Reply.redirect(to: "https://elsewhere.example.net/api/v1/tasks"))
        let error = await caught { _ = try await makeClient(transport).tasks() }
        #expect(error as? AppError == .contract())
        #expect(transport.requests.count == 1)
        #expect(transport.requests.allSatisfy { $0.url.host == "opentodo.example.com" })
    }

    @Test("Same-origin redirect: followed once, with credentials, to the same host only")
    func redirectSameOrigin() async throws {
        let transport = StubTransport([Reply.redirect(301, to: "/api/v1/tasks/"), Reply.json(200, emptyTasks)])
        _ = try await makeClient(transport).tasks()
        #expect(
            transport.requests.map(\.url.absoluteString) == [
                "https://opentodo.example.com/api/v1/tasks", "https://opentodo.example.com/api/v1/tasks/",
            ])
        #expect(transport.requests.allSatisfy { $0.headers["authorization"] != nil })
    }

    @Test("A second same-origin redirect is not followed")
    func redirectLoop() async throws {
        let transport = StubTransport(always: Reply.redirect(to: "/api/v1/tasks"))
        let error = await caught { _ = try await makeClient(transport).tasks() }
        #expect(error as? AppError == .contract())
        #expect(transport.requests.count == 2)
    }

    @Test("Recorded Access 302: accessGate, Location never requested")
    func accessGateFixture() async throws {
        let transport = StubTransport(always: Reply.fixture("access-gate"))
        let error = await caught { _ = try await makeClient(transport).tasks() }
        #expect(error as? AppError == .accessGate)
        #expect(transport.requests.count == 1)
        #expect(transport.requests.allSatisfy { !($0.url.host ?? "").contains("cloudflareaccess") })
    }

    @Test("Access credential that worked in this session and then hits the gate: accessExpired")
    func accessExpiresInSession() async throws {
        let transport = StubTransport([Reply.json(200, emptyTasks), Reply.fixture("access-gate")])
        let client = makeClient(transport)
        _ = try await client.tasks()
        let error = await caught { _ = try await client.tasks() }
        #expect(error as? AppError == .accessExpired)
    }

    @Test("Access credential stored as previously accepted: accessExpired from the start")
    func accessExpiredFromStore() async throws {
        let transport = StubTransport(always: Reply.fixture("synthetic-access-gate-401"))
        let error = await caught { _ = try await makeClient(transport, accessAccepted: true).tasks() }
        #expect(error as? AppError == .accessExpired)
    }

    @Test("No Access credential configured (mode A) but Access in front: accessGate")
    func modeAWithAccess() async throws {
        let transport = StubTransport(always: Reply.fixture("access-gate"))
        let error = await caught { _ = try await makeClient(transport, access: .none, accessAccepted: true).tasks() }
        #expect(error as? AppError == .accessGate)
        #expect(transport.requests.first?.headers["cf-access-token"] == nil)
    }

    @Test("Token never accepted: unauthorized. Accepted earlier in the session: expired")
    func unauthorizedThenExpired() async throws {
        let first = StubTransport(always: Reply.fixture("synthetic-opentodo-401"))
        #expect(await caught { _ = try await makeClient(first).tasks() } as? AppError == .unauthorized)

        let second = StubTransport([Reply.json(200, emptyTasks), Reply.fixture("synthetic-opentodo-401")])
        let client = makeClient(second)
        _ = try await client.tasks()
        #expect(await caught { _ = try await client.tasks() } as? AppError == .expired)
    }

    @Test("A 2xx on an unauthenticated endpoint does not mark the token accepted")
    func healthDoesNotAcceptToken() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-health-200"), Reply.fixture("synthetic-opentodo-401")])
        let client = makeClient(transport)
        _ = try await client.health()
        #expect(await caught { _ = try await client.tasks() } as? AppError == .unauthorized)
    }

    @Test("Auth events reach the providers")
    func authEventsRecorded() async throws {
        let tokenAuth = OpenTodoTokenAuth(token: testToken)
        let accessAuth = CloudflareAccessAuth(.accessToken(testAccessJWT))
        let client = OpenTodoClient(
            server: testServer, transport: StubTransport([Reply.json(200, emptyTasks)]),
            auth: ComposedAuth(tokenAuth, accessAuth), environment: SleepRecorder().environment)
        #expect(try await tokenAuth.authorization().token == .neverAccepted)
        #expect(try await accessAuth.authorization().access == .neverAccepted)
        _ = try await client.tasks()
        #expect(try await tokenAuth.authorization().token == .previouslyAccepted)
        #expect(try await accessAuth.authorization().access == .previouslyAccepted)
    }

    @Test("OpenTodo refusals are thrown as OpenTodoRefusal, not AppError")
    func refusal() async throws {
        let transport = StubTransport(always: Reply.fixture("synthetic-opentodo-403-scope"))
        let error = await caught { _ = try await makeClient(transport).tasks() }
        let refusal = try #require(error as? OpenTodoRefusal)
        #expect(refusal.code == .insufficientScope)
        #expect(transport.requests.count == 1)
    }
}

@Suite("Client: retries")
struct ClientRetryTests {
    @Test("GET retries tunnel errors with backoff, then succeeds")
    func tunnelRetry() async throws {
        let sleeps = SleepRecorder()
        let transport = StubTransport([
            Reply.fixture("synthetic-tunnel-1033"), Reply.fixture("synthetic-bad-gateway-502"),
            Reply.json(200, emptyTasks),
        ])
        _ = try await makeClient(transport, sleeps: sleeps).tasks()
        #expect(transport.requests.count == 3)
        #expect(sleeps.recorded == [0.75, 1.5])  // equal jitter 0.5 on 1 s and 2 s
    }

    @Test("Gives up after the maximum attempts with the last error")
    func givesUp() async throws {
        let sleeps = SleepRecorder()
        let transport = StubTransport(always: Reply.fixture("synthetic-edge-timeout-524"))
        let error = await caught { _ = try await makeClient(transport, sleeps: sleeps).tasks() }
        #expect(error as? AppError == .timeout(cfRay: "0000000000000000-AAA"))
        #expect(transport.requests.count == 3)
        #expect(sleeps.recorded.count == 2)
    }

    @Test("429 waits for Retry-After")
    func retryAfter() async throws {
        let sleeps = SleepRecorder()
        let transport = StubTransport([Reply.fixture("synthetic-opentodo-429"), Reply.json(200, emptyTasks)])
        _ = try await makeClient(transport, sleeps: sleeps).tasks()
        #expect(sleeps.recorded == [30])
    }

    @Test("PATCH is never retried")
    func patchNotRetried() async throws {
        let transport = StubTransport(always: Reply.fixture("synthetic-bad-gateway-502"))
        let error = await caught { _ = try await makeClient(transport).updateTask(id: "t1", TaskPatch(title: "x")) }
        #expect(error as? AppError == .tunnelUnavailable(cfRay: "0000000000000000-AAA"))
        #expect(transport.requests.count == 1)
    }

    @Test("POST without an idempotency key is not retried; with one it is, with the same key and body")
    func postRetries() async throws {
        let without = StubTransport(always: Reply.fail(.timedOut))
        _ = await caught { _ = try await makeClient(without).createTask(NewTask(title: "A"), idempotencyKey: nil) }
        #expect(without.requests.count == 1)

        let with = StubTransport([Reply.fail(.timedOut), Reply.json(201, oneTask)])
        let key = try #require(IdempotencyKey(rawValue: "cmd-0001"))
        let task = try await makeClient(with).createTask(NewTask(title: "A"), idempotencyKey: key)
        #expect(task.id == "t1")
        #expect(with.requests.count == 2)
        #expect(with.requests.allSatisfy { $0.headers["idempotency-key"] == "cmd-0001" })
        #expect(with.requests[0].body == with.requests[1].body)
    }

    // MARK: Sync (issue #81)

    private static let syncAnswer =
        #"{"applied":1,"duplicates":0,"ops":[],"cursor":7,"hasMore":false,"serverTime":1765000000000,"generation":"g","rejected":[],"purged":[],"memberships":[],"workspaces":[],"trashRetentionDays":30}"#

    /// What a server that restarts, or the tunnel in front of it, answers before it is back.
    enum Outage: CaseIterable, Sendable {
        case busy503, badGateway502, tunnel530, edgeTimeout524, rateLimited429, timeout

        var reply: StubTransport.Handler {
            switch self {
            case .busy503: Reply.fixture("synthetic-opentodo-503-busy")
            case .badGateway502: Reply.fixture("synthetic-bad-gateway-502")
            case .tunnel530: Reply.fixture("synthetic-tunnel-1033")
            case .edgeTimeout524: Reply.fixture("synthetic-edge-timeout-524")
            case .rateLimited429: Reply.fixture("synthetic-opentodo-429")
            case .timeout: Reply.fail(.timedOut)
            }
        }

        var error: AppError {
            switch self {
            case .busy503: .server(statusCode: 503)
            case .badGateway502, .tunnel530: .tunnelUnavailable(cfRay: "0000000000000000-AAA")
            case .edgeTimeout524: .timeout(cfRay: "0000000000000000-AAA")
            case .rateLimited429: .rateLimited(retryAfter: 30)
            case .timeout: .timeout(cfRay: nil)
            }
        }
    }

    @Test("Sync without ops is repeated after a transient failure", arguments: Outage.allCases)
    func syncRetried(outage: Outage) async throws {
        let sleeps = SleepRecorder()
        let transport = StubTransport([outage.reply, Reply.json(200, Self.syncAnswer)])
        let response = try await makeClient(transport, sleeps: sleeps).sync(
            SyncRequest(device: "d", cursor: 0, ops: []))
        #expect(response.cursor == 7)
        #expect(response.trashRetentionDays == 30)
        #expect(transport.requests.count == 2)
        #expect(transport.requests.first?.body == transport.requests.last?.body)
        #expect(sleeps.recorded == [outage == .rateLimited429 ? 30 : 0.75])
    }

    /// The server that answers the second request can be another one than the first was meant
    /// for: restored from a backup, it puts what it does not know into the sender's account.
    @Test(
        "Sync with ops is sent once and its failure is returned, whatever the server would answer next",
        arguments: Outage.allCases, [false, true])
    func syncWithOpsNotRetried(outage: Outage, checksAccount: Bool) async throws {
        let sleeps = SleepRecorder()
        let profile = Reply.json(200, #"{"user":{"id":"a"},"encryption":{"enabled":false}}"#)
        let back = Reply.json(200, Self.syncAnswer)
        let transport = StubTransport(
            checksAccount ? [profile, outage.reply, profile, back] : [outage.reply, back])
        var client = makeClient(transport, sleeps: sleeps)
        if checksAccount { client = client.requiringOrdinaryAccount(userID: "a") }
        let op = SyncOp(
            id: "op-1", entity: "task", entityId: "t1", field: "title", value: .string("Water the plants"), ts: 1,
            device: "d")
        let request = SyncRequest(device: "d", cursor: 0, ops: [op])

        #expect(await caught { _ = try await client.sync(request) } as? AppError == outage.error)
        let once = checksAccount ? ["me", "sync"] : ["sync"]
        #expect(transport.requests.map(\.url.lastPathComponent) == once)
        #expect(sleeps.recorded.isEmpty)

        // Only the caller sends the same ops again.
        #expect(try await client.sync(request).cursor == 7)
        #expect(transport.requests.map(\.url.lastPathComponent) == once + once)
    }

    @Test(
        "Access, auth, challenge and offline are not retried",
        arguments: [
            "access-gate", "synthetic-access-denied-403", "synthetic-challenge-403", "synthetic-opentodo-401",
        ])
    func notRetried(fixture: String) async throws {
        let transport = StubTransport(always: Reply.fixture(fixture))
        _ = await caught { _ = try await makeClient(transport).tasks() }
        #expect(transport.requests.count == 1)
    }

    @Test("Offline is returned at once")
    func offline() async throws {
        let transport = StubTransport(always: Reply.fail(.notConnectedToInternet))
        #expect(await caught { _ = try await makeClient(transport).tasks() } as? AppError == .offline)
        #expect(transport.requests.count == 1)
    }

    @Test("DELETE: a 404 after a retried attempt means the first one succeeded")
    func deleteAfterTimeout() async throws {
        let transport = StubTransport([Reply.fail(.timedOut), Reply.fixture("synthetic-opentodo-404")])
        try await makeClient(transport).deleteTask(id: "t1")
        #expect(transport.requests.map(\.method) == [.delete, .delete])

        let direct = StubTransport([Reply.fixture("synthetic-opentodo-404")])
        let error = await caught { try await makeClient(direct).deleteTask(id: "t1") }
        #expect((error as? OpenTodoRefusal)?.code == .notFound)
    }

    @Test("Cancellation stops retrying")
    func cancellation() async throws {
        let transport = StubTransport(always: Reply.fail(.cancelled))
        let error = await caught { _ = try await makeClient(transport).tasks() }
        #expect(error is CancellationError)
    }
}

@Suite("Client: endpoints and version check")
struct ClientEndpointTests {
    @Test("Server version check passes for the tested baseline")
    func versionCheck() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-health-200")])
        #expect(try await makeClient(transport).checkServerVersion() == .supported(ServerVersion(1, 15, 0)))
    }

    @Test("Server below the floor: contract error with both versions")
    func versionTooOld() async throws {
        let transport = StubTransport([Reply.json(200, #"{"status":"ok","version":"v1.5.0"}"#)])
        let error = await caught { _ = try await makeClient(transport).checkServerVersion() }
        #expect(error as? AppError == .contract(serverVersion: "1.5.0", minimumVersion: "1.6.0"))
    }

    @Test("No /api/v1/health (older than 1.1.0): contract error")
    func noHealth() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-opentodo-404")])
        let error = await caught { _ = try await makeClient(transport).health() }
        #expect(error as? AppError == .contract(serverVersion: nil, minimumVersion: "1.6.0"))
    }

    @Test("Health behind the Access gate is accessGate (Access does not bypass health)")
    func healthBehindAccess() async throws {
        let transport = StubTransport(always: Reply.fixture("access-gate"))
        let error = await caught { _ = try await makeClient(transport, token: false, access: .none).health() }
        #expect(error as? AppError == .accessGate)
    }

    @Test("Task list decodes with unknown fields and maps to the model")
    func taskList() async throws {
        let transport = StubTransport([Reply.fixture("synthetic-tasks-200")])
        let tasks = try await makeClient(transport).tasks(projectID: "project-home", includeDeleted: true)
        #expect(tasks.count == 2)
        #expect(tasks[0].title == "Water the plants")
        #expect(tasks[0].notes == "Balcony first")
        #expect(tasks[0].due?.timeZoneIdentifier == "Europe/Berlin")
        #expect(tasks[1].priority == TaskItem.defaultPriority)  // 9 is not a known priority
        #expect(tasks[1].notes == nil)
        let query = try #require(transport.requests.first?.url.query)
        #expect(query == "project_id=project-home&include_deleted=true")
    }

    @Test("Undecodable success body is a contract error")
    func undecodable() async throws {
        let transport = StubTransport([Reply.json(200, #"{"tasks":"nope"}"#)])
        #expect(await caught { _ = try await makeClient(transport).tasks() } as? AppError == .contract())
    }

    @Test("PATCH body carries explicit nulls and only changed fields")
    func patchBody() async throws {
        let transport = StubTransport([Reply.json(200, oneTask)])
        let patch = TaskPatch(
            due: .clear, completedAt: .set(Date(timeIntervalSince1970: 1_765_000_000.123)), projectID: .clear)
        _ = try await makeClient(transport).updateTask(id: "t1", patch)
        let request = try #require(transport.requests.first)
        #expect(request.method == .patch)
        #expect(request.url.path == "/api/v1/tasks/t1")
        #expect(request.headers["content-type"] == "application/json")
        let body = String(decoding: try #require(request.body), as: UTF8.self)
        #expect(body == #"{"completed_at":1765000000123,"due":null,"project_id":null}"#)
    }

    @Test("Projects decode")
    func projects() async throws {
        let transport = StubTransport([
            Reply.json(
                200,
                #"{"projects":[{"id":"p1","name":"Home","position":2,"parent_id":null,"color":"red","flow_mode":"later-value"}]}"#
            )
        ])
        let projects = try await makeClient(transport).projects()
        // The colour is passed through exactly as sent; its format is unknown (WP-26).
        #expect(projects == [Project(id: "p1", name: "Home", position: 2, color: "red")])
    }

    @Test("A base URL with a path prefix keeps it")
    func pathPrefix() async throws {
        let server = try #require(ServerConfiguration(baseURL: URL(string: "https://opentodo.example.com/todo/")!))
        let transport = StubTransport([Reply.json(200, emptyTasks)])
        let client = OpenTodoClient(
            server: server, transport: transport, auth: NoAuth(), environment: SleepRecorder().environment)
        _ = try await client.tasks()
        #expect(transport.requests.first?.url.absoluteString == "https://opentodo.example.com/todo/api/v1/tasks")
    }

    @Test(
        "Server configuration rejects URLs that are not plain http(s) origins",
        arguments: [
            "ftp://opentodo.example.com", "https://user:pw@opentodo.example.com", "https://opentodo.example.com/?a=b",
            "opentodo.example.com", "https://",
        ])
    func invalidServer(url: String) {
        #expect(URL(string: url).flatMap(ServerConfiguration.init(baseURL:)) == nil)
    }
}
