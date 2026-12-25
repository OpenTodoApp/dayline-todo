import Foundation
import OpenTodoAPI
import OpenTodoModel
import Synchronization
@testable import OpenTodoRepository

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// An in-memory stand-in for the OpenTodo server behind an ``HTTPTransport``.
///
/// It implements `POST /api/v1/sync` as upstream docs/sync.md v1.15.0 documents it (the
/// only endpoint LiveRepository uses since WP-30): ops deduplicated by op ID, field-level
/// last-writer-wins, an op log with `seq`, pulls of other devices' ops after the
/// request's cursor (paged with `hasMore`), refusals that carry the server's value of the
/// refused field. The occurrence actions of a repeating series (issue #221) and the read of
/// its dates (issue #223) are answered too, with scripted dates (``State/occurrenceDates``),
/// the map proxy's place search (issue #93) with scripted results (``State/places``) and
/// Quick Add's parse route (issue #313) with a scripted answer (``State/quickAddAnswer``).
/// Every other request is answered
/// 404. Network trouble is simulated per request.
final class FakeServer: HTTPTransport {
    enum Network: Sendable {
        case up
        /// Not connected: nothing reaches the server.
        case offline
        /// Cloudflare Access wants a login: a redirect to the Access login page.
        case accessGate
    }

    struct Register: Sendable {
        var opID: String
        var value: JSONValue
        var ts: Int64
        var device: String
    }

    struct SyncCall: Sendable {
        var device: String
        var cursor: Int64
        var features: [String]
        var ops: [SyncOp]
        var rawBody: String
    }

    struct State {
        var network = Network.up
        /// The next n sync requests are applied, but the answer is lost (timeout).
        var dropSyncResponses = 0
        /// The reason to refuse an op with, or `nil` to apply it.
        var refuse: @Sendable (SyncOp) -> String? = { _ in nil }
        /// Refuses every sync request as a whole with this status and error code, the
        /// way OpenTodo answers a token that may not sync (403 `insufficient_scope` or
        /// `token_restricted`, upstream docs/api.md "Token scopes").
        var refuseRequests: (status: Int, code: String)?
        /// Field registers by entity kind, entity ID and field.
        var registers: [String: [String: [String: Register]]] = [:]
        /// Every stored op, with its `seq`.
        var log: [SyncOp] = []
        var seenOpIDs: Set<String> = []
        var syncCalls: [SyncCall] = []
        var requests: [String] = []
        var pageSize = 1_000
        var generation = "generation-1"
        var serverTime: Int64 = 1_773_223_200_000
        /// Occurrence actions (issue #221): the dates each series' rule produces after its
        /// current one, by series ID, in place of the server's planning.
        var occurrenceDates: [String: [CalendarDay]] = [:]
        /// The server's local date, from which a rule `every N days after completion` counts,
        /// whatever date the device has (issue #10).
        var serverToday = CalendarDay(year: 2026, month: 3, day: 11)
        /// By series ID, the piece that continues a split series and its dates, which a read
        /// of the series' dates lists after the series' own (issue #10).
        var continuingPieces: [String: (piece: String, dates: [CalendarDay])] = [:]
        /// The next n occurrence actions are applied, but the answer is lost (timeout).
        var dropOccurrenceResponses = 0
        /// The next occurrence action never arrives, and the network goes offline, so the
        /// client's own retries fail, too.
        var loseNextOccurrenceRequest = false
        /// With a lost answer, the network goes offline too, so the client's own retries
        /// fail and the action ends without an answer (issue #223).
        var offlineAfterLostOccurrence = false
        /// With an occurrence action refused because of its date or its ended series, the
        /// network goes offline too, so the pull after the refusal fails (issue #10).
        var offlineAfterRefusedOccurrence = false
        /// Refuses every occurrence action with this status and error code, as OpenTodo
        /// refuses a viewer of a shared project (`403 forbidden`, upstream docs/api.md
        /// v1.15.0, "Acting on one occurrence").
        var refuseOccurrences: (status: Int, code: String)?
        /// The task the last occurrence action answered.
        var occurrenceAnswer = ""
        /// The body of every occurrence action, in order.
        var occurrenceBodies: [String] = []
        /// The series that are habits: a skip of one writes a record, too.
        var habits: Set<String> = []
        /// The account encrypts its content (issue #81): the records the server writes "carry
        /// no title or notes" (upstream docs/e2ee.md v1.25.1) and have their derived ID.
        var encryptsContent = false
        /// With ``encryptsContent``: the records of shared projects have their text anyway.
        /// Upstream does not say whether they do.
        var copiesSharedText = false
        /// The member an action passes a series on to, by series ID, for one with a rotation.
        var nextAssignees: [String: String] = [:]
        /// The query parameters of every read of a series' dates (issue #223), in order.
        var occurrenceReads: [[String: String]] = []
        /// `GET /api/v1/maps/search` (issue #93): the raw `results` array it answers with.
        var places = "[]"
        /// Answers every place search with this status and error code instead.
        var placeSearchError: (status: Int, code: String)?
        /// The query parameters of every place search, in order.
        var placeSearches: [[String: String]] = []
        /// The `memberships` every sync answer carries (issue #159), or `nil` to leave the
        /// key out.
        var memberships: [JSONValue]?
        /// `GET /api/v1/projects/{id}/members` and `/history` (issue #81): the raw answers by
        /// project ID; a project without one is a 404.
        var projectMembers: [String: String] = [:]
        var projectHistory: [String: String] = [:]
        /// `GET /api/v1/me` (issue #159): the `user.id` it answers with; `nil` leaves the
        /// ID out.
        var meUserID: String? = "u-me"
        /// Answers `GET /api/v1/me` with this status and error code instead.
        var meError: (status: Int, code: String)?
        /// `POST /api/v1/quick-add/parse` (issue #313): the answer it gives, as JSON.
        var quickAddAnswer = #"{"title":"","fields":{},"chips":[],"unmatched":[],"origin":null}"#
        /// Answers every parse with this status and error code instead.
        var quickAddParseError: (status: Int, code: String)?
        /// The bodies of every parse request, in order.
        var quickAddParses: [[String: String]] = []
        /// Purge markers every answer carries (issue #299): `(entity, entityId)`.
        var purged: [(entity: String, entityId: String)] = []
        /// `GET /api/v1/health` (issue #31): the `version` it reports; `nil` leaves the key out.
        var healthVersion: String? = "1.15.0"
        /// `false` answers the health route 404, as a server older than 1.1.0 does.
        var hasHealthRoute = true
    }

