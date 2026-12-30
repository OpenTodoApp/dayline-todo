import Foundation
import OpenTodoModel

/// The configured server: the only origin that ever receives credentials.
public struct ServerConfiguration: Sendable, Hashable {
    /// The configured base URL, without query, fragment or user info.
    public let baseURL: URL
    public let origin: Origin

    /// Requires HTTPS or an explicitly local HTTP address, without user info, query or fragment.
    public init?(baseURL: URL) {
        guard let origin = Origin(baseURL), origin.scheme == "https" || LocalHTTP.allows(baseURL.absoluteString),
            let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true),
            components.user == nil, components.password == nil, components.query == nil,
            components.fragment == nil
        else { return nil }
        self.baseURL = baseURL
        self.origin = origin
    }

    /// The URL for an API path such as `/api/v1/tasks`, below the base URL's path.
    func url(path: String, query: [QueryItem]) -> URL? {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true) else { return nil }
        var prefix = components.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        components.percentEncodedPath = prefix + path
        components.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.name, value: $0.value) }
        return components.url
    }
}

/// One query parameter.
public struct QueryItem: Sendable, Hashable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

/// An `Idempotency-Key`: 1 to 128 letters, digits, `.`, `_`, `:` or `-`. The same key with
/// the same body creates the entity once (server-contract.md, "Idempotency").
public struct IdempotencyKey: Sendable, Hashable, RawRepresentable {
    public let rawValue: String

    public init?(rawValue: String) {
        guard (1...128).contains(rawValue.utf8.count),
            rawValue.unicodeScalars.allSatisfy({ $0.isASCIIAlphanumeric || "._:-".unicodeScalars.contains($0) })
        else { return nil }
        self.rawValue = rawValue
    }

    /// The key for a user action; command IDs are generated once and kept across retries.
    public init?(_ commandID: CommandID) { self.init(rawValue: commandID.rawValue) }
}

/// One API operation: how to build the request and decode the answer.
public struct Endpoint<Response: Sendable>: Sendable {
    public var method: HTTPMethod
    /// Absolute API path, e.g. `/api/v1/tasks`.
    public var path: String
    public var query: [QueryItem]
    public var body: Data?
    public var idempotencyKey: IdempotencyKey?
    /// Send the OpenTodo token. The Cloudflare Access credential is always sent, because
    /// Access guards every path unless the owner bypasses some (cloudflare.md).
    public var authenticated: Bool
    /// Whether the client may repeat the request after a transient failure. Defaults to
    /// ``RetryPolicy/isSafeToRetry(method:hasIdempotencyKey:)``.
    public var safeToRetry: Bool
    /// Whether a 2xx must carry JSON.
    public var expectsJSON: Bool
    /// Interface language for endpoints that interpret user input.
    public var acceptLanguage: String?
    /// For `DELETE`: a 404 after a retried attempt means the first attempt already
    /// succeeded (server-contract.md, "Retry rules").
    public var notFoundAfterRetryIsSuccess: Bool
    public var decode: @Sendable (HTTPResponse) throws -> Response

    public init(
        method: HTTPMethod, path: String, query: [QueryItem] = [], body: Data? = nil,
        idempotencyKey: IdempotencyKey? = nil, authenticated: Bool = true, safeToRetry: Bool? = nil,
        expectsJSON: Bool = true, notFoundAfterRetryIsSuccess: Bool = false, acceptLanguage: String? = nil,
        decode: @escaping @Sendable (HTTPResponse) throws -> Response
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.idempotencyKey = idempotencyKey
        self.authenticated = authenticated
        self.safeToRetry =
            safeToRetry ?? RetryPolicy.isSafeToRetry(method: method, hasIdempotencyKey: idempotencyKey != nil)
        self.acceptLanguage = acceptLanguage
        self.expectsJSON = expectsJSON
        self.notFoundAfterRetryIsSuccess = notFoundAfterRetryIsSuccess
        self.decode = decode
    }
}

/// Clock, randomness and sleeping, injected so retries are testable without waiting.
public struct ClientEnvironment: Sendable {
    public var now: @Sendable () -> Date
    /// A random value in `0...1` for backoff jitter.
    public var jitter: @Sendable () -> Double
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date, jitter: @escaping @Sendable () -> Double,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) {
        self.now = now
        self.jitter = jitter
        self.sleep = sleep
    }

    public static let live = ClientEnvironment(
        now: { Date() },
        jitter: { Double.random(in: 0...1) },
        sleep: { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
    )
}

