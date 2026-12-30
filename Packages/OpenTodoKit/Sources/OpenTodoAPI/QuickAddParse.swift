import Foundation
import OpenTodoModel

/// The answer of `POST /api/v1/quick-add/parse` (issue #313): how the server reads one
/// quick-add line, `{title, fields, chips, unmatched, origin}` (upstream
/// internal/httpapi/quickadd.go v1.15.0, `parseResponse`; docs/api.md, "Quick-add parse";
/// pinned openapi.yaml `postQuickAddParse`). Nothing is written by the route.
///
/// Only what this client maps is decoded; every other member of `fields` (`start`,
/// `evening`, `day_part`, `energy`, `labels`, `estimate_minutes`,
/// `spent_minutes`, `reminders`, `links`, `sector`) and `origin` are ignored. A member of
/// `fields` that has an unexpected type is treated as absent, so one odd field never hides
/// the rest; a body without `title`, `fields` or `chips` is a contract failure.
public struct QuickAddParseAnswer: Hashable, Sendable, Decodable {
    /// The line without what was recognised, runs of spaces collapsed; `""` when nothing
    /// else is left.
    public var title: String
    /// What the line sets, in the form `POST /api/v1/tasks` takes.
    public var fields: Fields
    /// The preview chips, in line order, with the part of the line each comes from.
    public var chips: [Chip]
    /// The `#name` tokens that didn't set the project; they stay in ``title``. A project can still have that name:
    /// of several, the server takes the first (docs/server-contract.md, "Quick-add parse").
    public var unmatched: [String]

    /// The members of `fields` this client reads.
    public struct Fields: Hashable, Sendable, Decodable {
        /// `due`: `{date, time?}`, floating (no `tz`).
        public var due: Due?
        public var deadline: CalendarDay?
        /// `priority`: 1 (highest) to 4.
        public var priority: Int?
        /// `project_id`: a project of the account the line names with `#name`.
        public var projectID: ProjectID?
        /// `recurrence`: the rule a repeat phrase sets, in the stored English form
        /// (`every monday`), already in the form a 1.0 client reads for ``due``.
        public var recurrence: String?

        public init(
            due: Due? = nil, deadline: CalendarDay? = nil, priority: Int? = nil,
            projectID: ProjectID? = nil, recurrence: String? = nil
        ) {
            self.due = due
            self.deadline = deadline
            self.priority = priority
            self.projectID = projectID
            self.recurrence = recurrence
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let wire = try? container.decodeIfPresent(WireDue.self, forKey: .due),
                let date = CalendarDay(wire.date)
            {
                let time = wire.time.flatMap(WallTime.init)
                due = wire.time != nil && time == nil ? nil : Due(date: date, time: time)
            }
            if let day = try? container.decode(String.self, forKey: .deadline) {
                deadline = CalendarDay(day)
            }
            if let level = try? container.decodeIfPresent(Int.self, forKey: .priority), (1...4).contains(level) {
                priority = level
            }
            if let id = try? container.decodeIfPresent(String.self, forKey: .projectID), !id.isEmpty {
                projectID = ProjectID(id)
            }
            if let rule = try? container.decodeIfPresent(String.self, forKey: .recurrence), !rule.isEmpty {
                recurrence = rule
            }
        }

        private struct WireDue: Decodable {
            var date: String
            var time: String?
        }

        private enum CodingKeys: String, CodingKey {
            case due, deadline, priority, recurrence
            case projectID = "project_id"
        }
    }

    /// One preview chip: its kind, its text in the account's language, and the part of the
    /// line it comes from, `start..<end` in **UTF-16 code units** ("like a browser's
    /// string", upstream `utf16Index`).
    public struct Chip: Hashable, Sendable, Decodable {
        /// `due`, `deadline`, `evening`, `daypart`, `energy`, `someday`, `sector`,
        /// `project`, `label`, `priority`, `estimate`, `recurrence`, `reminder`, `link` or
        /// `unmatched`; kept as sent, so a newer kind is simply not mapped.
        public var kind: String
        public var text: String
        public var start: Int
        public var end: Int

        public init(kind: String, text: String, start: Int, end: Int) {
            self.kind = kind
            self.text = text
            self.start = start
            self.end = end
        }
    }

    public init(title: String, fields: Fields = Fields(), chips: [Chip] = [], unmatched: [String] = []) {
        self.title = title
        self.fields = fields
        self.chips = chips
        self.unmatched = unmatched
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        fields = try container.decode(Fields.self, forKey: .fields)
        chips = try container.decode(LenientChips.self, forKey: .chips).chips
        unmatched = (try? container.decodeIfPresent([String].self, forKey: .unmatched)) ?? []
    }

    private enum CodingKeys: String, CodingKey { case title, fields, chips, unmatched }

    /// The chips array; a chip that does not decode is skipped.
    private struct LenientChips: Decodable {
        var chips: [Chip] = []

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            while !container.isAtEnd {
                if let chip = try? container.decode(Chip.self) {
                    chips.append(chip)
                } else {
                    _ = try? container.decode(Skipped.self)
                }
            }
        }

        private struct Skipped: Decodable {}
    }
}

extension OpenTodoClient {
    /// The longest line the route reads, in characters (upstream `parseMaxLine`); a longer
    /// one is refused with `400 invalid_input`, so it is not sent.
    public static let quickAddParseMaxLine = 2_000

    /// `POST /api/v1/quick-add/parse` `{line, today, now}` (issue #313): how the server
    /// reads `line` with the account's quick-add languages, date order, week start,
    /// projects and labels. `today` and `now` are the device's date and wall time, which
    /// "win over the server's clock" (upstream docs/api.md v1.15.0, "Quick-add parse").
    /// `url` and `day_parts` are not sent: without `day_parts` the account's Day parts
    /// preference decides, "so a client that leaves it out reads lines like the app".
    ///
    /// A read route ("writes nothing, so a `read` token may call it"), limited to 60
    /// requests a minute per account (`429 rate_limited`). Not retried: typing asks again.
    ///
    /// - Throws: ``OpenTodoRefusal`` `invalid_input` (400); ``AppError/rateLimited(retryAfter:)``;
    ///   the rest of the taxonomy (a redirect to Cloudflare Access is `accessGate` or
    ///   `accessExpired`, never followed).
    public func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws -> QuickAddParseAnswer {
        let body = ["line": line, "today": today.description, "now": now.description]
        return try await send(
            Endpoint(
                method: .post, path: "/api/v1/quick-add/parse", body: try Self.encode(body), safeToRetry: false,
                acceptLanguage: preferredLanguage
            ) { response in
                do {
                    return try JSONDecoder().decode(QuickAddParseAnswer.self, from: response.body)
                } catch {
                    throw AppError.contract()
                }
            })
    }
}