    let state = Mutex(State())

    func update(_ change: (inout State) -> Void) {
        state.withLock { change(&$0) }
    }

    var syncCalls: [SyncCall] { state.withLock { $0.syncCalls } }
    var requests: [String] { state.withLock { $0.requests } }

    /// Every distinct op the server applied, across all calls.
    var appliedOpCount: Int { state.withLock { $0.seenOpIDs.count } }

    /// The task's current field values, or `nil` if the server never saw it.
    func task(_ id: TaskID) -> [String: JSONValue]? {
        entity("task", id.rawValue)
    }

    /// Any entity's current field values, or `nil` if the server never saw it.
    func entity(_ kind: String, _ id: String) -> [String: JSONValue]? {
        state.withLock { $0.registers[kind]?[id]?.mapValues(\.value) }
    }

    /// The stored register (value, clock, device) of one field.
    func register(_ kind: String, _ id: String, _ field: String) -> Register? {
        state.withLock { $0.registers[kind]?[id]?[field] }
    }

    /// Every op devices sent, in order, across all calls.
    var sentOps: [SyncOp] { state.withLock { $0.syncCalls.flatMap(\.ops) } }

    var taskIDs: Set<String> { state.withLock { Set(($0.registers["task"] ?? [:]).keys) } }

    /// Purges an entity as the server does (issue #299): removes its registers, and every
    /// later answer carries its purge marker.
    func purge(_ kind: String, _ id: String) {
        state.withLock { state in
            state.registers[kind]?[id] = nil
            state.purged.append((kind, id))
        }
    }