/// The typed OpenTodo REST and sync client.
///
/// Every method throws one of:
/// - ``AppError``: the connection-level taxonomy (docs/architecture.md, "Error taxonomy");
///   undecodable answers are `AppError.contract`.
/// - ``OpenTodoRefusal``: OpenTodo refused this particular request (400, 403, 404, 409, …).
/// - `CancellationError` when the calling task is cancelled.
/// - Whatever the ``AuthProvider`` throws when it cannot produce credentials.
public final class OpenTodoClient: Sendable {
    public let server: ServerConfiguration
    let transport: any HTTPTransport
    let auth: any AuthProvider
    private let retryPolicy: RetryPolicy
    private let ordinaryAccount: OrdinaryAccount?

    private struct OrdinaryAccount: Sendable {
        let userID: String?
        let check: OrdinaryAccountCheck
    }

    /// The ordinary repository must stop sending when encryption is enabled on another
    /// device. Live profile checks include side channels (Quick Add and map searches).
    /// `check` learns what they find; it causes no request.
    package func requiringOrdinaryAccount(
        userID: String?, reportingTo check: OrdinaryAccountCheck? = nil
    ) -> OpenTodoClient {
        OpenTodoClient(ordinary: self, account: OrdinaryAccount(userID: userID, check: check ?? OrdinaryAccountCheck()))
    }

    private init(ordinary client: OpenTodoClient, account: OrdinaryAccount) {
        ordinaryAccount = account
        preferredLanguage = client.preferredLanguage
        server = client.server
        transport = client.transport
        auth = client.auth
        retryPolicy = client.retryPolicy
        environment = client.environment
    }

    let environment: ClientEnvironment
    /// Fallback for Quick Add when the account uses the system language.
    let preferredLanguage: String

    public init(
        server: ServerConfiguration, transport: any HTTPTransport = URLSessionTransport(),
        auth: any AuthProvider, retryPolicy: RetryPolicy = .default, environment: ClientEnvironment = .live,
        preferredLanguage: String = Locale.preferredLanguages.first ?? "en"
    ) {
        ordinaryAccount = nil
        self.preferredLanguage = preferredLanguage
        self.server = server
        self.transport = transport
        self.auth = auth
        self.retryPolicy = retryPolicy
        self.environment = environment
    }

    // MARK: - Endpoints

    /// `GET /api/v1/health`: status and version, no OpenTodo token needed (the Access
    /// credential still is, unless the owner bypasses the path).
    public func health() async throws -> HealthStatus {
        try await health(authenticated: false)
    }

    /// OpenTodo 1.25.1 hides the version on anonymous probes. Only use the token
    /// for capability checks on the signed-in account, never during discovery.
    package func health(authenticated: Bool) async throws -> HealthStatus {
        do {
            return try await send(
                Endpoint(
                    method: .get, path: "/api/v1/health", authenticated: authenticated,
                    decode: { try Self.json(HealthStatus.self, from: $0) }))
        } catch let refusal as OpenTodoRefusal where refusal.statusCode == 404 {
            // OpenTodo older than 1.1.0 has no /api/v1/health: far below the floor.
            throw AppError.contract(serverVersion: nil, minimumVersion: ServerVersion.minimumSupported.description)
        }
    }

    /// Reads the version from ``health()`` and checks it against the supported minimum.
    /// - Throws: `AppError.contract(serverVersion:minimumVersion:)` below 1.6.0.
    public func checkServerVersion() async throws -> ServerCompatibility {
        try ServerCompatibility.evaluate(reported: try await health().version)
    }

    /// `GET /api/v1/tasks`. Tombstones only with `includeDeleted`. No pagination exists.
    /// A malformed item is skipped (see ``taskList(projectID:includeDeleted:)``).
    public func tasks(projectID: ProjectID? = nil, includeDeleted: Bool = false) async throws -> [TaskItem] {
        try await taskList(projectID: projectID, includeDeleted: includeDeleted).items
    }

    /// `GET /api/v1/tasks`, leniently: an item that does not decode (for example an
    /// unparsable `due`) is skipped and reported in ``LenientList/skipped``; the rest is
    /// returned. A body that is not a `{tasks: [...]}` object is still a contract failure.
    public func taskList(
        projectID: ProjectID? = nil, includeDeleted: Bool = false
    ) async throws -> LenientList<TaskItem> {
        var query: [QueryItem] = []
        if let projectID { query.append(QueryItem("project_id", projectID.rawValue)) }
        if includeDeleted { query.append(QueryItem("include_deleted", "true")) }
        return try await send(
            Endpoint(method: .get, path: "/api/v1/tasks", query: query) { response in
                let list = try Self.json(TaskList.self, from: response).tasks
                return LenientList(items: list.elements.map { $0.model() }, skipped: list.skipped)
            })
    }

