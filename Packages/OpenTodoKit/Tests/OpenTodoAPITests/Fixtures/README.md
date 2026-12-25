# OpenTodoAPI test fixtures

HTTP responses replayed by the OpenTodoAPI tests through a stub transport. Each fixture is a pair:

- `<name>.headers`: the status line and the header fields as `curl -i` prints them (`HTTP/2 302`, then `name: value` lines, then a blank line).
- `<name>.body`: the body, byte for byte.

**Nothing here may contain a real hostname, token, cookie, `CF_Authorization` value, Access team name or task.** Placeholders: `opentodo.example.com` or `todo.example.test` (the server), `example-team` (the Access team), `<redacted>` (secret or signed values), `<ray>` or `0000000000000000-AAA` (cf-ray IDs).

## Recorded (sanitised)

| Fixture | What | Source |
|---|---|---|
| `access-gate` | Cloudflare Access answering an unauthenticated `GET /api/v1/tasks`: `302` to `example-team.cloudflareaccess.com/cdn-cgi/access/login/…` with `www-authenticate: Cloudflare-Access resource_metadata=…` and a Cloudflare HTML body | Recorded from the real test server on 2026-12-07 and sanitised before it entered the repository |
| `access-gate-same-host` | Cloudflare Access answering an unauthenticated `GET /api/v1/health` (the same shape on every path, `/healthz` and `/api/v1/openapi.json` included): `302` to the **same host** under `/cdn-cgi/access/login/<host>?kid=…&meta=…&redirect_url=<path>`, `content-type: text/html`, `cache-control: private, max-age=0, no-store, …`, `www-authenticate: Cloudflare-Access resource_metadata=…`, no `cf-mitigated` | Header shape from a probe of the real test server without credentials (WP-21, 2026-12-07), sanitised: host `todo.example.test`, `kid` and `meta` replaced. The body was not recorded; it is Cloudflare's standard `302 Found` page from `access-gate` |

## Generated from upstream

| Fixture | What | Source |
|---|---|---|
| `quick-add-parse-v1.15.0.json` | Answers of `POST /api/v1/quick-add/parse` (issue #313): each entry has the account's interface `language`, the `line`, the `today` and `now` sent, and the `answer` as the route writes it (indented for reading) | Produced by upstream OpenTodo v1.15.0's own route code (`parseLine` in `internal/httpapi/quickadd.go`, the function the handler and upstream's shared-vector test call) run in a throwaway Go test against a made-up account: projects "Work" (`00000000-0000-4000-8000-00000000000a`) and "Home" (`…000b`), week starting Monday, no labels, day parts off. Every line is invented. Issue #349 adds three HTTP recordings from a throwaway v1.15.0 server: `tomorrow 3pm p1 #Work`, `jeden Montag` and `Review p4`. The requests used the indicated Accept-Language and the recorded project ID was replaced with the fixture ID above. |
| `quick-add-parse-v1.25.1.json` | 38 answers of `POST /api/v1/quick-add/parse` about `#names` (issue #81): lines with several of them, names of several words, with a mark in them or behind them. Each entry has the account's `language`, the server's projects with their IDs (`serverProjects`), the `line`, the `today` and `now` sent (23 December 2026, 09:30), and the `answer` | Recorded on 25 December 2026 from an upstream v1.25.1 server on 127.0.0.1 with throwaway accounts and invented projects. The recorded project IDs were replaced with the fixed ones here; nothing else was changed. The requests were sent by a script with the client's route, body and headers, not by the app. |

## Synthetic

Every file named `synthetic-*` is **invented**, built from the documented detection signals in [docs/cloudflare.md](../../../../../docs/cloudflare.md) ("Detection signals") and [docs/server-contract.md](../../../../../docs/server-contract.md) (sections 2 and 7). They are not recordings. WP-05 records the real responses for each case on a real device; replace or add to these then, and update the table above.

| Fixture | Signal it stands for | Expected classification |
|---|---|---|
| `synthetic-tunnel-1033` | 530 with Cloudflare's plain-text `error code: 1033` (no healthy tunnel connector) | `tunnelUnavailable` |
| `synthetic-tunnel-1033-html` | The same as Cloudflare's HTML error page | `tunnelUnavailable` |
| `synthetic-bad-gateway-502` | 502 with a Cloudflare HTML error page | `tunnelUnavailable` |
| `synthetic-edge-timeout-524` | 524 from the edge (origin took longer than 125 s) | `timeout` |
| `synthetic-access-gate-401` | 401 with `WWW-Authenticate: Cloudflare-Access …` | `accessGate` / `accessExpired` |
| `synthetic-access-login-200` | The Access login page (HTML) where JSON was expected | `accessGate` |
| `synthetic-access-denied-403` | 403 HTML from Access, no OpenTodo JSON | `accessDenied` |
| `synthetic-challenge-403` | 403 with `cf-mitigated: challenge` and a challenge page | `challenge` |
| `synthetic-opentodo-401` | OpenTodo's JSON 401 through the tunnel (`server: cloudflare` and `cf-ray` present, as observed on the public demo) | `unauthorized` / `expired` |
| `synthetic-opentodo-403-scope` | OpenTodo 403 `insufficient_scope` | `OpenTodoRefusal` |
| `synthetic-opentodo-404` | OpenTodo 404 `not_found` | `OpenTodoRefusal` |
| `synthetic-opentodo-429` | OpenTodo 429 `rate_limited` with `Retry-After: 30` | `rateLimited(retryAfter: 30)` |
| `synthetic-opentodo-503-busy` | OpenTodo 503 `busy` through the tunnel | `server(503)`, not `tunnelUnavailable` |
| `synthetic-opentodo-500` | OpenTodo 500 `internal` | `server(500)` |
| `synthetic-health-200` | `GET /api/v1/health` | success, version `1.15.0` |
| `synthetic-tasks-200` | `GET /api/v1/tasks` with unknown fields and an out-of-range priority | success; unknown fields ignored |