    /// Stores `task` as if another device had written it (all fields at `ts`).
    func seed(_ task: TaskItem, ts: Int64 = 1, device: String = "other-device") {
        let data = (try? JSONEncoder().encode(WireTask(task))) ?? Data()
        let wire = (try? JSONDecoder().decode([String: JSONValue].self, from: data)) ?? [:]
        for (key, value) in wire.sorted(by: { $0.key < $1.key }) where key != "id" {
            write("task", task.id.rawValue, key, value, ts: ts, device: device)
        }
        // WireTask omits occurrence facts carried by sync ops.
        if task.serverFacts.isSkipped {
            write(task.id, "skipped", .bool(true), ts: ts, device: device)
        }
    }

    /// Stores `task` as a repeating series with `rule`, as another device would, whose
    /// occurrences after its current one fall on `next` (issue #221).
    func seedSeries(_ task: TaskItem, rule: String = "every week", next: [CalendarDay], ts: Int64 = 1) {
        seed(task, ts: ts)
        write(task.id, "recurrence", .string(rule), ts: ts)
        update { $0.occurrenceDates[task.id.rawValue] = next.sorted() }
    }

    /// Changes one task field as another device would.
    func write(_ id: TaskID, _ field: String, _ value: JSONValue, ts: Int64, device: String = "other-device") {
        write("task", id.rawValue, field, value, ts: ts, device: device)
    }

    /// Changes one field of any entity as another device would.
    func write(
        _ entity: String, _ id: String, _ field: String, _ value: JSONValue, ts: Int64, device: String = "other-device"
    ) {
        let op = SyncOp(
            id: UUID().uuidString.lowercased(), entity: entity, entityId: id, field: field, value: value, ts: ts,
            device: device)
        state.withLock { state in
            state.seenOpIDs.insert(op.id)
            Self.store(op, in: &state)
        }
    }

    /// The server was restored from a backup that has nothing: data and log are gone and
    /// the generation changes.
    func restoreEmptyBackup(generation: String) {
        state.withLock { state in
            state.registers = [:]
            state.log = []
            state.seenOpIDs = []
            state.generation = generation
        }
    }

    // MARK: - HTTPTransport

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let path = request.url.path
        let network = state.withLock { state in
            state.requests.append("\(request.method.rawValue) \(path)")
            return state.network
        }
        switch network {
        case .up: break
        case .offline: throw URLError(.notConnectedToInternet)
        case .accessGate:
            return HTTPResponse(
                statusCode: 302,
                headers: [
                    "location": "https://team.cloudflareaccess.com/cdn-cgi/access/login",
                    "content-type": "text/html",
                ],
                url: request.url)
        }