    /// `GET /api/v1/tasks/{id}`.
    public func task(id: TaskID) async throws -> TaskItem {
        try await send(
            Endpoint(method: .get, path: "/api/v1/tasks/" + Self.pathSegment(id.rawValue), decode: Self.task))
    }

    /// `POST /api/v1/tasks`. With an idempotency key the request is retried safely and
    /// the server derives the task's ID from the key.
    public func createTask(_ task: NewTask, idempotencyKey: IdempotencyKey?) async throws -> TaskItem {
        try await send(
            Endpoint(
                method: .post, path: "/api/v1/tasks", body: try Self.encode(task), idempotencyKey: idempotencyKey,
                decode: Self.task))
    }

    /// `PATCH /api/v1/tasks/{id}` with only the changed fields. Never retried
    /// automatically (a stale PATCH must not be replayed).
    public func updateTask(id: TaskID, _ patch: TaskPatch) async throws -> TaskItem {
        try await send(
            Endpoint(
                method: .patch, path: "/api/v1/tasks/" + Self.pathSegment(id.rawValue), body: try Self.encode(patch),
                decode: Self.task))
    }

    /// `DELETE /api/v1/tasks/{id}` (a soft delete on the server).
    public func deleteTask(id: TaskID) async throws {
        try await send(
            Endpoint(
                method: .delete, path: "/api/v1/tasks/" + Self.pathSegment(id.rawValue), expectsJSON: false,
                notFoundAfterRetryIsSuccess: true, decode: { _ in }))
    }

    /// `GET /api/v1/projects`. A malformed item is skipped (see ``projectList()``).
    public func projects() async throws -> [Project] {
        try await projectList().items.map(\.model)
    }

    /// `GET /api/v1/projects`, leniently, as wire values (which keep `deleted_at` and
    /// `archived` as the server sent them): an item that does not decode is
    /// skipped and reported in ``LenientList/skipped``; the rest is returned.
    public func projectList() async throws -> LenientList<WireProject> {
        try await send(
            Endpoint(method: .get, path: "/api/v1/projects") { response in
                let list = try Self.json(ProjectList.self, from: response).projects
                return LenientList(items: list.elements, skipped: list.skipped)
            })
    }

    /// `GET /api/v1/sections`, leniently, as wire values (which keep `deleted_at`): the
    /// sections of every project the account can see. An item that does not decode (for
    /// example one without `project_id`) is skipped and reported in
    /// ``LenientList/skipped``; the rest is returned. The pinned schema documents no query
    /// parameters for this list, so none are sent; it holds no tombstones.
    public func sectionList() async throws -> LenientList<WireSection> {
        try await send(
            Endpoint(method: .get, path: "/api/v1/sections") { response in
                let list = try Self.json(SectionList.self, from: response).sections
                return LenientList(items: list.elements, skipped: list.skipped)
            })
    }

    /// `GET /api/v1/labels`, leniently, as wire values (which keep `deleted_at`). An item
    /// that does not decode is skipped and reported in ``LenientList/skipped``; the rest is
    /// returned. The pinned schema documents no query parameters for this list, so none
    /// are sent; it holds no tombstones.
    public func labelList() async throws -> LenientList<WireLabel> {
        try await send(
            Endpoint(method: .get, path: "/api/v1/labels") { response in
                let list = try Self.json(LabelList.self, from: response).labels
                return LenientList(items: list.elements, skipped: list.skipped)
            })
    }

    /// `POST /api/v1/tasks/{id}/occurrences/{date}/complete` or `/skip` (issue #221): the
    /// server completes or skips that occurrence of the series as the web app does and
    /// writes the result through its op log in one batch (upstream docs/api.md v1.15.0,
    /// "Acting on one occurrence"). The body carries `completed_at` (Unix ms).
    ///
    /// Safe to retry: once the action is applied, the date is no longer the current
    /// occurrence and the same request is refused with `400 not_an_occurrence`, writing
    /// nothing (upstream internal/sync/occurrences.go v1.15.0, `PlanActOn`).
    ///
    /// - Returns: the record the server wrote, or the series when it wrote none (a plain
    ///   series' skip, or the end of the series), as its JSON fields.
    /// - Throws: ``OpenTodoRefusal`` with `not_an_occurrence`, `not_recurring` (400),
    ///   `forbidden` (403) or `not_found` (404), besides the ``AppError`` taxonomy.
    public func actOnOccurrence(
        _ kind: OccurrenceAction.Kind, taskID: TaskID, date: CalendarDay, completedAt: Date
    ) async throws -> OccurrenceAnswer {
        let path =
            "/api/v1/tasks/" + Self.pathSegment(taskID.rawValue) + "/occurrences/" + date.description + "/"
            + kind.rawValue
        let body = ["completed_at": Int64((completedAt.timeIntervalSince1970 * 1_000).rounded())]
        return try await send(
            Endpoint(method: .post, path: path, body: try Self.encode(body), safeToRetry: true) { response in
                let fields = try Self.json([String: JSONValue].self, from: response)
                guard case let .string(id)? = fields["id"], !id.isEmpty else { throw AppError.contract() }
                return OccurrenceAnswer(id: TaskID(id), fields: fields)
            })
    }

    /// `POST /api/v1/sync`: one exchange. Only a request without ops is retried here. The
    /// server deduplicates ops by their IDs, but after a failure it can be back with another
    /// `generation`, restored from a backup: changes repeated blindly could end up in the
    /// wrong account (issue #81). The caller sends them again with a new sync run, which
    /// checks the server first.
    public func sync(_ request: SyncRequest) async throws -> SyncResponse {
        try await sync(request, validateBodySize: { _ in })
    }

    /// Validate the exact bytes that will be sent, before authentication or retries.
    package func sync(
        _ request: SyncRequest, validateBodySize: @Sendable (Int) async throws -> Void
    ) async throws -> SyncResponse {
        let body = try Self.encode(request)
        try await validateBodySize(body.count)
        return try await send(
            Endpoint(
                method: .post, path: "/api/v1/sync", body: body, safeToRetry: request.ops.isEmpty,
                decode: { try Self.json(SyncResponse.self, from: $0) }))
    }

    // MARK: - Sending