        let segments = path.split(separator: "/").map(String.init)
        switch (request.method, path) {
        case (.post, "/api/v1/sync"):
            return try sync(request)
        case (.get, "/api/v1/health"):
            return health(request)
        case (.get, "/api/v1/maps/search"):
            return placeSearch(request)
        case (.get, "/api/v1/me"):
            return me(request)
        case (.post, "/api/v1/quick-add/parse"):
            return try quickAddParse(request)
        case (.post, _) where segments.count == 7 && segments[0...2] == ["api", "v1", "tasks"]
            && segments[4] == "occurrences":
            return try occurrenceAction(request, series: segments[3], date: segments[5], kind: segments[6])
        case (.get, _) where segments.count == 5 && segments[0...2] == ["api", "v1", "tasks"]
            && segments[4] == "occurrences":
            return try occurrences(request, series: segments[3])
        case (.get, _) where segments.count == 5 && segments[0...2] == ["api", "v1", "projects"]:
            let answer = state.withLock { state in
                segments[4] == "members" ? state.projectMembers[segments[3]] : state.projectHistory[segments[3]]
            }
            return answer.map { json(request, $0, status: 200) }
                ?? json(request, #"{"error":{"code":"not_found","message":"m"}}"#, status: 404)
        default:
            return json(request, #"{"error":{"code":"not_found","message":"m"}}"#, status: 404)
        }
    }

    private struct WireSyncRequest: Decodable {
        var device: String
        var cursor: Int64
        var ops: [SyncOp]
        var features: [String]?
    }

    private struct WireSyncResponse: Encodable {
        struct Rejection: Encodable {
            var id: String
            var reason: String
        }

        var applied: Int
        var duplicates: Int
        var ops: [SyncOp]
        var cursor: Int64
        var hasMore: Bool
        var serverTime: Int64
        var generation: String
        var rejected: [Rejection]
        var purged: [Purge] = []
        var memberships: [JSONValue]?

        struct Purge: Encodable {
            var entity: String
            var entityId: String
        }
    }

    private func sync(_ request: HTTPRequest) throws -> HTTPResponse {
        let body = request.body ?? Data()
        let decoded = try JSONDecoder().decode(WireSyncRequest.self, from: body)
        if let refusal = state.withLock({ $0.refuseRequests }) {
            let envelope = "{\"error\":{\"code\":\"" + refusal.code + "\",\"message\":\"m\"}}"
            return json(request, envelope, status: refusal.status)
        }
        let (response, drop) = state.withLock { state in
            state.syncCalls.append(
                SyncCall(
                    device: decoded.device, cursor: decoded.cursor, features: decoded.features ?? [],
                    ops: decoded.ops, rawBody: String(decoding: body, as: UTF8.self)))
            var applied = 0
            var duplicates = 0
            var rejected: [WireSyncResponse.Rejection] = []
            var refused: [SyncOp] = []
            for op in decoded.ops {
                if state.seenOpIDs.contains(op.id) {
                    duplicates += 1
                    continue
                }
                if let reason = state.refuse(op) {
                    rejected.append(.init(id: op.id, reason: reason))
                    refused.append(op)
                    continue
                }
                state.seenOpIDs.insert(op.id)
                applied += 1
                Self.store(op, in: &state)
            }
            // Pull: other devices' ops after the cursor, one page.
            var ops: [SyncOp] = []
            var cursor = min(decoded.cursor, Int64(state.log.count))
            var hasMore = false
            for op in state.log where (op.seq ?? 0) > decoded.cursor {
                if ops.count >= state.pageSize {
                    hasMore = true
                    break
                }
                cursor = op.seq ?? cursor
                if op.device != decoded.device { ops.append(op) }
            }
            if !hasMore { cursor = max(cursor, Int64(state.log.count)) }
            // The server's value of each refused field.
            for op in refused {
                guard let register = state.registers[op.entity]?[op.entityId]?[op.field],
                    !ops.contains(where: { $0.id == register.opID })
                else { continue }
                ops.append(
                    SyncOp(
                        id: register.opID, entity: op.entity, entityId: op.entityId, field: op.field,
                        value: register.value, ts: register.ts, device: register.device))
            }
            let response = WireSyncResponse(
                applied: applied, duplicates: duplicates, ops: ops, cursor: cursor, hasMore: hasMore,
                serverTime: state.serverTime, generation: state.generation, rejected: rejected,
                purged: state.purged.map { .init(entity: $0.entity, entityId: $0.entityId) },
                memberships: state.memberships)
            let drop = state.dropSyncResponses > 0
            if drop { state.dropSyncResponses -= 1 }
            return (response, drop)
        }
        if drop { throw URLError(.timedOut) }
        return json(request, String(decoding: try JSONEncoder().encode(response), as: UTF8.self))
    }

    /// `POST /api/v1/tasks/{id}/occurrences/{date}/complete|skip` (issue #221), as upstream
    /// internal/httpapi/occurrence_actions.go v1.15.0 answers it for a plain series (no
    /// rotation, no reminders), with the dates of ``State/occurrenceDates`` in
    /// place of the rule: the current occurrence is the series' due date; a completion
    /// writes the record `occ-<series>-<date>` (upstream derives its ID from the series and
    /// the date, as this server does with ``State/encryptsContent``) and moves the series' due,
    /// deadline and start date to the next date (assigned to the member of
    /// ``State/nextAssignees``, if any), or completes the series at its end; a skip
    /// only moves the series, unless it is one of ``State/habits``. A rule
    /// `every N days after completion` moves it to ``State/serverToday`` plus N instead. The
    /// ops are stamped with the device `server:boot` and a clock after every stored op, and
    /// logged like a sync write. Answers the record, or the series.
    private func occurrenceAction(_ request: HTTPRequest, series id: String, date: String, kind: String) throws
        -> HTTPResponse
    {
        struct Body: Decodable {
            var completedAt: Int64?

            enum CodingKeys: String, CodingKey {
                case completedAt = "completed_at"
            }
        }
        func refuse(_ status: Int, _ code: String) -> HTTPResponse {
            json(request, "{\"error\":{\"code\":\"" + code + "\",\"message\":\"m\"}}", status: status)
        }
        guard let day = CalendarDay(date), kind == "complete" || kind == "skip" else {
            return refuse(400, "invalid_input")
        }
        let isLost = state.withLock { state in
            guard state.loseNextOccurrenceRequest else { return false }
            state.loseNextOccurrenceRequest = false
            state.network = .offline
            return true
        }
        if isLost { throw URLError(.timedOut) }
        state.withLock { $0.occurrenceBodies.append(String(decoding: request.body ?? Data(), as: UTF8.self)) }
        let at = try request.body.map { try JSONDecoder().decode(Body.self, from: $0) }?.completedAt
        let outcome: (status: Int, code: String)? = state.withLock { state -> (Int, String)? in
            if let refusal = state.refuseOccurrences { return refusal }
            guard let series = state.registers["task"]?[id], (series["deleted_at"]?.value ?? .null) == .null else {
                return (404, "not_found")
            }
            guard case let .string(rule)? = series["recurrence"]?.value,
                (series["completed_at"]?.value ?? .null) == .null
            else { return (400, "not_recurring") }
            guard case let .object(due)? = series["due"]?.value, case let .string(dueDate)? = due["date"],
                let stored = CalendarDay(dueDate)
            else { return (400, "not_an_occurrence") }
            // "The current occurrence is the series' due date, or the next free date when
            // another device's record made the due date an exception" (issue #223).
            let taken = Self.records(of: id, in: state).map(\.date)
            let free = (state.occurrenceDates[id] ?? []).filter { $0 > stored && !taken.contains($0) }
            guard (taken.contains(stored) ? free.first : stored) == day else { return (400, "not_an_occurrence") }
            let next =
                Self.daysAfterCompletion(rule).map { state.serverToday.adding(days: $0) } ?? free.first { $0 > day }
            if kind == "skip", next == nil { return (400, "not_an_occurrence") }
            let ts = max(state.serverTime, (state.log.map(\.ts).max() ?? 0) + 1)
            let completedAt = JSONValue.number(Double(at ?? state.serverTime))
            var writes: [(String, String, JSONValue)] = []
            var answer = id
            if let next {
                var moved = due
                moved["date"] = .string(next.description)
                writes.append((id, "due", .object(moved)))
                let days = stored.days(until: next)
                if case let .string(deadline)? = series["deadline"]?.value, let old = CalendarDay(deadline) {
                    writes.append((id, "deadline", .string(old.adding(days: days).description)))
                }
                if case let .string(start)? = series["start"]?.value, let old = CalendarDay(start) {
                    writes.append((id, "start", .string(old.adding(days: days).description)))
                }
                if let assignee = state.nextAssignees[id] { writes.append((id, "assignee_id", .string(assignee))) }
            }
            if kind == "complete" || state.habits.contains(id) {
                if next != nil {
                    let record =
                        state.encryptsContent
                        ? TaskID.occurrenceRecord(of: TaskID(id), on: day).rawValue : "occ-\(id)-\(date)"
                    answer = record
                    let hasText = !state.encryptsContent || state.copiesSharedText
                    let text = hasText ? ["title", "description"] : []
                    for field in text + ["project_id", "priority", "labels", "position"] {
                        if let value = series[field]?.value { writes.append((record, field, value)) }
                    }
                    writes += [
                        (record, "created_at", completedAt), (record, "deleted_at", .null),
                        (record, "recurrence", .null), (record, "series_id", .string(id)),
                        (record, "occurrence_date", .string(date)), (record, "due", .object(due)),
                        (record, "completed_at", completedAt), (record, "completed_by", .string("user-1")),
                        (record, "skipped", .bool(kind == "skip")),
                    ]
                } else {
                    writes += [(id, "completed_at", completedAt), (id, "completed_by", .string("user-1"))]
                }
            }
            for (entity, field, value) in writes {
                let op = SyncOp(
                    id: UUID().uuidString.lowercased(), entity: "task", entityId: entity, field: field, value: value,
                    ts: ts, device: "server:boot")
                state.seenOpIDs.insert(op.id)
                Self.store(op, in: &state)
            }
            state.occurrenceAnswer = answer
            return nil
        }
        if let outcome {
            state.withLock { state in
                guard state.offlineAfterRefusedOccurrence, outcome.status == 400 else { return }
                state.network = .offline
            }
            return refuse(outcome.status, outcome.code)
        }
        let (answer, drop) = state.withLock { state -> (String, Bool) in
            let drop = state.dropOccurrenceResponses > 0
            if drop { state.dropOccurrenceResponses -= 1 }
            if drop, state.offlineAfterLostOccurrence { state.network = .offline }
            return (state.occurrenceAnswer, drop)
        }
        if drop { throw URLError(.timedOut) }
        var fields = entity("task", answer) ?? [:]
        fields["id"] = .string(answer)
        return json(request, String(decoding: try JSONEncoder().encode(fields), as: UTF8.self))
    }

    /// N of a rule `every N days after completion`, or `nil` for every other rule.
    private static func daysAfterCompletion(_ rule: String) -> Int? {
        let words = rule.split(separator: " ")
        guard words.count == 5, words[0] == "every", words[2...] == ["days", "after", "completion"] else { return nil }
        return Int(words[1])
    }

    /// The live records of `series` with the date each stands for (`occurrence_date`, or
    /// its due date) and its state (upstream internal/sync `RecordsOf`).
    private static func records(of series: String, in state: State)
        -> [(id: String, date: CalendarDay, state: String)]
    {
        (state.registers["task"] ?? [:]).compactMap { id, fields in
            guard id != series, fields["series_id"]?.value == .string(series),
                (fields["deleted_at"]?.value ?? .null) == .null
            else { return nil }
            var date: CalendarDay?
            if case let .string(day)? = fields["occurrence_date"]?.value { date = CalendarDay(day) }
            if date == nil, case let .object(due)? = fields["due"]?.value, case let .string(day)? = due["date"] {
                date = CalendarDay(day)
            }
            guard let date else { return nil }
            let completed = (fields["completed_at"]?.value ?? .null) != .null
            let skipped = fields["skipped"]?.value == .bool(true)
            return (id, date, !completed ? "open" : skipped ? "skipped" : "done")
        }.sorted { $0.id < $1.id }
    }

    /// `GET /api/v1/tasks/{id}/occurrences?from=…&to=…` (issue #223), as upstream
    /// internal/httpapi/occurrences.go v1.15.0 answers it, with the dates of
    /// ``State/occurrenceDates`` in place of the rule: the due date as `current` unless a
    /// record makes it an exception, the scripted dates after it as `projected` except those
    /// with a record, the records by the date they stand for, and past a split the dates of
    /// ``State/continuingPieces`` with that piece's `series_id`.
    private func occurrences(_ request: HTTPRequest, series id: String) throws -> HTTPResponse {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let answer: (status: Int, body: String) = state.withLock { state in
            state.occurrenceReads.append(query)
            guard let series = state.registers["task"]?[id], (series["deleted_at"]?.value ?? .null) == .null else {
                return (404, #"{"error":{"code":"not_found","message":"m"}}"#)
            }
            guard case let .string(rule)? = series["recurrence"]?.value,
                (series["completed_at"]?.value ?? .null) == .null,
                case let .object(due)? = series["due"]?.value, case let .string(date)? = due["date"],
                let stored = CalendarDay(date)
            else { return (400, #"{"error":{"code":"not_recurring","message":"m"}}"#) }
            guard let from = query["from"].flatMap(CalendarDay.init), let to = query["to"].flatMap(CalendarDay.init),
                from <= to, from.days(until: to) < 366
            else { return (400, #"{"error":{"code":"invalid_input","message":"m"}}"#) }
            let records = Self.records(of: id, in: state)
            let taken = Set(records.map(\.date))
            var list: [(CalendarDay, String, String)] = []
            if !taken.contains(stored) { list.append((stored, "current", id)) }
            for day in state.occurrenceDates[id] ?? [] where day > stored && !taken.contains(day) {
                list.append((day, "projected", id))
            }
            list += records.map { ($0.date, $0.state, id) }
            if let next = state.continuingPieces[id] { list += next.dates.map { ($0, "projected", next.piece) } }
            let entries = list.filter { $0.0 >= from && $0.0 <= to }.sorted { $0.0 < $1.0 }.map { day, state, series in
                "{\"date\":\"\(day)\",\"state\":\"\(state)\",\"series_id\":\"\(series)\"}"
            }
            let body =
                "{\"series_id\":\"\(id)\",\"rule\":\"\(rule)\",\"capped\":false,\"occurrences\":["
                + entries.joined(separator: ",") + "]}"
            return (200, body)
        }
        return json(request, answer.body, status: answer.status)
    }

    /// Applies `op` with the winner rule; a winner is logged with the next `seq`.
    private static func store(_ op: SyncOp, in state: inout State) {
        if let current = state.registers[op.entity]?[op.entityId]?[op.field],
            !(op.ts > current.ts || (op.ts == current.ts && op.device > current.device))
        {
            return
        }
        state.registers[op.entity, default: [:]][op.entityId, default: [:]][op.field] = Register(
            opID: op.id, value: op.value, ts: op.ts, device: op.device)
        var logged = op
        logged.seq = Int64(state.log.count + 1)
        state.log.append(logged)
    }

    /// `GET /api/v1/maps/search?q=…&lang=…&limit=…` (upstream docs/api.md v1.15.0, "Maps"):
    /// `{results: [...]}`, or the scripted error.
    private func placeSearch(_ request: HTTPRequest) -> HTTPResponse {
        let items = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        let (places, error) = state.withLock { state in
            state.placeSearches.append(query)
            return (state.places, state.placeSearchError)
        }
        if let error {
            return json(request, #"{"error":{"code":"\#(error.code)","message":"m"}}"#, status: error.status)
        }
        return json(request, #"{"results":\#(places)}"#)
    }

    /// `GET /api/v1/health` (upstream docs/api.md v1.15.0): status and the reported version.
    private func health(_ request: HTTPRequest) -> HTTPResponse {
        let (version, hasRoute) = state.withLock { ($0.healthVersion, $0.hasHealthRoute) }
        guard hasRoute else { return json(request, #"{"error":{"code":"not_found","message":"m"}}"#, status: 404) }
        let reported = version.map { #""version":"\#($0)","# } ?? ""
        return json(request, #"{"status":"ok",\#(reported)"app_sign_in":true,"app_sso":false}"#)
    }

    private func me(_ request: HTTPRequest) -> HTTPResponse {
        let (id, error) = state.withLock { ($0.meUserID, $0.meError) }
        if let error {
            return json(request, #"{"error":{"code":"\#(error.code)","message":"m"}}"#, status: error.status)
        }
        let user = id.map { #"{"id":"\#($0)","name":"Robin"}"# } ?? #"{"name":"Robin"}"#
        return json(request, #"{"user":\#(user),"auth":{"method":"token","scope":"full"}}"#)
    }

    /// `POST /api/v1/quick-add/parse` (upstream docs/api.md v1.15.0, "Quick-add parse"): the
    /// scripted answer, or the scripted error.
    private func quickAddParse(_ request: HTTPRequest) throws -> HTTPResponse {
        let body = try JSONDecoder().decode([String: String].self, from: request.body ?? Data())
        let (answer, error) = state.withLock { state in
            state.quickAddParses.append(body)
            return (state.quickAddAnswer, state.quickAddParseError)
        }
        if let error {
            return json(request, #"{"error":{"code":"\#(error.code)","message":"m"}}"#, status: error.status)
        }
        return json(request, answer)
    }

    private func json(_ request: HTTPRequest, _ body: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(
            statusCode: status, headers: ["content-type": "application/json; charset=utf-8"], body: Data(body.utf8),
            url: request.url)
    }
}