    /// Sends `endpoint`, retrying per the ``RetryPolicy``, and decodes the answer.
    public func send<Response>(_ endpoint: Endpoint<Response>) async throws -> Response {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            let outcome = try await attemptOnce(endpoint)
            switch outcome {
            case let .success(response):
                do {
                    return try endpoint.decode(response)
                } catch let error as AppError {
                    throw error
                } catch {
                    throw AppError.contract()
                }
            case let .refusal(refusal):
                if endpoint.notFoundAfterRetryIsSuccess, attempt > 1, refusal.statusCode == 404 {
                    return try endpoint.decode(HTTPResponse(statusCode: 204))
                }
                throw refusal
            case let .failure(error):
                guard
                    let delay = retryPolicy.delay(
                        after: error, attempt: attempt, safeToRetry: endpoint.safeToRetry, jitter: environment.jitter())
                else { throw error }
                try await environment.sleep(delay)
                attempt += 1
            }
        }
    }

    private enum AttemptOutcome {
        case success(HTTPResponse)
        case refusal(OpenTodoRefusal)
        case failure(AppError)
    }

    /// Reuse exactly the credentials of this attempt. A token refresh between the
    /// profile request and the upload must not redirect an edit to another account.
    private struct BoundAuth: AuthProvider {
        let value: Authorization
        let source: any AuthProvider
        func authorization() async throws -> Authorization { value }
        func record(_ event: AuthEvent) async { await source.record(event) }
    }

    private func verifyOrdinary(_ account: OrdinaryAccount, signIn: Int, using provided: Authorization) async throws {
        let number = account.check.begin()
        guard signIn == account.check.signIn else { throw CancellationError() }
        // Set only once every check below has passed: whatever throws confirms nothing.
        var confirmed: OrdinaryProfile?
        defer { account.check.end(number, confirming: confirmed) }
        let probe = OpenTodoClient(
            server: server, transport: transport, auth: BoundAuth(value: provided, source: auth),
            retryPolicy: .never, environment: environment)
        let profile: MeResponse
        do {
            profile = try await probe.me()
        } catch let refusal as OpenTodoRefusal {
            // A refused profile check is never a server rejection of the queued ops.
            if refusal.isScopeProblem { throw AppError.insufficientScope }
            if refusal.statusCode == 401 { throw AppError.unauthorized }
            throw AppError.contract()
        }
        // Even a partial profile can contradict this sign-in. Missing information alone
        // blocks this attempt, but allows the next complete answer to settle the check.
        let id = profile.user?.id ?? ""
        let changedUser = !id.isEmpty && account.userID != nil && account.userID != id
        let isEncrypted = profile.encryptionEnabled == true
        // Another user's encryption says nothing about this account.
        try account.check.authorize(
            signIn, matches: !isEncrypted && !changedUser, reportsEncryption: isEncrypted && !changedUser)
        guard !id.isEmpty, profile.encryptionEnabled == false else { throw AppError.contract() }
        try Task.checkCancellation()
        confirmed = OrdinaryProfile(server: server, userID: id)
    }

    private func attemptOnce<Response>(_ endpoint: Endpoint<Response>) async throws -> AttemptOutcome {
        guard var url = server.url(path: endpoint.path, query: endpoint.query) else { return .failure(.contract()) }
        let signIn = ordinaryAccount?.check.signIn
        let provided = try await auth.authorization()
        var redirectsFollowed = 0

        while true {
            var headers = HTTPHeaders()
            headers["Accept"] = "application/json"
            headers["Accept-Language"] = endpoint.acceptLanguage
            if endpoint.body != nil { headers["Content-Type"] = "application/json" }
            if let key = endpoint.idempotencyKey { headers["Idempotency-Key"] = key.rawValue }

            // Credentials only for the configured origin, never for anything else.
            var sent = Authorization.none
            if Origin(url) == server.origin {
                sent = credentials(provided, includeToken: endpoint.authenticated)
                for field in sent.headers { headers[field.name] = field.value }
            }

            if let ordinaryAccount, let signIn, endpoint.authenticated,
                endpoint.method != .get || endpoint.body != nil || !endpoint.query.isEmpty
            {
                try await verifyOrdinary(ordinaryAccount, signIn: signIn, using: provided)
            }
            let request = HTTPRequest(method: endpoint.method, url: url, headers: headers, body: endpoint.body)
            let response: HTTPResponse
            do {
                response = try await transport.send(request)
                DroppedConnection.observer?.requestEnded(with: nil)
            } catch {
                DroppedConnection.observer?.requestEnded(with: error)
                guard let appError = ResponseClassifier.classify(transportError: error) else {
                    throw CancellationError()
                }
                return .failure(appError)
            }

            let context = ClassificationContext(
                serverOrigin: server.origin, requestURL: url, method: endpoint.method, authorization: sent,
                expectsJSON: endpoint.expectsJSON, redirectsFollowed: redirectsFollowed, now: environment.now())
            let outcome = ResponseClassifier.classify(response, context: context)
            await recordAuthEvents(response: response, outcome: outcome, sent: sent)

            switch outcome {
            case let .followRedirect(target):
                redirectsFollowed += 1
                url = target
            case .success:
                return .success(response)
            case let .refusal(refusal):
                return .refusal(refusal)
            case let .failure(error):
                return .failure(error)
            }
        }
    }

    /// The provider's credentials, without the OpenTodo token when the endpoint needs none.
    func credentials(_ provided: Authorization, includeToken: Bool) -> Authorization {
        if server.origin.scheme == "http" {
            // On a LAN server only the OpenTodo bearer header may leave the device.
            guard includeToken, let bearer = provided.headers["Authorization"] else { return .none }
            return Authorization(headers: ["Authorization": bearer], token: provided.token)
        }
        guard !includeToken else { return provided }
        var headers = provided.headers
        headers["Authorization"] = nil
        return Authorization(headers: headers, token: nil, access: provided.access)
    }

    func recordAuthEvents(response: HTTPResponse, outcome: ResponseOutcome, sent: Authorization) async {
        let reachedOpenTodo: Bool
        switch outcome {
        case .success, .refusal: reachedOpenTodo = true
        case .failure: reachedOpenTodo = OpenTodoErrorEnvelope.decode(from: response) != nil
        case .followRedirect: reachedOpenTodo = false
        }
        guard reachedOpenTodo else { return }
        if sent.access != nil { await auth.record(.accessCredentialAccepted) }
        if sent.token != nil, case .success = outcome { await auth.record(.tokenAccepted) }
    }

    // MARK: - Coding

    /// Decodes a JSON body; anything undecodable is a contract failure.
    static func json<T: Decodable>(_ type: T.Type, from response: HTTPResponse) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: response.body)
        } catch {
            throw AppError.contract()
        }
    }

    private static let task: @Sendable (HTTPResponse) throws -> TaskItem = { response in
        try json(WireTask.self, from: response).model()
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#;")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
