# Server contract

What the OpenTodo server actually provides, taken from upstream documentation and source, so that client code depends on facts and not on assumptions. Owner of this document: WP-04 (issue #4).

**Status.** Researched from upstream at release **v1.16.0** (the latest published release on 2026-12-07). The OpenAPI schema for the tested baseline **v1.15.0** is pinned in `Packages/OpenTodoKit/Sources/OpenTodoAPI/openapi.yaml`; see [Pinning procedure](#pinning-procedure). Facts below cite v1.16.0 where they were researched there; the only difference that matters to this client is that 1.16.0 adds `billable`, `billing_text` and `no_next_action`, which a v1.15.0 server does not send. A comparison of v1.15.0 with **v1.20.0** (issue #25, 2026-12-14) is recorded in [OpenTodo 1.20.0 compatibility check](#opentodo-1200-compatibility-check-issue-25); it changes neither the pinned schema nor the tested version. Every fact names its source. Anything not verified says **unknown** and who can answer: **owner** (the person running our server), **server** (a check against the owner's server or the test account, WP-05), or **upstream** (the OpenTodo maintainers).

**Within 1.x everything below only grows.** Routes, fields, error codes and op fields are added, never removed or changed; clients must ignore unknown fields and unknown values of open enumerations [STAB]. A field documented here can be missing on an older 1.x server.

## Sources

All upstream files are cited at tag `v1.16.0` = commit `ad5aee2d689bd4cb83c6b071a3ea7cb7a8167df7` (commit from the GitHub release page; the file `docs/openapi.json` fetched by that SHA is byte-identical to the one fetched by the tag). Raw URL pattern: `https://raw.githubusercontent.com/OpenTodoApp/OpenTodo/v1.16.0/<path>`. Retrieved 2026-12-07.

| Key | Source |
|---|---|
| [API] | `docs/api.md` (HTTP API reference) |
| [SYNC] | `docs/sync.md` (sync protocol). Byte-identical at `v1.15.0`; rendered at https://open-todo.app/developers/docs/sync/ ("Updated 4 December 2026") |
| [CLIENT] | `docs/build-a-client.md`; rendered at https://open-todo.app/docs/build-a-client/ (page labelled v1.15.0) |
| [STAB] | `docs/stability.md` |
| [OAS] | `docs/openapi.json` and the release asset `openapi.json` of `v1.16.0` |
| [SURF] | `internal/httpapi/testdata/v1_surface.json` (the recorded v1 surface: routes, error codes, op schema) |
| [CL] | `CHANGELOG.md` |
| [TODAY] | `docs/today-and-upcoming.md` |
| [DATES] | `docs/dates-and-times.md` |
| [DEFER] | `docs/deadlines-and-start-dates.md` |
| [SEARCH] | `docs/search.md` |
| [FILT] | `docs/filters.md` |
| [IOS] | `docs/ios-app.md` (the official iPhone app) |
| [IDS] | `web/src/lib/ids.ts` (deterministic ids) |
| [RELAY] | `internal/pushrelay/protocol.go`, `internal/pushrelay/apns.go`, `internal/pushrelay/relay.go` |
| [BUILD] | `Makefile`, `Dockerfile`, `cmd/opentodo/main.go` (how the version string is set) |
| [TAGS] | https://github.com/OpenTodoApp/OpenTodo/tags and `/releases` (read 2026-12-07), plus raw fetches per tag |
| [DEV] | https://open-todo.app/developers/build/ (retrieved 2026-12-07; footer "OpenTodo v1.15.0") |
| [CLONE] | Read-only clone of the upstream repository at `v1.17.0` (`cb359c32`), used for the full tag list and the v1.16.0 → v1.17.0 diff |
| [V120] | Read-only clone of the public upstream repository at `v1.20.0` (commit `2d73ff89ad5b97f15e5a04057fdcf37ff2cc4600`) and at `v1.15.0`, plus the release assets `openapi.json` of both tags, read 2026-12-14 for the [OpenTodo 1.20.0 compatibility check](#opentodo-1200-compatibility-check-issue-25). Not the source of the pinned schema. |
| [DEMO] | Live `GET https://demo.open-todo.app/api/v1/health` and an unauthenticated `GET /api/v1/tasks` against the public upstream demo, 2026-12-07. Not our server. |

---

## 1. Server version

### Reading it at runtime

| Where | What it returns | Auth | Since |
|---|---|---|---|
| `GET /api/v1/health` | `{"status":"ok","version":"…","app_sign_in":bool,"app_sso":bool}`; 503 `unhealthy` when the database is down | none | 1.1.0 [CL] |
| `GET /healthz` | same body | none | before 1.0 |
| `GET /api/v1/auth/status` | includes `version` | none | [API] |
| `GET /api/v1/openapi.json` | OpenAPI 3.1 description; its `info.version` "is the server's version" | none | 1.6.0 [CL] |

Sources: [API] "Health and authentication" table and "OpenAPI description"; [CL] 1.1.0 and 1.6.0.

- **Recommended probe:** `GET /api/v1/health` first, then `/healthz` for servers older than 1.1.0. This is what the official apps do [CL 1.1.0]. Both are unauthenticated, so they also work before sign-in and are the natural first request of the sign-in probe (cloudflare.md).
- **Format of `version`.** The binary reports whatever was injected at build time (`-X main.version=…`, default `"dev"`) [BUILD]. The Dockerfile passes `VERSION` (a `v*` tag for releases) and reports `dev+<commit>` for untagged builds [BUILD]. The release asset `openapi.json` has `info.version` `"1.16.0"` (no `v`) [OAS], while `docs/openapi.json` in the repository says `"0.0.0-dev"` [OAS]. The public demo reports `"version":"dev"` [DEMO]. **So the client must parse leniently:** strip a leading `v`, accept `X.Y.Z`, and treat `dev`, `dev+…` or anything unparsable as "unknown version". Whether a release image reports `v1.16.0` or `1.16.0` in `/api/v1/health` is **unknown → server** (owner runs `curl https://<host>/api/v1/health`).
- **`minClientVersion`** in `/api/v1/me` and `/api/v1/auth/status` is **not** an app version gate. It is an integer (`1`) tied to end-to-end encryption [API "End-to-end encryption"].
- **No version handshake in sync.** "There is no capability query or version handshake"; protocol additions are negotiated one-way with the `features` array [CLIENT "Send the right features"].

### Release history

Tags are named `vX.Y.Z` (a fetch by `X.Y.Z` without `v` returns 404) [TAGS].

| Version | Date | Notes [CL], [TAGS] | `docs/openapi.json` in tag |
|---|---|---|---|
| v1.20.0 | 2026-12-12 | Commit `2d73ff89ad5b97f15e5a04057fdcf37ff2cc4600`. "A security release: please upgrade": removing someone from a workspace also ends their access to its sub-projects; a deactivated account stops writing. Additive: comment `note_id`, `anchor`, `resolved_at`; note `shelved_at`; the personal `resurface` record; the `presence` event on the live stream. "No migration, no new setting or variable" [CL 1.20.0]. Compared with v1.15.0 in [OpenTodo 1.20.0 compatibility check](#opentodo-1200-compatibility-check-issue-25) [V120]. | yes |
| v1.19.0 | 2026-12-12 | Tagged (commit `973a43a07df4c207c5cb08083a4317e90320ac21`, "Prepare 1.19.0") and not published: no release asset, and the CHANGELOG at `v1.20.0` has no 1.19.0 section (the one at this tag became 1.20.0's) [V120]. | yes |
| v1.18.0 | 2026-12-10 | Commit `d7d46dcfac423f43acce8ed7cc0421d5f45e7d15`. Goals (entities `goal`, `goal_link`, `goal_metric_entry`); agent accounts (a member's `kind` is `"agent"`); `time_format` on `GET /api/v1/me` [CL 1.18.0], [V120]. | yes |
| v1.17.2 | 2026-12-07 | Commit `3e627c7865341bb4361f71cee3c61be1213b22fb`. The first published 1.17: "1.17.0 and 1.17.1 were tagged but never published" [CL 1.17.2]. `v1.17.1` names the same commit as `v1.17.0` [V120]. | yes |
| v1.17.0 | 2026-12-07 | Tagged today (commit `cb359c322e0dd0b34288ae7feefcf126c144c80c`, = `main`); no release notes and no CHANGELOG section yet (changes sit in `changelog.d/`). Not "Latest" when checked. Additive: task `request_status`, `requester`; project `desk`; label `hidden_props`; new entity `form` (service desks); Inbox sections; sharing with sub-projects. `docs/sync.md` unchanged from v1.16.0 [CLONE]. | yes |
| v1.16.0 | 2026-12-04 | **Latest release** on 2026-12-07. Billable tasks (`billable`, `billing_text`; project `billable`, `no_next_action`). | yes |
| v1.15.0 | 2026-12-04 | UI simplification, "nothing stored changes". | yes |
| v1.14.0 | 2026-12-03 | REST/MCP note replacement refused with `note_ahead`. | yes |
| v1.13.3 | 2026-12-02 | First published 1.13; 1.13.0–1.13.2 tagged, never published. | yes |
| v1.12.0 | 2026-11-29 | In the CHANGELOG and on the website, but **no `v1.12.0` tag exists** (not on the tags page, raw fetch 404, absent from the tag list of a full clone [CLONE]). Adds `/api/v1/push/apple` (off by default). | n/a |
| v1.11.0 | 2026-11-28 | | yes |
| v1.10.3, v1.10.2, v1.10.1 | 2026-11-26/27 | 1.10.0 tagged, not published. | yes |
| v1.9.0 | 2026-11-26 | 1.8.0 prepared, never published (tag exists). | yes |
| v1.7.0 | 2026-11-23 | | yes |
| v1.6.0 | 2026-11-21 | **OpenAPI served at `/api/v1/openapi.json` and attached to releases**; "build your own client" guide; sync `invalid_ops` feature. | yes (first) |
| v1.5.0 | 2026-11-15 | Workspace-limited tokens (`token_restricted`). | no |
| v1.4.2, v1.4.1, v1.4.0 | 2026-11-10 | App sign-in (PKCE) server side. | no |
| v1.3.0, v1.2.0, v1.1.1, v1.1.0 | 2026-11-07/09 | 1.1.0 adds `/api/v1/health`. | no |
| v1.0.0 | 2026-11-07 | Stability promise starts [STAB]. Also `v1.0.0-rc.1`. | no |
| 0.1.0 … 0.24.0 | 2026-10-11 … 11-06 | Pre-1.0 (also `0.3.1-rc.1`). | no |

The website's developer page still says the OpenAPI file is served "from the next release … not in a release yet" [DEV]; that is stale: [API] and [CL 1.6.0] say it is served, and release assets exist for v1.6.0, v1.11.0, v1.13.3, v1.14.0, v1.15.0 and v1.16.0 (each with `info.version` equal to the tag without `v`). Checked 2026-12-14: v1.17.2, v1.18.0 and v1.20.0 have the asset as well; v1.17.0, v1.17.1 and v1.19.0 have none (404) [V120].

### Proposed minimum supported version

**The minimum supported version and the tested baseline are separate decisions.**

- 1.6.0 is the first release that serves `/api/v1/openapi.json` and attaches `openapi.json` to the release, which this project builds its API layer from (architecture.md) [CL 1.6.0].
- 1.6.0 adds the sync feature `invalid_ops` (one unacceptable op is refused alone instead of failing the whole batch with 400) [SYNC "Exchange"; absent from `docs/sync.md` at v1.0.0, present at v1.6.0].
- The core task, project, section and label op fields the client needs are unchanged since 1.0.0; 1.6.0 added only habit fields and `flow_mode`, 1.16.0 only `billable`/`billing_text`/`no_next_action` [SURF at v1.0.0, v1.6.0, v1.11.0, v1.16.0].
- Because 1.x only grows, a client built against version N works with any server ≥ N; against a server between the floor and N it must tolerate missing fields [STAB, OAS info.description].

**Decided:** **v1.15.0** is the tested baseline. The floor stays **1.6.0** (lead).

**Version visibility in 1.25.1.** The server [returns an empty version to
anonymous callers](https://github.com/OpenTodoApp/OpenTodo/blob/v1.25.1/internal/httpapi/health_test.go).
Initial discovery stays anonymous. Before acting on an encrypted series, the
verified account session requests health with its own credentials. If the
server still gives no usable version, the action stops before modifying the
series.

**When Dayline checks (#31).** Sign-in probes the server. Each live account also checks `GET /api/v1/health` before its first sync exchange, after the network returns or a run loses contact, and before replaying data after a server restore. A missing health route or a version below 1.6.0 pauses sync. An unversioned build such as `dev` can still sync. After updating the server, choose Retry or Sync Now. See [sync triggers](architecture.md#sync-triggers-and-background-sync-issue-156) for the failure and recovery rules.

**Checked against v1.20.0 (issue #25, 2026-12-14):** both stay as they are. The comparison found nothing the client needs that a server from 1.6.0 on lacks, and the later local checks cover only part of the compatibility matrix. Dayline still reports 1.20.0 as "newer than tested". Updating the tested version would leave the minimum unchanged ([OpenTodo 1.20.0 compatibility check](#opentodo-1200-compatibility-check-issue-25), "Result").

### Pinning procedure

The schema exists per tag as **JSON**, not YAML: `docs/openapi.json` (OpenAPI `3.1.1`, about 1.8 MB, 311 paths, 438 operations, every operation has an `operationId`) [OAS]. Fetch it for the installed version `X.Y.Z` (≥ 1.6.0) in this order of preference:

```sh
V=1.15.0   # version to pin, without "v"

# 1. Release asset: the exact file the release shipped; info.version is "$V".
curl -fsSL -o openapi.json "https://github.com/OpenTodoApp/OpenTodo/releases/download/v$V/openapi.json"

# 2. Repository file at the tag (info.version reads "0.0.0-dev"; otherwise the same content).
curl -fsSL -o openapi.json "https://raw.githubusercontent.com/OpenTodoApp/OpenTodo/v$V/docs/openapi.json"

# 3. The owner's own server (authoritative for what is really installed; no sign-in needed).
curl -fsSL -o openapi.json "https://<server>/api/v1/openapi.json"

# Check it is the expected version.
python3 -c 'import json; print(json.load(open("openapi.json"))["info"]["version"])'
```

Then commit it as `Packages/OpenTodoKit/Sources/OpenTodoAPI/openapi.yaml` with a header comment naming the source URL, tag and commit. JSON is a subset of YAML 1.2, so the JSON body can follow the comment unchanged; converting to block YAML (`yq -P`) is optional. Never pin `main`.

**Pinned:** v1.15.0, release asset (source 1), tag commit `6a91a05adae766ba8caebf2f60a56ced726b0f70`, SHA-256 of the asset `46e1099b…2029024d` (full value in the file header). The body is the asset unchanged; `info.version` reads `1.15.0`. The file is excluded from the `OpenTodoAPI` target in `Package.swift` until a generator consumes it.

Notes for whoever wires up code generation:
- The schema covers 438 operations. The client needs only a few (see section 4); swift-openapi-generator's `filter` (by `operationId`, path or tag) keeps the generated code small. All needed operations carry `operationId`s such as `getHealth`, `getTasks`, `postTasks`, `patchTasksById`, `deleteTasksById`, `getProjects`, `postSync` [OAS].
- Whether the generator accepts `"openapi": "3.1.1"` and this file size is **unknown → verify in the WP that adds the generator**.
- `/api/v1/sync` op payloads are only described as an envelope; `value` is untyped. Follow [SYNC], not the generated `Op` type, for values [API "OpenAPI description", CLIENT "Before you start"]. At v1.16.0 the op schema requires `device, entity, entityId, field, id, ts, value` and no longer requires `actor`/`seq` (fixed in 1.6.0 [CL]); the corresponding "open question 2" in [CLIENT] is stale.
- `GET /api/v1/tasks` in the OpenAPI file lists no query parameters, although [API] documents `project_id`, `include_deleted`, `completed_after`, `completed_before` and `timezone`. Hand-add them if needed.

---

## 2. Auth

- **Header:** `Authorization: Bearer <secret>` on every request. Responses are JSON. Do not follow redirects while the token is attached [CLIENT "Send authenticated requests"]. A token in a query string is not accepted [CLIENT "Never leak the token"].
- **Secret format:** starts with `ot_`; a token limited to workspaces starts with `otw_` [API "Token scopes"].
- **Creation:** the user creates it in **Settings → Integrations → API tokens → New token** (name + access) and pastes it [API "Authentication"]. Programmatic creation needs a cookie session (`POST /api/v1/auth/login` → `POST /api/v1/tokens` → `POST /api/v1/auth/logout`), plus `POST /api/v1/auth/mfa` with a second factor [API "How a non-browser client signs in"].
- **Expiry:** API tokens have no documented expiry (`GET /api/v1/tokens` lists `id, name, scope, createdAt, lastUsedAt`) [API]. They end when deleted (`DELETE /api/v1/tokens/{id}`); "Sign out everywhere" also ends tokens (its audit event counts `token_count`) [API "Audit log"]. A revoked token gets 401 [API "Credential introspection"].
- **Introspection:** `GET /api/v1/me` returns `auth: {method: "session"|"token", scope, token_id, token_name, …}` [API "Credential introspection"]. Use it after the user pastes a token to check the scope.

### Scopes

| Scope | Effect for this client | Source |
|---|---|---|
| `full` (default) | Everything the account can do except credential routes. **Required:** sync and all writes need it. | [API], [CLIENT "Choose the scope"] |
| `read` | Every write **and `/api/v1/sync` (any method)** → 403 `insufficient_scope`. | [API] |
| `agent` | Writes only on agent routes; `/api/v1/sync` refused. | [API] |
| `admin` | `full` plus credential routes; "should not be shipped to end users". | [CLIENT] |
| `app` | Official app only; acts as `full`. | [API] |
| workspace-limited (`otw_…`) | `/api/v1/sync`, export, history, activity and every account-wide route → 403 `token_restricted`. | [API "Tokens limited to workspaces"] |

So the sign-in screen must ask for a **Full** token covering **all workspaces**, and map `insufficient_scope` / `token_restricted` to a clear message ("this token can't sync; create a Full token").

### Pasted API token vs. the official app's sign-in

Upstream has two ways for a non-browser client to get a bearer credential. This project uses the first (architecture.md: "the user creates an API token … and pastes it").

| | Pasted API token (this app) | App sign-in, PKCE (official OpenTodo app only) |
|---|---|---|
| How | User creates a token in Settings and pastes it | `ASWebAuthenticationSession` opens `/app/sign-in?code_challenge=…&code_challenge_method=S256&state=…&device=…`; confirm redirects to the **fixed** `opentodo://signed-in?code=…&state=…`; code (single use, 60 s) is exchanged at `POST /api/v1/app/token` |
| Token | `ot_…`, scope chosen by the user (`full` needed), no documented expiry | `access_token` `ot_…`, scope `app` (acts as `full`), `expires_in: 3600`, rotating `refresh_token`; a reused refresh token revokes the whole grant |
| Advertised by | always | `GET /api/v1/health` → `"app_sign_in": true` |
| Ended by | `DELETE /api/v1/tokens/{id}`, Sign out everywhere | `POST /api/v1/app/sign-out`, revoking the app in Settings → Account, Sign out everywhere, password change/reset, deactivation |
| Since | before 1.0 | 1.4.0 [CL] |

Sources: [API "App sign-in"], [CL 1.4.0]. The upstream guide says third-party clients must not reuse the app sign-in or the `app` scope [CLIENT "Get a token"]; the callback scheme is fixed to `opentodo://`, which belongs to the official app (no parameter for another redirect URI is documented) [API]. A browser-based login would also have to pass Cloudflare Access first (see below).

### Session-only routes (bearer tokens are refused)

Routes whose policy is `session-only` accept only the `opentodo_session` cookie; a token gets 403 (`session_required` where documented) [OAS `x-opentodo-policy`, API "Error codes"]. At v1.16.0 these are:

| Area | Routes |
|---|---|
| Assistant (relevant to Ramble) | `POST /api/v1/assistant/turn`, `POST /api/v1/assistant/routine-draft`, `POST /api/v1/me/assistant/test` |
| iPhone push relay (relevant to WP-06) | `POST /api/v1/push/apple`, `GET /api/v1/push/apple/status`, `PUT /api/v1/push/apple/{id}/schedule`, `DELETE /api/v1/push/apple/{id}` |
| Device relay (E2EE) | `GET /api/v1/relay/devices`, `PUT`/`DELETE /api/v1/relay/devices/{device}`, `PUT`/`DELETE /api/v1/relay/devices/{device}/routines`, `GET /api/v1/relay/events`, `POST /api/v1/relay/answers/{id}` |
| Account | `POST /api/v1/me/sign-out-everywhere`, `POST`/`DELETE /api/v1/me/email`, `POST /api/v1/me/email/confirm`, `GET`/`POST /api/v1/me/mcp-consent`, `POST /api/v1/me/app-sign-in` |
| Other | `POST /api/v1/me/rules/runs/{run}/commit`, `POST /api/v1/me/rules/runs/{run}/fail`, calendar-sync OAuth callbacks, `POST /api/v1/backups/restore`, `DELETE /api/v1/backups/restore/safety-copies/{name}` |

In addition, *credential* routes (token creation, passkeys, second factor, user administration, …) refuse `full` tokens with 403 `insufficient_scope` [API "Token scopes"]; this app does not need them. Nothing the core task flows need (tasks, projects, sections, labels, sync, live events) is session-only.

### Cloudflare Access in front (decision D4 = mode B)

A user-configured local HTTP server uses the ordinary health and bearer-token routes directly. Dayline only supports Cloudflare Access over HTTPS (see [Authentication and access](architecture.md#authentication-and-access)).

The owner decided on **mode B, Access with interactive login** (cloudflare.md). Consequence for this contract: every request, including the unauthenticated `GET /api/v1/health` and `GET /api/v1/openapi.json`, needs the `cf-access-token` header first, unless the owner bypasses those paths in Access; the OpenTodo bearer token is sent in addition. The upstream iOS docs make the same point for their app: "let the wall bypass `/api/v1/health` and `/healthz`" [IOS]. Exact Access responses: WP-05.

### 401 and 403

| Status, `code` | Meaning | Client action [CLIENT "Handle 401 and 403 differently"] |
|---|---|---|
| 401 `unauthorized` | No credential, or revoked/invalid | Stop; ask for a new token. Not retryable. |
| 403 `insufficient_scope` | Token valid but too narrow | Explain scope |
| 403 `token_restricted` | Workspace-limited token on an account-wide route | Explain scope |
| 403 `forbidden` | Account or project role does not allow it | Show, keep data |
| 403 `bad_origin` | Cookie write from wrong origin (not relevant for bearer) | — |
| 403 `reauth_required` | Session-only step-up; tokens are not asked | — |
| 404 `not_found` | Also returned for ids you cannot see | Do not use to probe |

**Error body shape** (every API error): `{"error":{"code":"…","message":"…"}}`, some validation errors add `field`; branch on `code`, never on `message` [API top, CLIENT "Parse the error envelope"]. Example observed through Cloudflare [DEMO]:

```
HTTP/2 401
content-type: application/json; charset=utf-8
server: cloudflare
cf-ray: …
{"error":{"code":"unauthorized","message":"authentication required"}}
```

**Distinguishing OpenTodo from Cloudflare:** an OpenTodo error has `Content-Type: application/json` and a body that decodes as the envelope above. The demo's genuine OpenTodo 401 still carries `server: cloudflare` and `cf-ray` [DEMO], so **`cf-ray` alone does not mean "Cloudflare generated this"**. Classify by content type plus a successful envelope decode; HTML or an undecodable body on 401/403 is Cloudflare. No `WWW-Authenticate` header was sent [DEMO]. The exact Access responses remain WP-05's job (cloudflare.md).

---

## 3. Data model

### IDs

- An entity id is **1 to 64 characters** from ASCII letters, digits and `. _ : @ + = ~ -` (UUIDs, `me`, CalDAV UIDs); any other id makes the whole sync batch fail with 400 `invalid_op` [SYNC "Operation"]. Model ids as **opaque strings**, not as `Foundation.UUID`.
- Ids created by the server and by the web app are random UUIDs (examples are v4, `00000000-0000-4000-8000-…`) [OAS examples, IDS].
- Some ids are **derived**: `NameID(ns, name)` = first 16 bytes of `SHA-256(ns + ":" + name)` formatted as an RFC 9562 version 8 UUID (byte 6 high nibble `8`, byte 8 variant `10`) [IDS, SYNC "Recurring tasks"]. Used for occurrence records (`occurrence`, `seriesId:date`), split series (`series-split`), daily notes, habit tallies.
- Over REST, a create cannot carry a client id (`id` is not a request property [OAS `postTasks`]; unknown fields → 400 `invalid_input` [API "Behaviour notes"]). The `Idempotency-Key` header instead makes the server derive the id deterministically (section 4). Over sync, the **client chooses `entityId`** (section 5).

### Task fields

Authoritative op schema: [SURF] `ops.task` (51 fields at v1.16.0). REST representation: [API "Task fields"], [OAS `Task`]. Only `id` is required in responses [OAS]. Fields relevant to this client:

| Field | Type | Notes | Source |
|---|---|---|---|
| `id` | string | see IDs | [OAS] |
| `title` | string | content (encrypted on E2EE accounts) | [API] |
| `description` | string | note as Markdown, ≤ 64 KB | [API] |
| `notes_doc` | string | `""` or `"ydoc:v1:<base64>"` Yjs document, ≤ 256 KB; opaque | [API], [SYNC "Mergeable documents"] |
| `project_id` | string or null | `null` = no project | [API] |
| `parent_id` | string or null | subtask parent, any depth, same project | [API "Subtasks"] |
| `section_id` | string or null | section of the task's project | [API] |
| `priority` | integer 1–4 | **1 highest, 4 default** ("no priority" in UI); create without it → 4 | [API], [CLIENT], [FILT] |
| `due` | object or null | `{date:"YYYY-MM-DD", time?:"HH:MM", tz?:"Area/City"}`; see below | [API], [SYNC] |
| `deadline` | `"YYYY-MM-DD"` or null | must-finish day, separate from `due` | [API] |
| `start` | `null`, `"someday"` or `"YYYY-MM-DD"` | deferral / parked | [API] |
| `evening` | boolean | "This Evening" group in Today | [API] |
| `day_part` | `"morning"`, `"afternoon"` or null | part of the day; Evening stays `evening`, and a task's part is Evening when `evening` is set, else its `day_part`. An unknown value reads as none and is kept on the server (`U:openspec/specs/day-parts/spec.md#L8-L9`, `U:web/src/lib/dayParts.ts#L19` at v1.15.0). Modelled since WP-27c (#100), read and preserved. Set with `Command.setPartOfDay` since #166: "Every client SHALL set a part by writing `day_part` and `evening` together in one batch" (`U:openspec/specs/day-parts/spec.md#L9`) | [API] |
| `sector` | `"YYYY-Www"`, `"YYYY-MM"`, `"YYYY-Qn"` or null | planned period without a date; `W53` only in a year that has it, years 2000–2999; "A REST `null` SHALL be stored as empty", so `""` also means none (`U:openspec/specs/time-sectors/spec.md#L8-L14` at v1.15.0). Modelled since WP-27c (#100): a string this client cannot parse is kept as it came and still counts as a sector. Set and cleared with `Command.setSector` since #166; cleared as `""`, because sync refuses `null` (`checkSector` in `U:internal/sync/kinds.go` at v1.15.0); "One when at a time" (`U:openspec/specs/time-sectors/spec.md#L36-L37`) both ways | [API] |
| `labels` | string[] | **label ids**, replaced as a whole | [API], [SYNC "Task labels"] |
| `recurrence` | string or null | rule text, ≤ 200 chars, canonical form, server-validated | [API], [SYNC] |
| `series_id`, `occurrence_date`, `split_from`, `skipped`, `habit` | various | recurrence bookkeeping | [API] |
| `position` | number (double) | manual order; default = creation time (ms) | [API], [SYNC "Manual order"] |
| `completed_at` | unix ms or null | open ⇔ null | [API] |
| `completed_by` | string or null | | [API] |
| `deleted_at` | unix ms or null | tombstone | [API] |
| `created_at` | unix ms | server sets if missing | [API] |
| `estimate_minutes` | integer 1–10080 or null | | [API] |
| `assignee_id` | string (account id) or null | shared projects, or yourself in a personal scope: a current member of the task's shared project, or the author for a task in the Inbox or an unshared project; anything else is refused with `not_a_member` (`U:internal/sync/scope.go#L420-L467`, `U:docs/sync.md#L474` at v1.15.0). Modelled since #159, see [Teams](#teams-issue-159) | [API], [SYNC] |
| `blocked_by` | string[] | ≤ 50 task ids | [API] |
| `fields` | object | custom field values by definition id | [API] |
| `workspace_id` | string or null | the task's own workspace; absent or null = the account's default workspace; a task with a known project follows the project's (see [Workspaces](#workspaces-issue-196)). Modelled since #196: read, stored, preserved; written on a new Inbox task outside the default workspace and when a task leaves its project for the Inbox | [SURF], [SYNC] |
| `origin` | object or null, encrypted string for E2EE | Read-only in task detail (#113). The winning register supplies `kind`, `provider`, `id`, `url` and `title`. HTTP(S) links open. A link to another app opens only when `user_prefs.app_link_schemes` allows it, and after a confirmation on the device (#120, [app-links.md](app-links.md)). Other links remain text. | [API], [app links](https://github.com/OpenTodoApp/OpenTodo/blob/main/docs/app-links.md) |
| `location`, `energy`, `span`, `flow_mode`, `rotation`, `billable`, `billing_text`, `ical_extra`, `note_mentions`, `habit_*`, `tiny`, `sample` | various | not needed for v1 of this client; keep and ignore | [SURF], [API] |

REST reads add `body_version` (string `"<ts>:<device>"`, `"0"` for none) and `appends` [API "Body version", OAS `getTasks`].

**Timestamps** are Unix **milliseconds** as JSON numbers [OAS info.description, API].

**Dayline 1.0 encryption safeguards (issue #32).** Verified against the [OpenTodo 1.20 API](https://github.com/OpenTodoApp/OpenTodo/blob/v1.20.0/docs/api.md#end-to-end-encryption), its [field list and envelopes](https://github.com/OpenTodoApp/OpenTodo/blob/v1.20.0/docs/e2ee.md) and the pinned OpenAPI schema for `GET /api/v1/me`. There are two independent signals.

- **Account.** The authenticated response's `encryption.enabled` tells us whether to explain the limitation before finishing sign-in. A missing or malformed flag is unknown. Neither `keyVersion` nor `minClientVersion` grants permission to edit a field. Shared projects use plaintext even when personal content is encrypted. The answer at sign-in can go stale and is never used to turn off field protection.
- **Stored value.** A title, description, project name, section name or label name beginning with `enc:v1:` or `enc:v2:` is opaque to Dayline. Treat any `enc:v<digits>:` prefix the same way, even with an empty or damaged payload, offline, or when the account flag is absent or false. Show a placeholder and preserve the original bytes. Dates and priority remain readable.

Dayline 1.0 has no account key. Use the unlocked web app for personal content in that version. See [scope copies](#deleting-a-shared-project-and-moving-tasks-across-scopes-issue-334) below for the shared-project boundary.

**Dayline 1.1 development ([#81](https://github.com/OpenTodoApp/dayline-todo/issues/81)).** The verified profile selects the account transport. After local unlock, the encrypted transport reads v1 and v2 envelopes and writes v1 personal content. Unreadable protected fields block the exchange. Unknown fields stay intact. Shared writes require [verified scope and intent](encrypted-shared-intent.md). Ordinary clients recheck the profile before sending changes. See the [upgrade and interoperability checks](1.1-development.md#encrypted-accounts).

### Due date, time and time zone

- `due` is **floating by default**: a calendar date and an optional wall-clock time that mean the same day and clock time wherever it is viewed [SYNC "Zoned due values"], [DATES].
- With `tz` (an IANA zone, **only together with `time`**) the due is **zoned**: the instant at that wall time in that zone. The zone lives inside the value; the whole `due` is one last-writer-wins register [SYNC].
- There is **no all-day flag**: "all-day" = `due` without `time`. A date-only due is always floating [DATES].
- Validation: the date must exist, time 00:00–23:59, `tz` known to Go's zone database and ≤ 64 chars; otherwise 400 `invalid_input` (REST) or a rejected op (sync) [API, SYNC].
- DST: wall time plus zone, resolved with the rules on that date; a time inside a spring-forward gap becomes the first valid instant after the gap; an autumn overlap resolves to its first occurrence. Shared test vectors: `web/src/lib/zoned.vectors.json` [SYNC].
- Clearing the time of a zoned due drops `tz` [SYNC].
- Reminder anchor for a date-only due is 09:00 local [SYNC "Reminders"].

### Recurrence

- `recurrence` is a rule string in OpenTodo's grammar (`every last weekday`, `every 3 days after completion`); the server rejects unparsable rules; clients store the canonical form [SYNC "Recurring tasks"], grammar in `docs/recurrence.md`.
- **Completing a recurring task is not a single `completed_at` write.** Over sync, the client writes in one batch a new occurrence record (id `NameID("occurrence", seriesId + ":" + occurrenceDate)`, `completed_at` set, `recurrence: null`, `series_id`) and a `due` op moving the series to the next occurrence [SYNC]. Over REST, `PATCH /api/v1/tasks/{id}` with a non-null `completed_at` does all of this server-side and returns the task with its new `due` [API "Recurring tasks"].
- REST completion uses the **server's local date** (container time zone, UTC by default) for "today"; the user's day start is not applied there [API].
- `GET /api/v1/tasks/{id}/occurrences?from=&to=` lists projected dates (≤ 366 days, ≤ 31 projected) [API "A series' dates ahead"].
- Completing, skipping, reopening and rescheduling one occurrence, what the web app and the REST routes write, and what this client does: [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9).

### Ordering

- Lists sort by `(position, id)` ascending; `id` breaks ties identically everywhere [SYNC "Manual order"].
- A move writes the midpoint between new neighbours, or `first − 1000` / `last + 1000` at an edge; renumber a window when the gap is exhausted (about 20 bisections) [SYNC].
- New tasks get their creation time (ms) as `position`, so they append; to insert at the top, send a smaller `position` [API "Task fields"].
- Moving between sections/parents writes `section_id`/`parent_id` and `position` in one batch with one timestamp [SYNC].
- Viewers of shared projects write no positions [SYNC].
- **The day order** of Today and Upcoming is not a `position`: it is `user_prefs.today_manual_order`, "Task IDs placed by hand in the day order Today and Upcoming share (day-manual-order), in personal order; whole-list last-writer-wins" (`U:internal/sync/ops.go#L931-L933`), an order list of at most 500 distinct, non-empty IDs (`U:internal/sync/kinds.go`, `checkOrderList`). Today shows it while `today_sort_by` is `"position"` ("empty or unknown reads as `due`") and `today_sort_dir` is not `"desc"`; Upcoming has its own `upcoming_sort_by`. Placed tasks come first in the list's order, the others follow in the due order; a move stores the page's sequence up to its last placed task, the first move under another order writes `today_sort_by: "position"` and `today_sort_dir: "asc"` in the same batch, IDs of completed or deleted tasks leave on the next move, and "Earlier and Blocked keep their order" (`U:docs/arrange-built-in-views.md#L33-L37`, `U:web/src/lib/viewOrder.ts`, `U:web/src/lib/viewOrderMove.ts`). Placing a task needs no edit right: the list is personal. This client reads `today_sort_by` and `today_sort_dir` and shows Today in that order (due, priority, created, deadline, title, or the day order; ascending or descending), and writes `today_manual_order` for Today, with `today_sort_by` and `today_sort_dir` on the first move under another order (issue #390). Upcoming does the same within each of its days with its own fields: `upcoming_sort_by` ("same values as today_sort_by (\"position\": the shared day order)") and `upcoming_sort_dir` (`U:internal/sync/ops.go#L944-L948`; `sortFields` in `U:web/src/lib/viewOrderMove.ts`), and a drop at a line in another day writes the task's `due` and the list as one undo step (`dropInDay` there; "Dropped at a line in another day …, a task takes it too, keeping its time, with one **Undo**", `U:docs/arrange-built-in-views.md#L37`).

### Nesting and sections

- **Subtasks:** `task.parent_id`, any depth, same project; REST rejects cycles and cross-project parents (400 `invalid_input`); sync never rejects for tree reasons and clients break cycles deterministically. Cascades (complete/delete/move a parent) are per-task writes the client issues; REST `PATCH`/`DELETE` do not cascade [API "Subtasks"], [SYNC "Trees: subtasks"], (`U:internal/httpapi/collections.go#L545-L593` at v1.15.0). Server-side paths do cascade: public task pages and links, the agent tools (MCP) and rules and routines complete a parent's open subtasks per the account's setting (`U:internal/sync/cascade.go`, `U:internal/httpapi/taskpages_public.go#L390`, `U:internal/agenttools/write_tasks.go#L343`, `U:internal/rules/engine.go#L221-L262` at v1.15.0), and purging a task from the Trash also purges its already-deleted descendants (`U:internal/sync/trash.go` at v1.15.0).
  - **Complete:** completing a parent completes every open, not deleted descendant at any depth, one completion per task with the same time, without asking, **unless** the account's synced `user_prefs.complete_subtasks` is `"keep"` (empty by default; an unknown value reads as empty); then only the parent is completed (`U:openspec/specs/subtasks/spec.md#L92-L121` at v1.15.0). REST shows the setting as `/api/v1/me` `keep_open_subtasks` [OAS], read-only there. Clients change it with an ordinary sync op on `user_prefs`/`me`: the web app's **Settings → General → Tasks → Complete subtasks with parent** writes `complete_subtasks` `"keep"` (off) or `""` (on) (`U:web/src/lib/userPrefs.ts#L126-L128` at v1.15.0, "an ordinary op, so it works offline and syncs"), and the server's op schema takes it as a string field of `user_prefs` with default `""` (`U:internal/sync/ops.go#L775` at v1.15.0). This client writes it the same way from Settings › Today & Upcoming (`Repository.setKeepsOpenSubtasks(_:)`, issue #148). A repeating parent rolls forward and leaves its subtasks alone (`U:web/src/lib/ops.ts#L1355-L1382` at v1.15.0). Undo reopens exactly what the completion wrote. Reopening a parent reopens only the parent (`U:web/src/lib/ops.ts#L1284-L1292` at v1.15.0). Completing the last open subtask never completes the parent; the list screens offer it without a dialog (`U:openspec/specs/subtasks/spec.md#L93` at v1.15.0).
  - **Delete:** deleting a parent soft-deletes the whole subtree, one tombstone per task with one `deleted_at`, without confirmation (only a bulk delete of more than 20 tasks asks); restoring the parent from the Trash brings back the descendants with the same `deleted_at` (`U:openspec/specs/subtasks/spec.md#L153-L162`, `U:web/src/lib/ops.ts#L1455-L1468`, `#L1530-L1541` at v1.15.0).
  - This client applies the move cascade in `SubtreeMove` (OpenTodoFeatures, `Lists/TaskActions.swift`, issue #125): moving a task to another project also moves every task of its subtree, one `move` command per task in the same undo step. Completion and delete cascades are `SubtreeCompletion` and `SubtreeDelete` in the same file (issue #136), each one undo step; the delete commands of one subtree carry one explicit time, so every tombstone has the same `deleted_at` (issue #148). A completion from the Watch goes through the same cascade (`CompletionCascade`).
- **Sub-projects:** `project.parent_id`, any depth; same rules [API "Sub-projects"], [SYNC "Trees: sub-projects"].
- **Sections:** entity `section {id, name, project_id (fixed), position, color, icon, flow_mode, aisle, created_at, deleted_at}`; deleting a section sets `section_id: null` on its open tasks [API "Sections"].
- An orphan (parent missing, deleted or in another project; project parent archived/deleted) is shown at top level; nothing is repaired [SYNC].
- **Kept subtasks:** an open, not deleted task with a live (not deleted) completed ancestor at any depth is "kept", not an orphan: it is hidden from lists, counts, the badge, reminders and search, and shown only in its parent's subtasks, where it can be opened, edited, completed or deleted; reopening the ancestor brings it back. This holds whatever the setting is (an older client or REST may have completed only the parent) (`U:openspec/specs/subtasks/spec.md#L229` "Kept subtasks", `U:web/src/lib/subtasks.ts#L107-L128`, `U:docs/keep-open-subtasks.md` at v1.15.0; since 1.9.0 [CL]). Upstream's own `docs/sync.md` still describes a completed parent as making an orphan; its spec and code follow the kept rule. At v1.25.1 the web app and its help page "Keep open subtasks" say the same: "Open subtasks of tasks completed earlier are kept the same way, for example when an older app or the API completed only the parent. Open that task to find them." An import can leave them too: a completed task without a project with an open child and grandchild, and no value of the setting.
  - **This client** does the same whatever `complete_subtasks` says (owner decision of 2026-12-25 on issue #136 of dayline-todo; it replaces the one on issue #408, which kept these tasks in the lists with **Complete subtasks with parent** off): they are in no list, count, badge, search, Spotlight or label, and their reminders wait, those planned already too. They are in the completed task (the detail on iPhone and iPad and the Mac's inspector, **Subtasks**), which **Completed** lists and Search finds. No task is changed, and once no task above them is completed they are back.
  - The setting only decides what completing a parent does, here as there.
  - The completed task can be in another project than the subtask, as upstream, whose rule doesn't compare the projects either (`subtasks.ts`, checked again at v1.25.1). Sync accepts such a parent, REST does not. The detail of a completed task therefore lists everything below it in any project (`SubtaskChecklist`), and each is completed, reopened and opened there. Completing, moving or deleting the task still changes only its own project's subtasks, and nothing puts the others elsewhere.
  - A parent hides nothing when it is missing, deleted or in a deleted project, or once the account may not see it any more: then the subtask is an orphan and listed. The same goes for a cycle without a completed task.
  - The rule is `KeptSubtasks` (OpenTodoModel). Every list, count and the reminders have it in their query, so they agree.

### Projects

`project {id, name, color, position, archived, parent_id, created_at, deleted_at, description, notes_doc, icon, flow_mode, status, no_next_action, reusable, aisles, billable, workspace_id}` [SURF `ops.project`], [API "Project fields"]. There is **no Inbox project**: the Inbox is derived (section 6). `workspace_id` is modelled since #196 (read only; a sub-project follows its root, see [Workspaces](#workspaces-issue-196)).

**Archived projects (issue #418).** `archived` is a boolean of the project, in ops and in REST [SYNC "Schema (v1)"], [API "Project fields"]; a project without the field is not archived. Checked against upstream `v1.15.0` on 2026-12-12, from the source and the docs; not yet watched on the owner's test server. This client reads it (`Project.isArchived`, stored since schema v18) and writes it: since 2026-12-15 projects are archived and restored in the app (owner decision, which replaces the read-only one of 2026-12-12). [Managing projects, sections and labels](#managing-projects-sections-and-labels-issue-320) has the ops.

- **What archiving is.** "An archived project disappears from the sidebar, but it isn't in the Trash and isn't deleted after 30 days: it and its tasks are kept as they are" (`U:docs/archived-projects.md`). Archiving writes `archived=true` on every sub-project; unarchiving one project does not cascade [SYNC "Cascades are per-project ops"]. A project whose parent is archived is shown at the top level [SYNC "Missing parents render at the top level"].
- **Where upstream shows them.** The live projects include the archived ones, "so their names, colours and tasks still resolve"; the sidebar and other browsing lists show neither deleted nor archived projects; "pickers and quick add get this list and leave archived projects out themselves" (`U:web/src/lib/localData.ts#L5-L15`, `U:web/src/lib/projects.ts#L15-L18`). The Projects page lists them in an Archived tab, by name, each with Restore (`U:docs/archived-projects.md`).
- **Their tasks.** The server does not refuse task writes in an archived project; there is no such rule in [SYNC] or [API]. The web app's cross-project lists (Today, Upcoming) leave the tasks of archived projects out, "except in the archived project's own list" (`U:web/src/lib/dayLists.ts#L11-L21`), but its sidebar Today count and the app badge are counted over all open tasks without that filter (`U:web/src/lib/sidebarCounts.ts`, `U:web/src/lib/appBadge.ts`); label counts leave them out. Reminders do not fire while the project or an ancestor is archived (`U:docs/reminders.md#L38`).
- **What this client does** (lead decisions, 2026-12-12).
  - *Lists.* The Projects list and the sidebars show archived projects in an Archived section below the others, by name, closed until opened. Search finds an archived project too and marks it "Archived" (German "Archiviert"), as upstream's search does ("archived ones are marked", `U:docs/search.md#L29`); Go to offers none.
  - *Read-only.* An archived project opens with its tasks, read-only in the app (no add field, no edit controls, no reordering, a note that says it is archived and has to be restored first); so are its tasks where Search finds them. That is this client's choice, the server would take the writes. Restoring the project is the one change offered.
  - *Archive and restore.* Archive… is in a project's menu, after a confirmation, and Restore in the menu of an archived project's row, on the Mac and the iPhone, both with Undo. Only for a personal project or for the owner and admins of a shared one ("only the owner or an admin can restore it, the same people who can archive it", `U:docs/archived-projects.md#L25`). Archiving writes no task, reminder, section, `parent_id` or `deleted_at`. A sub-project restored while its parent stays archived is at the top level, and its reminders stay silent until the parent is restored too (the rule under *Reminders*). Not built: the offer to archive after a project's last task and the automatic archiving after 30 days without open tasks. The web app does not archive a project again on the device where it was restored by hand; a restore made here leaves no such mark, so a web app may archive a project without open tasks again.
  - *Never a place for a task.* Not in Move to Project, as a drop target, in the project pickers of Quick Add, Quick Entry and the task detail, as `#project` in a typed line, or as the project of the Shortcuts actions (`ProjectDestinations`). The Share extension has no project picker.
  - *Every other list.* The tasks of an archived project are only in the project's own lists (open and Show Completed) and in Search (owner decision, 2026-12-12). Today and Upcoming leave them out, as upstream's lists do; so do Planned, Assigned to me, the label lists with their counts (upstream's label counts leave them out too), Completed, completed today (and so the Watch) and the Spotlight index, which drops them when the project is archived and takes them back when it is restored (the stores' queries). **A deliberate difference from upstream:** the Today count, the app icon badge, the Dock badge, the widgets and the Watch follow the list and leave them out too, where upstream's sidebar count and badge include them. The owner's rule is that a count says what its list shows (2026-12-11, as for tasks assigned to others). A project's own count keeps its tasks.
  - *Reminders.* No local notification is planned and no region is watched for a task whose project, or a project above it, is archived (`ReminderSelection.isProjectChainShown`), as the server's rule says. A project restored by sync changes the `projects` table, which replans the reminders (`LocalStore.reminderChanges()`).

### Notes

- Task, project and standalone-note bodies are `description` (Markdown projection, ≤ 64 KB) plus `notes_doc` (Yjs document) [SYNC "Mergeable documents"].
- A plain-text write of `description` (REST, an older client) is valid: the next app that opens the note folds it into the document [SYNC rule 3], [API "Task fields"]. REST `PATCH` of `description` may send `If-Match: "<body_version>"` → 409 `body_changed` when it changed meanwhile; 409 `note_ahead` (since 1.14.0) when the document is newer than its projection [API "Body version"].
- Appending without replacing: `POST /api/v1/tasks/{id}/note/append` `{id?, text}` [API], or the same `appends.<id>` op through sync; this client writes the op ([Add to note](#add-to-note-issue-321)).
- Standalone notes (`/api/v1/notes`) exist but are out of scope for this client.

### Labels

`label {id, name, color, position, created_at, deleted_at, group_by, sort_by, sort_dir, row_layout, manual_order, workspace_id}`, personal per account [SURF `ops.label`]; `workspace_id` is modelled since #196 (read only, see [Workspaces](#workspaces-issue-196)). `task.labels` holds ids, not names; deleted or not-yet-received ids are kept but hidden; concurrent offline edits of one task's labels keep only one array (whole-value LWW) [SYNC "Task labels"].

The list can name a label twice. The server keeps it as any client sent it, by `POST`, `PATCH` or an op, and sends it on that way, also to the other members of a shared project (read from the answers of 1.6.0, 1.14.0 and 1.25.1 servers to made-up accounts, 25 December 2026). `quick-add/parse` repeats a label that the line repeats. This client stores and shows such a task like any other: the row and the register keep the list as sent, and the task is in the label's list and count once.

### Deletes

Soft delete only: `deleted_at` set; lists hide tombstones; `include_deleted=true` shows them; restore writes `deleted_at: null` [SYNC "Deletes"], [API]. Deleting a project tombstones only the project; its tasks keep `project_id` and clients hide tasks whose project is deleted [SYNC]. Permanent removal ("purge") happens only from the Trash, online, and reaches devices as `purged` markers (section 5) [SYNC "Purge"]. Trash retention defaults to 30 days (`OPENTODO_TRASH_RETENTION_DAYS`) and is reported as `trashRetentionDays` [SYNC].

---

## 4. REST endpoints the client needs

Base path `/api/v1`; versioned by path, not header [CLIENT "Before you start"], [API].

| Need | Request | Answer | Source |
|---|---|---|---|
| Probe | `GET /api/v1/health` | `{status, version, app_sign_in, app_sso}` | [API] |
| Who am I / token scope | `GET /api/v1/me` | `{user, auth, …}` | [API] |
| List tasks | `GET /api/v1/tasks` (`?project_id=`, `?include_deleted=true`, `?completed_after=&completed_before=&timezone=`) | `{tasks:[…]}` — **no pagination** | [API] |
| Read one | `GET /api/v1/tasks/{id}` | task or 404 | [API] |
| Create | `POST /api/v1/tasks` (+ optional `Idempotency-Key`, `?default_reminder=true`) | 201 task | [API] |
| Update | `PATCH /api/v1/tasks/{id}` partial body | task | [API] |
| Complete | `PATCH /api/v1/tasks/{id}` `{"completed_at": <ms>}`; reopen with `null` (recurring: see section 3) | task | [API "Recurring tasks"] |
| Move | `PATCH` with `project_id` (clears `section_id` unless given), `section_id`, `parent_id`, `position`; across sharing scopes → 400 `scope_change` | task | [API], [API "Error codes"] |
| Delete | `DELETE /api/v1/tasks/{id}` | 204 (soft delete) | [API] |
| Projects, sections, labels | same shape under `/api/v1/projects`, `/sections`, `/labels` | | [API] |
| Search | **none on the server** (see section 6) | | [SEARCH], [OAS] |
| Quick-add parse | `POST /api/v1/quick-add/parse` `{line, today?, now?, …}` | `{title, fields, chips, unmatched, origin}`; not a create body | [CLIENT "Quick-add parsing"] |
| A series' dates (the repair of a series on a recorded date, issue #223) | `GET /api/v1/tasks/{id}/occurrences?from=YYYY-MM-DD&to=YYYY-MM-DD` (inclusive, at most 366 days; `from` defaults to the server's today, `to` to 30 days later); read only, every scope that can read | `{series_id, rule, capped, occurrences: [{date, time?, tz?, state, record_id?, due?, series_id}]}`, in date order: `state` `current` (the due date, unless a record makes it an exception), `projected` (the dates after it, never one with a record), or a record's `open`, `done` or `skipped` by the date it stands for; past a split the list continues into the pieces, each with its `series_id`; at most 31 projected dates (`capped`). Every request walks the rule from the series' due date, for a `from` up to 3,700 days after it, and lists the part inside the range, with the end condition and the recorded dates applied; the cap counts only dates inside the range, for each piece on its own. Ranges back to back therefore list the same dates as one long range would, up to the cap in each (read in `v1.15.0`; `v1.18.0` has the same code). Errors: `400 not_recurring` (no rule, completed, deleted, no due date), `400 invalid_input` (a malformed date, a reversed or too long range), `404 not_found` | [API "A series' dates ahead"], `U:internal/httpapi/occurrences.go#L21-L191`, `U:internal/recurrence/occurrences.go#L16-L72` |
| Full export | `GET /api/v1/export` | JSON export, tombstones included | [API] |

### Quick-add parse (issue #313)

Facts from upstream v1.15.0 (`U:internal/httpapi/quickadd.go`, `U:docs/api.md` "Quick-add parse", `U:openspec/specs/http-api/spec.md` "Quick-add parse route"); pinned operation `postQuickAddParse`.

- **Request:** `POST /api/v1/quick-add/parse` with `{line, url?, today?, now?, day_parts?}`. `today` is `YYYY-MM-DD`, `now` is `HH:MM` (24 h); both default to the server's clock in the zone the account's devices last reported, and the device's values "win over the server's clock". `now` also sets the date: a time already past at `now` is due the next day. Without `day_parts` the account's Day parts preference decides. The pinned schema lists `now`, `today` and `url` as required, but the handler accepts their absence (`parseRequest`, empty strings are "not sent").
- **Language:** the line is read in the account's interface language, then the request's `Accept-Language`, then English, with the account's date order, week start and its non-deleted projects and labels; encrypted names cannot be matched.
- **Answer:** `200 {title, fields, chips, unmatched, origin}`. `fields` holds only what the line sets, in the form `POST /api/v1/tasks` takes: `due` (`{date, time?}`, floating), `deadline`, `start` (`"someday"`), `sector`, `evening`, `day_part`, `energy`, `project_id`, `priority` (1–4), `estimate_minutes`, `recurrence` (the stored English rule, already in the form a 1.0 client reads for `due`), `labels` (`[{id?, name}]`), `spent_minutes`, `reminders`, `links`. `title` is the line without the recognised words and without the quote characters of quoted text, spaces collapsed; `""` when nothing else is left. `unmatched` lists the `#name` tokens that did not set the project; they stay in `title`. That does not mean that there is no such project (**`#names`** below). `origin` is `null` without `url`.
- **Chips:** `{kind, text, start, end}` in line order; `start`/`end` count **UTF-16 code units** (`utf16Index`). Kinds: `due`, `deadline`, `evening`, `daypart`, `energy`, `someday`, `sector`, `project`, `label`, `priority`, `estimate`, `recurrence`, `reminder`, `link`, `unmatched` (appended last). A line with a date and a time gets **one** `due` chip on the date's words; the time's words have no chip but leave `title` ("the date chip already shows the time", `chipsOf`). A time without a date gets the `due` chip on the time's words. Only the last of several `~energy` tokens has a chip. The `recurrence` and `reminder` chips' `text` is the user's own words.
- **`#names`** (read from the answers of a 1.25.1 server to made-up accounts, 25 December 2026, issue #81; earlier versions were not asked):
  - The first `#word` from the left that it finds a project for sets `project_id`. Every other one is `unmatched`, **also if a project has exactly that name**: of `#Haus #Work`, with both on the server, it takes Haus, and the chip says "No project named #Work". The order in which the projects were made plays no part. So a word before the one it took has no project there (or fits several), and nothing is known of a word after it. Sent alone, it can name one.
  - A name ends at the next space. A project of several words is found only by its unambiguous start or written without the spaces: `#GardenShed`, `#Garden-Shed` or `#Garden_Shed` for "Garden Shed", and `#Garden&Shed` for "Garden & Shed", neither for the other. `#Garden Shed` is Garden if there is a project Garden, with "Shed" left in the title, and `#Garden Friday` is Garden, due on Friday, also if projects have these whole names.
  - The start of several names is `unmatched`, without a sign that there were several.
  - `,` or `;` behind the name belongs to the chip's part of the line, but not to the name (`#Haus,` finds Haus). With `.`, `!`, `?`, `:` or `)` behind it, the word is `unmatched`.
  - The answer can't say what the device knows. That it names a project which is not on the device yet is for the client to notice ([architecture.md](architecture.md), "Quick Add recognition and Settings").
- **Errors:** `400 invalid_input` for a body that is not an object, a missing `line`, a line over 2,000 characters (counted in Unicode code points) or a malformed `today`/`now`; `401` without credentials; `429 rate_limited` above 60 requests a minute per account (a fixed window from the first request, no `Retry-After`).
- **Access:** "writes nothing, so a `read` token may call it" (`isReadOnlyPost`); every token scope is accepted. Behind Cloudflare Access it needs the same Access credential as every other route (unverified on the owner's server: device check in #288).

Order and budget (issue #427): Quick Add reads every line on the device first and shows that at once; this route is asked beside it, at most once a second per window, and given 3 s to answer. Its answer wins for every word it read and is merged with the device's reading for the rest; a `#name` it reports as `unmatched` gets the device's own match as a second try if the answer names no project, or a visible hint from the device. Beside a project that it names, `unmatched` is no answer about the other word. Nothing the route lacks is invented: durations, reminders, sections and assignees stay text on the device. A `deadline` chip uses the calendar date in `fields.deadline` independently of `due` (#142). Which Todoist phrases upstream's `parseLine` reads is recorded only for the 23 lines of the pinned fixture; the fixture has not been extended with the other rows of #427's table, which needs upstream's code run again. Details: [architecture.md](architecture.md), "Quick Add recognition and Settings".

How this client uses it: `OpenTodoClient.parseQuickAdd` sends `{line, today, now}` in the body (the device's calendar date and wall-clock time; no `url`, no `day_parts`), with the device's preferred language in `Accept-Language` (contract change of issue #349: one standard header on this route; approved by the owner on 2026-12-11), never retried. `LiveRepository.parseQuickAdd` admits at most 60 requests in any 60 s per account across all windows, sends nothing for 60 s after a `429`, and sends no blank line or line over 2,000 code points. `QuickAddParseMapping` (OpenTodoFeatures) maps `due`, `deadline`, `priority`, `project` and `recurrence` chips to Quick Add's tokens with their fields (a `recurrence` chip with `fields.due` as the rule's first date when no `due` chip names a date; issue #312), converts UTF-16 positions to characters, and finds the unchipped time words as the words the line has and `title` lacks (matched from the end; words under a chip and `~` words not counted). Every other kind stays as text in the title. Recorded answers: `Tests/OpenTodoAPITests/Fixtures/quick-add-parse-v1.15.0.json`, produced by upstream's own `parseLine` for an invented account, and `quick-add-parse-v1.25.1.json`, 38 answers of a 1.25.1 server about `#names`.

**Idempotency** (creates only; not PATCH/DELETE): `Idempotency-Key` 1–128 chars of letters, digits, `. _ : -`. First → 201; same key + same content → 200 with `Idempotent-Replayed: true`; same key + different content → 409 `idempotency_conflict`; malformed → 400 `invalid_input`. The key is scoped to the account and derives the entity id; it stays valid as long as the entity exists [API "Idempotency keys"]. Documented for tasks, projects, labels, sections, views, reminders [API].

**Write semantics:** a write with an unknown field or wrong type is rejected as a whole, nothing partially applied [API "Behaviour notes"]. Every REST write becomes ops stamped with the server clock and device `server:<boot id>`; there is exactly one write path [SYNC "REST writes"]. REST writes wake other devices [API "Behaviour notes"].

**Retry rules** [CLIENT "Fail safely on the network"]: retry GET freely with backoff; retry POST only with the same `Idempotency-Key` and body; never replay a stale PATCH; a timed-out DELETE may have succeeded (a later 404 is compatible); retry 5xx and network errors, not 4xx except 429. Timeouts: `ot` uses 15 s, the web app 30 s.

---

## 5. Sync protocol

Model: a **field-level last-writer-wins operation log** (a state-based CRDT of LWW registers); convergence, idempotency and offline safety [SYNC intro]. Part of the v1 surface [STAB].

### Endpoints

| Endpoint | Purpose | Source |
|---|---|---|
| `POST /api/v1/sync` | Push pending ops and pull a page of others' ops in one exchange. Needs a non-`read`, non-`agent`, non-workspace-limited token. | [API], [SYNC "Exchange"] |
| `GET /api/v1/sync/events?device=<id>` | Server-sent events wake-up channel: `event: ops` / `data: {"cursor":158}`, `: ping` every 25 s. Never carries data; on an event with a newer cursor, run an exchange. | [SYNC "Live updates"] |

### Request

```json
{ "device": "3c54…", "cursor": 140, "ops": [ … ],
  "features": ["clock_skew", "invalid_ops", "backfill_ack", "latest_docs"],
  "backfillAck": 0, "tzOffset": 60 }
```

- `device`: one id per installation, kept for its lifetime; non-empty, ≤ 64 bytes; never shared between installations. Reserved, refused with 400 `invalid_op`: `server`, `server:*`, `agent:`, `caldav:`, `issues:`, `rule:`, `calsync:`, `public:`, `page:`. A prefix like `myclient:<uuid>` is a convention; no personal data (it appears in history) [SYNC "Device ids"].
- `cursor`: required; the stored cursor (0 for a first copy) [SYNC].
- `features` (optional, additive, unknown entries ignored): `clock_skew`, `backfill_ack`, `latest_docs`, `push_only`, `invalid_ops` [SYNC "Exchange"], [CLIENT "Send the right features"].
- `tzOffset` (optional): minutes east of UTC, −840…840; used only for server-side relative-reminder recomputation [API "Reminders and push"].

### Operation format

```json
{ "id": "0d1f…", "entity": "task", "entityId": "8c2a…", "field": "title",
  "value": "Buy oat milk", "ts": 1760060000123, "device": "3c54…" }
```

- `id`: unique per op, **UUID v4, generated once by the client and never changed** [SYNC "Operation"], [CLIENT "Keep a durable outbox"].
- `entity`/`field` must be in the op schema [SYNC "Schema (v1)"]; the complete recorded schema is [SURF] `ops`. Values are JSON, type-checked per field. One op per field: a task create is several ops with the same `entityId`.
- `ts`: hybrid logical clock, Unix ms: `max(now + offset, last + 1)`; `last = max(last, op.ts)` for every received op; after each exchange adopt `serverTime − now` as offset if the skew is > 2 s, else 0; pull a clock > 5 min ahead back. Persist `last` [SYNC "Clocks"].
- Served ops also carry `actor` (author account id, ignored on input) and `seq` [SYNC], [OAS].
- Limits: 1,000 ops per request, 64 KB per value (256 KB for `notes_doc`), 4 MB per request body [SYNC "Limits"]. Send all ops of one entity in one request; the web app plans ~500 ops per request [SYNC "Exchange"], [CLIENT "Submit a batch"].

### Response

```json
{ "applied": 3, "duplicates": 0, "ops": [ … ], "cursor": 158, "hasMore": false,
  "serverTime": 1760060001000, "generation": "4f1c…", "rejected": [ {"id":"op-17","reason":"forbidden"} ],
  "memberships": [ … ], "workspaces": [ … ], "purged": [ {"entity":"task","entityId":"…"} ],
  "trashRetentionDays": 30, "backfillSeq": 0 }
```

[SYNC "Exchange"], [OAS `postSync`].

### Cursor semantics

- The cursor is a **single global sequence number** (`seq`) across every scope the account can see; one cursor per device [SYNC "Sharing scopes"].
- The response holds ops with `seq > cursor` **not authored by the requesting device**; the device's own ops are skipped but still advance the cursor [SYNC "Exchange"].
- **Some tasks never get a `project_id` op** (measured on 1.25.1). A task made with `POST /tasks` and no project, its subtasks and a note from the Inbox turned into a task are in no project, and the log doesn't say so. The app writes an explicit `null`. While more pages follow, a missing `project_id` can also mean that the op is still to come. For encrypted accounts `UnfiledTasks` tells the two apart.
  - **Repeating tasks:** a single date and a series split off (`POST /tasks/{id}/split`) had the op in every case measured, with the project or `null`, even when their series had none.
  - **Shared projects:** every task the server kept in one had the op for every recipient ([what was measured](1.1-verification.md#which-project-a-recipient-learns)). A task written over sync without it stays in the author's personal scope, even if its `parent_id` or `series_id` points into the shared project.
  - **Subtasks don't follow** when `PATCH` or a sync op moves only their parent. Without a `project_id` they stay in the personal scope, and members don't get them once the project is shared.
- Store the returned `cursor` in the same local transaction as the applied rows (architecture.md); repeat while `hasMore` is true or the outbox is not empty [SYNC "Client loop"].
- When encrypted preflight refuses an unsupported write, the engine can still request incoming pages with an empty `ops` list. It shares the one read-only refresh per generation with membership checks, then plans the batch again. The engine never splits a command to work around an unsupported field. If the unsupported write remains, uploads stay paused. Other failures can still prevent a pull.
- A cursor inside a compacted range stays valid [SYNC "Compaction"].
- **The only stale-cursor case is a changed `generation`** (server restored from backup). Then, in one local transaction: re-emit every stored field with its stored clock as new ops (new op ids, old `ts`/`device`), keep the outbox, set `cursor = 0`, store the new generation, pull from zero [SYNC "Log generation"]. The first generation seen is adopted.
  - **An item the restored server does not know goes into the personal scope of whoever sends it first.** An ID that exists in another account's scope is refused with `forbidden`. A sync request cannot name the generation it is meant for. Therefore nothing of a formerly shared project is sent before it is decided whose it is, and while the account has shared projects the first request of a run carries no ops ([shared-project-restore-warning.md](shared-project-restore-warning.md)).
  - For a store marked for encrypted sync, `EncryptedRestoreReplay` filters only the new operation IDs created by this reset, within the same transaction. The original outbox still follows the normal acknowledgement and rejection rules. The reset permanently revokes old approvals. It grants no new permission and leaves the stored registers intact.
  - Replay a whole entity only when it is demonstrably personal, all fields are supported and fit, and no permanently failed operation blocks it. Treat projects listed by the old shared IDs, the old directory or the new memberships as shared. Missing membership evidence prevents replay of project data. The transport checks every subsequent request again.
  - Reminders, preferences and personal tasks with unsupported rules may remain only on this device. A replayed task may refer to a withheld project or parent. Shared items are excluded from replay. Projects of others that disappeared from the shared list are purged with their local content after the reset; the account's own are kept aside on the device and never sent as personal ones.
  - A pending shared edit loses its approval, including an edit approved before the restore in the current version. Dayline retains the revoked record and can pull memberships again from cursor zero without sending the edit. Direct title and note edits under separate commands can qualify for [explicit local discard](encrypted-shared-intent.md) after the owner and project are verified again. Each discard requires a new review. Other blocked edits can still pause the whole account. Retry cannot renew approval.

### Client ids and idempotency

- The **client generates entity ids** for new entities (UUID) and **op ids** (UUID v4) [SYNC], [CLIENT].
- The server deduplicates by `(user_id, op_id)`: re-sending the same op after a timeout is safe and counted in `duplicates`. Changing an op's value under an old id makes it a silently dropped duplicate, so a second edit is always a new op [CLIENT "Keep a durable outbox"], [SYNC "Server"]. Deduplication works only while the `generation` is the same: a server restored from a backup may not know the op. `OpenTodoClient.sync` therefore never repeats a request with ops by itself (issue #81, [architecture.md](architecture.md#pending-changes-and-recovery-issue-31)).
- Remove outbox entries only after the answer arrives; a crash replays them harmlessly [CLIENT "Retry without losing or duplicating"]. This matches architecture.md's "operation IDs are generated once by the client".

### Tombstones and purge

- Deletion is the field `deleted_at` (LWW, so a newer delete beats older edits and the entity does not reappear); restore = `deleted_at: null` [SYNC "Deletes"].
- Purged entities arrive in `purged` (`{entity, entityId}`); delete them locally together with any outbox ops for them. Late ops for purged entities are discarded and counted as duplicates [SYNC "Purge"].
- A project that disappears from `memberships` (unshared/left) must be purged locally with its tasks [SYNC "Sharing scopes"].

#### Projects that are gone

What a device is told about a project that others no longer see, observed on a disposable 1.25.1 server (issue #136 of dayline-todo). A device with an older copy and one that signs in afresh end up the same in every row but the last.

| On the server | `GET /api/v1/projects` | `/sync` | This client |
|---|---|---|---|
| Archived | Listed, `archived: true` | The project's `archived` op | In the archive, with its tasks |
| In the Trash | Only with `include_deleted=true` | The project's `deleted_at` op | In no list; back when restored |
| Purged: by hand, by emptying the Trash, or after the retention time | Missing, also with `include_deleted=true` | A marker in `purged`, for a new device too, whatever the page. A later op for it is a duplicate and creates nothing | Removed with its tasks, sections and unsent changes |
| Shared by someone else, and the share ended | Missing | No longer in `memberships` | Removed the same way |
| The account's own, then shared, given to someone else and left, all between two syncs of a device | Missing | Nothing: no op, no marker, and the device never knew it as shared | Stays on this device; a new sign-in does not have it |

- **Absence says nothing.** An exchange sends changes, so it leaves out every project that did not change; a page, an answer from before a restore and a withheld project ([Restores](#cursor-semantics)) leave out more. This client removes a project only for one of the three signals above, never because an answer or a REST list lacks it. That also keeps projects with changes not sent yet.
- **A REST list can be shorter than the account.** A token can be limited to some workspaces (`POST /api/v1/tokens` with `workspaces`). `GET /api/v1/projects` then leaves out the projects of the others without saying so, also with `include_deleted=true`, and `/sync` refuses the token (403 `token_restricted`). Comparing such a list with a device shows a difference that is none.
- **An overtaken answer.** Two exchanges can cross: the answer from before the purge may arrive after the marker, and would bring the project back with its name and tasks for good, because the server never mentions it again. Dayline 1.0.0 stored it. Since 1.1.0 an answer from behind the cursor is discarded (`ExchangePlan.overtaken(by:in:)`), and Undo and Redo no longer write to a project that is gone. A copy that 1.0.0 brought back stays until the account is signed in afresh.

### Conflict behaviour

**The server does not report value conflicts.** Concurrent edits to the same field resolve silently by the winner rule `op.ts > cur.ts || (op.ts == cur.ts && op.device > cur.device)`; different fields of the same task both survive [SYNC "Winner rule"]. What the server *does* report:

| Signal | Meaning | Source |
|---|---|---|
| `rejected: [{id, reason}]` with `forbidden`, `scope_change`, `not_a_member`, `cycle`, `not_in_scope`, `invalid_reminder`, `invalid_planned_end`, `invalid_day`, `append_taken` | Final refusal of that op; the rest of the batch applied. The response's `ops` carry the **server's current value** of each refused field (full sync), so the client restores it. | [SYNC "Sharing scopes"], [CLIENT "Classify what came back"] |
| `rejected` with `invalid` / `unknown_field` (feature `invalid_ops`) | `invalid`: final, server value returned; `unknown_field`: field not known to this server, keep and retry later | [SYNC "Exchange"] |
| `rejected` with `clock_skew` (feature `clock_skew`) | Not a verdict: restamp from `serverTime` and resend with the same ids | [SYNC "Clocks"] |
| `rejected` with `rate_limited` | Temporary; retry later | [CLIENT] |
| Unknown reason | Treat as final and surface it | [CLIENT] |
| REST 409 `body_changed` / `note_ahead` | Note text changed meanwhile (only with `If-Match`) | [API "Body version"] |
| History marks an op `lost` | An op that arrived after a newer write to the same field | [SYNC "History"] |

Consequence for design.md's "Conflict" state: a both-versions conflict view is only possible for **refused** ops (server value comes back) and for REST note edits with `If-Match`. The server does not report overwritten edits. When the web client converts a note to a document, Dayline compares the acknowledged local note edit with the winning field register at the end of the pull. A local copy for recovery leaves the server’s winner unchanged.

#### The rule in upstream's words (issue #22)

Checked against upstream at **`v1.15.0`**, the pinned version; `U:<path>#L<n>` = `https://github.com/OpenTodoApp/OpenTodo/blob/v1.15.0/<path>#L<n>`.

- **Model.** "OpenTodo syncs with a field-level, last-writer-wins operation log. It is a state-based CRDT (a map of LWW registers)" (`U:docs/sync.md#L12`).
- **Winner rule.** "For a given `(entity, entityId, field)`, an incoming op replaces the stored value when `op.ts > cur.ts OR (op.ts == cur.ts AND op.device > cur.device)`" (`U:docs/sync.md#L365-L369`). Nothing in the exchange's answer says that an op lost: `rejected` lists only refused ops, and a losing op is stored and acknowledged like any other (`U:docs/sync.md#L443`: "`INSERT OR IGNORE` the others into `ops` … and upsert `scope_fields` under the winner rule").
- **Other writers follow the same rule.** "REST handlers translate request bodies into ops stamped with the server clock … then call the same `Apply`. There is exactly one write path" (`U:docs/sync.md#L593`). An edit in the web app or through the API on the same field is therefore decided by the same rule, with the same silence.
- **Where a lost write is visible.** Only in the entity's history: "An op that arrived after a newer write to the same field is marked `lost`" (`U:docs/sync.md#L558`). This client does not read history.
- **Refusals are verdicts.** "A refused op is not stored and is listed in `rejected` with its id and reason … The response's `ops` also carry the current winning op of every refused field the caller can see, so the device drops its local change and shows the server's value without another round trip. Resending an already refused op gives the same answer" (`U:docs/sync.md#L470`). For `invalid`: "a verdict like `forbidden`: the answer carries the field's server value, and the web app drops the change, takes that value (or the field's default), and shows a not-accepted notice" (`U:docs/sync.md#L407`). What a client does: "Drop it, keep a record, and tell the user with the reason" (`U:docs/build-a-client.md#L232`); an unknown reason: "Treat it as final and surface it; retrying forever would spin" (`U:docs/build-a-client.md#L235`).
- **Note edits with `If-Match`** (REST only): "when the note changed since …, the write is refused 409 `body_changed`, nothing is written" (`U:docs/api.md#L913`). This client edits plain notes through sync, not REST, so it never sees `body_changed`; a note that is a document is read-only here (architecture.md, "Data safety before live writes").

**So there is nothing for the user to resolve.** A lost concurrent edit is not reported, and a refused change cannot be won by sending it again: the same op gets the same answer, and a new op with the same value is judged by the same rule (a viewer stays a viewer, an invalid value stays invalid). This client therefore has no both-versions conflict view; it shows the server's value and says, in words, that the change was refused and why (design.md, "States every screen must handle" › Conflict). Its own refusal paths:

| Path | What the user sees | Code |
|---|---|---|
| Final refusal of a task op (`rejected`, any reason but the temporary ones) | The row and the task detail show the server's value and "Change refused" with the reason; the user's value is kept in the outbox, counted in the sign-out warning, listed by field in Copy Diagnostics. In the task detail and the Mac inspector, "Keep Server's Version…" lists the user's values by field (reminders included) and removes them (issue #299) | `ExchangeApplier.settleRefusals`, `SyncState.rejected`, `LiveRepository.rejectedChanges()`, `Repository.rejectedChange(of:)`, `discardRejectedChanges(of:)` |
| Final refusal of a reminder op (a location reminder, or the `fire_at` that a due or deadline change writes) | The same, on the reminder's task (issue #22; before, nothing showed) | `QueryLogic.syncState(from:)` with the reminders' ops |
| A refused op that is not user input (re-emitted after a server restore) | Nothing: it carried no change of the user's and is dropped | `ExchangeApplier.settleRefusals` |
| A purge marker, or a shared project that left `memberships`, for a task with changes not sent yet | The task and its ops are deleted as before; nothing of it is kept. A one-time notice above the lists says that a task (or how many) with changes that weren't sent yet was deleted on the server, until Dismiss (issue #299) | `PurgedUnsentChanges` (count in `sync_meta`), `Repository.purgedUnsentChanges()` |
| `unknown_field`, a request refused as a whole, an op this client cannot send | "Not synced" with Retry; the ops are kept as failed | `SyncEngine`, `ExchangePlan.prepare` |
| `clock_skew`, `rate_limited` | Nothing to do for the user: restamped and resent, or retried later | `ExchangeApplier.Classification` |
| A write this client refuses before any op exists (data safety) | The failed-write banner with the reason, no Retry | `CommandError.unsupported`, `WriteFailure` |
| A Watch change refused on the iPhone or by the server | "Not synced" on the Watch | `PhoneWatchBridge` |

### Full vs incremental sync, paging

- **Full copy** = an exchange from `cursor: 0` repeated until `hasMore: false`; send `latest_docs` to skip superseded note history [SYNC "First copy"]. There is no separate snapshot endpoint for sync; REST list reads and the export carry no per-field clocks (inference from the response shapes in [API]/[OAS]; only `body_version` for notes), so a replica cannot be seeded from REST and then continued with LWW safely.
- **Incremental** = the same call with the stored cursor.
- **Paging:** a page holds at most 1,000 ops and about 4 MB of values (`sync.MaxPullBytes`); always at least one op; loop on `hasMore` [SYNC "Paging"].
- **Push-only** variant (`features: ["push_only"]`): ops applied, nothing pulled, refused fields' server values not returned [SYNC "Push-only devices"].
- Unknown entities in pulled ops must be ignored without failing the batch; the cursor still advances [SYNC "Schema (v1)"].
- Encrypted values, shared-project catch-up (`backfillSeq`/`backfillAck`), workspaces and memberships also arrive through the exchange [SYNC].

### What a full offline client must reproduce

[CLIENT "Path 3"] lists the shared contracts a full offline client must implement locally: op schema and clock, winner rule, recurrence and occurrence projection (including `NameID`), zoned due values, manual order, subtask and sub-project trees, dependencies, filter evaluation, relative reminder recomputation, **Yjs note-document merging**, and the encryption format. Most are pinned by shared fixtures in the upstream repo (`web/src/lib/*.vectors.json`, see https://open-todo.app/developers/docs/contracts/). See open question Q4: the scope of this client's sync engine (full replica vs. a hybrid that delegates recurrence and notes to REST) is a decision, not a fact.

---

## 6. Answers to the design questions

### Today bucketing

Sources: [TODAY], [DEFER], [DATES], [SYNC "Zoned due values"], [FILT "Dates"].

- **Today** lists open tasks due today. Tasks planned for an earlier day sit in **Earlier** (overdue) at the top. `overdue` = "due before today: the tasks of Today's Earlier group" [FILT].
- **Comparison is by calendar day in the viewer's local time zone; the time of day is ignored** for bucketing [FILT "Dates"]. Within Today, tasks are sorted by time [TODAY].
- **Timed vs all-day:** both bucket by `due.date`. A date-only due ("all-day") and a floating timed due both use the stored date as-is in every zone [DATES].
- **Other time zone:** a zoned due (`tz` set) is first **converted to the viewer's zone**, then bucketed, sorted and grouped by the converted date and time; the original wall time and city are shown as a hint [SYNC "Zoned due values"], [DATES]. Example: 23:00 Tokyo on 12 Oct is 16:00 Berlin on 12 Oct and 10:00 New York on 12 Oct, but 01:00 Tokyo on 13 Oct is 18:00 Berlin on 12 Oct, so it is in Berlin's Today on the 12th.
- **Day start:** `user_prefs.day_start` (`"HH:MM"`, 00:00–06:00, synced per account; malformed reads as midnight) shifts when "today" begins; with 04:00, at 01:30 Thursday it is still Wednesday [DATES], [SYNC "Schema" user_prefs]. `user_prefs` is only available through sync (no REST collection) [SYNC "Date and time preferences"]; whether `/api/v1/me` exposes it is **unknown → server** (it is not listed in [API]).
- **Deadline:** a task whose `deadline` is today appears in Today even without a due date or when planned later; a passed deadline not planned for today goes to Earlier [TODAY].
- **Start date:** a task whose `start` date has come appears in Today with a "Started" chip; deferred (start after today) and parked (`"someday"`) tasks are excluded **unless their due date or deadline has come** ("a hard date always wins") [TODAY], [DEFER].
- **Groups:** This Evening (`evening`), Morning/Afternoon (`day_part`, when day parts are on), Blocked (waiting on an open task) at the end [TODAY].
- **Day parts** (WP-27c, #100): while the account's synced `user_prefs.day_parts` is `"on"` (a string; empty, `"off"` and any other value read as off; `U:openspec/specs/day-parts/spec.md#L31-L32`, `U:web/src/lib/dayParts.ts#L88-L91` at v1.15.0; REST shows it as the boolean `/api/v1/me` `day_parts` [OAS]), Today's day tasks (not Earlier, not Blocked) are grouped "under **Today** (no part and no due time), **Morning**, **Afternoon** and **This Evening**, in that order, leaving out empty groups". "A task without a part that has a due time SHALL be placed by its time in the viewer's zone: before 12:00 Morning, 12:00 to 17:59 Afternoon, from 18:00 This Evening; a stored part or the evening flag SHALL win over the time" (`U:openspec/specs/day-parts/spec.md#L42-L43` at v1.15.0). This client: `TodayBuckets.groupedByDayPart(calendar:)` and `Repository.groupsTodayByDayPart()`. The due order by part (`#L101-L102`): `DayPartOrder`, applied by `TodayModel` and `UpcomingModel` while the setting is on (#166).
- **Assignment:** a task assigned to someone else is not in Today [TODAY].
- **Time sectors** (`sector`) do not put a task into Today; a sector without due is never overdue [API "Task fields"]. Upstream's Today, Upcoming and count rules do not read the sector at all (`inToday`, `overdueInToday`, `inUpcoming` in `U:web/src/lib/views.ts` at v1.15.0), so a sectored task with a due date or deadline is listed by those dates as any task, and a passed deadline still goes to Earlier. A carried-over sector ("its period ended before the viewer's current period of the same kind", `U:openspec/specs/time-sectors/spec.md#L59-L64` at v1.15.0) is shown faint, never overdue, and never writes an op.
- **Week start** (#188, #121): `user_prefs.week_start`, `"system"`, `"mon"`, `"sun"` or `"sat"` ("system" means the viewer's locale; upstream docs/sync.md v1.15.0 "Schema", `user_prefs`), only through sync like the day start. It decides the viewer's **This week** for time sectors: "This week SHALL be the ISO week that contains the Monday falling inside the viewer's current week", so with Sunday weeks on a Sunday, This week is the ISO week that starts the next day (`U:openspec/specs/time-sectors/spec.md#L53-L64` at v1.15.0). This client: `WeekStart` (an unknown value reads as `system`), `UserPreferences.weekStart(in:)`, `Repository.weekStart()`.
- **Planned by time sector** (#188): tasks with a sector and no due date are in no date list upstream; the Calendar's **Plan from a list › Time sectors** groups them "under **Carried over**, **This week**, **Next week** and later, each group with its count and estimates. Only tasks you can work on now are listed; a blocked task or one waiting behind an earlier step is counted as **waiting**" (upstream docs/time-sectors.md v1.15.0, "Plan the week from your sectors"; openspec time-sectors "Time sectors in the planning list": groups Carried over, This week, Next week, This month, Next month, This quarter, Next quarter, Later; each task once, by its own sector; by the sector's first day, a week before a month before a quarter; unavailable tasks in a waiting footer). The rules are pinned by `web/src/lib/sectors.vectors.json` (shared with the Go `internal/sector`). This client has no calendar and shows the groups in Upcoming (owner decision 2026-12-08): `SectorPlan` and `Repository.planned()`; it passes all 1323 checks of the v1.17.0 vectors (verified locally; the AGPL file is not copied into this repository). Gaps: `blocked_by` and flow modes are not synced, so only Someday and deferred tasks count as waiting; `estimate_minutes` is not synced, so a group shows no estimate sum.
- **Time sectors setting** (#166): `user_prefs.time_sectors`, "Empty or any unknown value means off, `on` means on, and a client SHALL keep an unknown value unchanged" (`U:openspec/specs/time-sectors/spec.md#L140` at v1.15.0; the web app writes `"on"` or `""`, `U:web/src/lib/sectorPrefs.ts#L12`). This client reads it (`Repository.offersTimeSectors()`) and never writes it; "Chips, filters, placement and every API SHALL keep working" while it is off.
- **Links to other apps** (#120): `user_prefs.app_link_schemes`, a content string that holds a JSON array of schemes, `""` when empty (`U:web/src/lib/appLinkGrammar.ts` at v1.15.0). This client reads and writes it; which entries open without asking is kept on the device and never sent. Rules and limits: [app-links.md](app-links.md).
- **Anytime** (built-in view): open, active, no due, no deadline, no start and no sector (`U:web/src/lib/views.ts#L66` at v1.15.0). This client has the predicate `TaskItem.isInAnytime`, no list.
- Upcoming: tasks with a date after today; a task with a deadline but no due date is listed on its deadline day [TODAY].

**Inbox** (for design.md's "tasks without a project"): "The Inbox holds tasks with **no project and no plan**. A due date, a start date or Someday takes a task out; clear it and the task comes back. Subtasks leave with their parent. A deadline alone doesn't." [TODAY "Where planned tasks go"]; a `sector` without due also takes it out [API "Task fields"]: upstream's `isScheduled` is "A do-on date, a start date, Someday or a time sector", any non-empty sector string (`U:web/src/lib/inbox.ts#L19-L21` at v1.15.0). A `day_part` alone does not. So a task with `project_id: null` and a due date is in Today/Upcoming, not in the Inbox.

### Search fields

- **There is no server search endpoint.** The official app searches **on the device, over local data**; nothing typed is sent to the server; it works offline and on encrypted accounts [SEARCH "Privacy"]. The only `search` route in the OpenAPI file is the map place search `/api/v1/maps/search` [OAS], [API].
- Fields searched by the official app: **tasks by title and note text** (open first, completed marked, deleted never), plus projects, labels, saved views; case- and accent-insensitive, prefix and in-order letter matching, at most 50 results [SEARCH].
- The filter language has `search: text` (title or notes contain text, ignoring case) and `notes: text` (notes only) [FILT "Terms"].
- So design.md's "Search titles and notes" is matched; offline search over the local copy is the normal, not degraded, mode. "Notes" here means `description` (the Markdown projection).

### Project nesting

Yes: sub-projects via `project.parent_id` at any depth, plus sections inside a project and subtasks via `task.parent_id` at any depth [API "Sub-projects", "Sections", "Subtasks"]. Orphans render at top level; ordering is `(position, id)` among siblings [SYNC]. The filter `##name` matches a project and all its sub-projects [FILT].

---

## 7. Rate limits, body limits, error format

| Limit | Value | Retry-After? | Source |
|---|---|---|---|
| Login, register, passkey, invite/reset previews (per IP) | 10/min shared window | no | [API "Behaviour notes"], [CLIENT] |
| Failed sign-ins per account | 10 in 15 min → 429 `account_locked` | yes | [API "Error codes"] |
| `POST /api/v1/app/token` | 20/min per address | — | [API] |
| Quick-add parse | 60/min per account | no | [CLIENT] |
| New comments | 60/min per account (sync and REST) | — | [SYNC "Comments"] |
| `/api/v1/sync` | **no documented per-account limit**; 429 can still come from a proxy or demo | — | [CLIENT "Work offline"] |
| `/sync/events` streams | 10 per account (oldest closed), 20 per client address, 2,000 per server → 503 `busy` | yes | [SYNC "Live updates"] |
| Password checks busy | 503 `busy` | yes | [API] |
| Request body | 4 MB (413 `too_large`); sync: 1,000 ops, 64 KB/value (256 KB `notes_doc`) | — | [API], [SYNC "Limits"] |
| Pull page | ≤ 1,000 ops, ~4 MB values | — | [SYNC "Paging"] |
| Demo instance | 600 ops/hour, 5,000 ops, values ≤ 4 KB → 429 `demo_limit` | — | [API] |

- **Retry-After is not sent by every limit**: use it when present (seconds or HTTP date), otherwise exponential backoff with jitter and a cap [CLIENT "Obey rate limits"].
- Recommended client cadence from the official apps: push 250 ms after an edit, poll every 30 s (5 min while the live stream is connected), backoff 1 s doubling to 30 s [SYNC "Exchange", "Live updates"]. A recommended floor for third-party pollers is an upstream open question [CLIENT "Open questions" 3].
- **Error format:** `{"error":{"code","message"}}` (+ optional `field`); unknown codes must be handled by HTTP status [API], [OAS `Error`]. 405 `method_not_allowed` with `Allow`; unknown path 404 `not_found`; a switched-off feature's routes answer 404 [API]. Error codes and their statuses are part of the v1 surface [STAB].
- Codes the client must map (architecture.md taxonomy): `unauthorized` (401), `insufficient_scope`, `token_restricted`, `forbidden` (403), `not_found` (404), `idempotency_conflict`, `body_changed`, `note_ahead`, `series_date_taken` (409), `too_large` (413), `rate_limited`, `account_locked`, `demo_limit` (429), `busy` (503), `internal` (500), `invalid_input`, `invalid_op`, `bad_request`, `scope_change` (400) [API "Error codes"].
- Deprecated routes send `Deprecation` and `Sunset` headers; none are deprecated as of 1.0 [STAB].

---

## 8. Push and device registration (facts for WP-06)

- **Web Push (browsers):** `GET /api/v1/push/vapid-key`, `POST /api/v1/push/subscriptions` `{deviceId, endpoint (https), keys:{p256dh, auth}, includeContent?}`, `DELETE /api/v1/push/subscriptions/{id}`, `POST /api/v1/push/test`. Browser `PushSubscription` format only; ≤ 20 subscriptions per account. `OPENTODO_PUSH=off` turns all `/api/v1/push/` routes into 404 [API "Reminders and push"]. Not usable for APNs.
- **iPhone push through the OpenTodo relay** (groundwork in 1.12.0, off by default; owner switch `push.apple_relay`, relay address `OPENTODO_APPLE_RELAY`) [CL 1.12.0], [API]:
  - `POST /api/v1/push/apple` `{deviceId, token, environment, dueToken, includeContent}` → 201 `{registration:{id, deviceId, includeContent, expiresAt, createdAt}}`; 403 `relay-off`, 502 `relay-unreachable`, 429 with `Retry-After` (5/hour/account).
  - `PUT /api/v1/push/apple/{id}/schedule` `{cursor, until}` → `{renew}`; `DELETE /api/v1/push/apple/{id}`; `GET /api/v1/push/apple/status`.
  - `GET /api/v1/push/apple/due` with the device's due token: reminders firing from 5 min ago to 1 min ahead.
  - **These routes are `session` only (cookie), not bearer tokens** (`x-opentodo-policy: signed-in.session-only`, `security: [{session: []}]`) [OAS], [API]. A token-only client cannot register as of v1.16.0.
- **The relay** (`internal/pushrelay`) holds the iPhone app's Apple push key; routes `POST /v1/register`, `POST /v1/wake`, `GET /v1/health`; protocol version 1 [RELAY protocol.go]. It sends to **one APNs topic per relay instance, default `app.open-todo.ios`** (the official app's bundle id, configurable in the relay's own config) [RELAY apns.go]. Payloads: background refresh `{"aps":{"content-available":1},"v":1}` (push type `background`, priority 5) and a due alert with loc-keys `PUSH_DUE_TITLE`/`PUSH_DUE_BODY`, `mutable-content`, category `opentodo.reminder` (push type `alert`, priority 10) [RELAY apns.go]. So the project's relay does **not** accept our bundle id; using it would need our own relay instance with our APNs key and topic, and the owner pointing `OPENTODO_APPLE_RELAY` at it (inference from the code; **confirm → upstream**).
- The official iOS app is a web-view app that schedules **local** notifications for the next 7 days and refreshes about hourly in the background; "no push service is involved" [IOS]. Its bundle prefix is `app.open-todo.ios` [IOS].
- Push subscriptions are device state on the server, never ops, never exported [SYNC "Reminders"].

---

## Ramble

> **Decided 2026-12-07 (WP-53, D5):** Ramble runs on the device, with Apple's on-device speech and language models. It does not use the server assistant below. The only server route it calls is `POST /api/v1/quick-add/parse`, once per proposed task, with that task's words. That route accepts API tokens, but whether it passes Cloudflare Access with the app's credentials is the same open check as for Quick Add (WP-05). Analysis, spike and owner decision: [ramble-options.md](ramble-options.md). This section stays as the reference for a later server-assistant option.

> **Status:** WP-07 research spike, written from upstream source. It has **not** been checked against the installed server yet, because the owner's server version is unknown. Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.17.0`** (commit `cb359c32`, which is `main` on 2026-12-07) unless another tag is named.
> Citation form: `U:<path>#L<n>` = `https://github.com/OpenTodoApp/OpenTodo/blob/v1.17.0/<path>#L<n>` (raw copy: `https://raw.githubusercontent.com/OpenTodoApp/OpenTodo/v1.17.0/<path>`). The published docs at `https://open-todo.app/developers/docs/api/` and `https://open-todo.app/docs/assistant-capture/` match these files (checked 2026-12-07).

### Upstream flow

Upstream, "Ramble" is not a separate API. It is the **in-app assistant** with a long-dictation microphone and the built-in skill **`capture`** ("Turn this into tasks").

1. **Dictate into the composer.** `useRamble` records with the recogniser the device already uses for voice capture. That is either "This browser" (browser speech recognition) or "This server's speech service". The transcript goes into the assistant's text field as **editable text, and nothing is sent until the person presses Send** (`U:web/src/app/assistant/useRamble.ts#L1-L5`).
   - The recording stops on the button, on Esc, after 8 s of silence, or after 5 min.
   - Spoken words are **not** turned into quick-add tokens.
   - With the server recogniser, audio is cut at pauses and at 55 s at the latest. Each piece goes to the transcription route in order (`U:openspec/changes/archive/2026-10-31-voice-ramble/design.md#L27`, `U:openspec/specs/voice-capture/spec.md#L142`).
2. **Send.** The text is sent as an ordinary assistant turn, `POST /api/v1/assistant/turn` with `skill: "capture"`. Up to 4 photos may go with it. Before the turn, the web client syncs (waiting at most 4 s), because the server reads only synced data (`U:web/src/lib/assistant.ts#L74-L75`, `U:docs/api.md#L2376-L2386`).
3. **The server runs the model.** The LLM call runs on the server against the owner's configured provider, or the member's own key: Anthropic, OpenAI, Gemini, or an OpenAI-compatible endpoint such as a local model. The answer is streamed back as server-sent events (SSE) and ends with at most one `changeset` (`U:docs/api.md#L2338-L2362`, `#L2388-L2414`).
4. **Review and apply on the device.** The client shows the change set as a reviewable list, applies the confirmed items locally as one undoable batch, and syncs them as ordinary ops. **The server never applies a proposal** (`U:web/src/lib/assistant.ts#L352`, `#L415`; `U:docs/api.md#L2414`).

The entry points are the assistant composer and the command palette entry "Ramble into tasks". None of this appears when the assistant is not available (`U:docs/assistant-capture.md`). Watch, Wear OS and real-time listening are out of scope upstream (`U:openspec/changes/archive/2026-10-31-voice-ramble/proposal.md#L28`).

**The upstream native apps do not call this API natively.** The iOS and Android apps are shells around the web app. The assistant "stays web inside the app" and uses the web view's session cookie (`U:mobile/README.md#L11`, `U:openspec/changes/native-surfaces/proposal.md#L34`).

#### Differences between releases (baseline v1.15.0, inside the v1.5.0 → v1.17.0 row)

| Release | What changed for Ramble | Source |
|---|---|---|
| < v0.10.0 | In-app assistant and `POST /api/v1/assistant/turn` exist, sessions only. Voice capture uses only the browser recogniser and only feeds quick add. No `capture` skill. | `docs/api.md` at v0.8.0 / v0.9.0 |
| v0.10.0 (2026-10-23) | Server speech-to-text: `POST /api/v1/voice/transcribe`, `GET/PUT /api/v1/settings/stt`, `POST /api/v1/settings/stt/test`, `speech: {connected, host?}` on `GET /api/v1/me`. | `CHANGELOG.md` [0.10.0]; commit `3db2b88d` |
| v0.20.0 (2026-11-02) | Ramble itself (`voice-ramble`): composer microphone, `capture` skill, `images` on the last turn message, `images` on `GET /api/v1/me/assistant`, `providers.compatible.images`. `useRamble.ts` is first added here (absent at v0.19.0). | commit `e408e44f`; `CHANGELOG.md` [0.20.0] |
| v1.4.0 (2026-11-10) | `open_proposal` (amend a proposal), `block` SSE events, cached-token usage fields, `memory_notice` (disclosure v6), and app sign-in (PKCE, `app`-scope tokens). | `docs/api.md` at v1.3.0 vs v1.4.0 |
| v1.5.0 → v1.17.0 | The assistant and speech parts of `docs/api.md` are **byte-identical** (diffed at v1.5.0, v1.10.0, v1.13.3, v1.16.0 and v1.17.0). Changes are web-only: one voice session controller (#2339, in v1.13.x), and the Android app hides the browser recogniser (#2547, v1.17.0). | `git log v1.0.0..v1.17.0` on the Ramble paths |

The `voice/transcribe` row in `docs/api.md` is the same at v0.20.0, v1.0.0, v1.10.0 and v1.17.0.

### Data flow and privacy

| Step | What leaves the device | Endpoint | Who processes it |
|---|---|---|---|
| Transcription, "This browser" (upstream default) | No audio to the OpenTodo server. The browser may send audio to its vendor. | none | Browser or OS recogniser (`U:openspec/specs/voice-capture/spec.md#L30`) |
| Transcription, "This server's speech service" | Audio pieces: `audio/webm`, `ogg`, `mp4` or `wav`, at most 60 s and 5 MB each. | `POST /api/v1/voice/transcribe?seconds=&language=de` → `{text}` | OpenTodo server passes the audio to the owner's OpenAI-compatible `/v1/audio/transcriptions` service (for example Speaches or whisper.cpp). Audio and text are held in memory only, with a 30 s timeout. Limit: 30 pieces per minute per account. (`U:docs/api.md#L1804-L1815`, `U:docs/self-hosting/speech-to-text.md#L53`) |
| Parsing into proposals | **Text** (the transcript as the user's message). Optional photos (JPEG, PNG, WebP or GIF; at most 4, each at most 3.75 MB). | `POST /api/v1/assistant/turn` (SSE) | OpenTodo server runs the tool loop against the LLM provider named by `provider_label` and `model` in `GET /api/v1/me/assistant`. Photos are held in memory only. (`U:docs/api.md#L2338`, `#L2384`) |
| Saving | Ordinary ops with device id `assistant:<device-id>` | `/api/v1/sync` | OpenTodo server (`U:docs/sync.md#L405`) |

- **No audio ever reaches the assistant route.** The turn request carries `messages[].text` and optional `images` only (`U:internal/assistant/provider.go#L33-L38`).
- **Each request has one response, streamed.** The response is `text/event-stream` with events `status`, `text`, `block`, `source`, `usage`, `changeset` and `done` (or `error`). Each event is flushed as it is written. The server timeout per turn is 5 min (`U:internal/httpapi/assistant.go#L27-L32`, `#L795-L808`).
- **Encrypted (E2EE) accounts.** The server refuses the turn with 409 `encryption_enabled`. Upstream runs an on-device loop instead: the browser calls the provider directly, with origins the owner allows (`U:docs/api.md` "On-device assistant for encrypted accounts").

### Capability detection

There is no single "Ramble" flag. A client combines these signals; there is no dedicated probe.

1. **Server version:** `GET /api/v1/health` → `{status, version, app_sign_in, app_sso}`. It needs no OpenTodo auth, but it still needs Cloudflare Access credentials if Access is on (`U:docs/api.md#L134`).
2. **Assistant available for this user:** `GET /api/v1/me/assistant` (any session or token). Ramble is possible when all of these hold:
   - `available: true`
   - `mode: "server"` (`"device"` means E2EE and needs the on-device loop)
   - `consented: true`. Otherwise show `fields` and `provider_label`, then `PUT /api/v1/me/assistant {"consent": true, "provider": "<provider>"}`; full and `app` tokens are allowed.
   - `reason` (`disabled`, `no_provider` or `encryption_enabled`) explains a false.
   - `images` says whether photos may be sent.
   (`U:docs/api.md#L2338-L2362`)
3. **`capture` skill present:** `GET /api/v1/assistant/skills` lists `{"id": "capture", …}` from v0.20.0 on. The list is empty when the assistant is unavailable (`U:docs/api.md#L2374`).
4. **Server speech service** (only needed if audio is sent): `GET /api/v1/me` → `speech.connected`. Otherwise `voice/transcribe` answers 409 `stt_not_configured`.
5. **Credential type (blocking for this app):** `POST /api/v1/assistant/turn` is **session-only**.
   - Any bearer token gets **403 `session_required`**. This includes `full` tokens and the `app`-scope tokens from app sign-in.
   - The route policy is `signedIn.SessionOnly()` (`U:internal/httpapi/assistant.go#L63`; `U:internal/httpapi/policy.go#L117-L121`). Bearer requests never carry a session (`U:internal/httpapi/middleware.go#L106-L107`).
   - Upstream's stated reason is that the assistant "cannot become a free model proxy for scripts" (`U:openspec/changes/archive/2026-10-12-in-app-assistant/design.md#L78`, `U:openspec/specs/in-app-assistant/spec.md#L118`).
   - Other turn errors: 404 `not_found` when the assistant is off, 403 `consent_required`, 429 `assistant_quota`, 409 `turn_in_progress`, 503 `assistant_busy` (with `Retry-After`), 409 `no_key` (`U:docs/api.md#L2386`).
   - **Consequence:** with the token sign-in planned in design flow 1, this app **cannot** call the assistant route on any upstream release up to v1.17.0. See Open questions.

### Proposals and confirmation

The `changeset` event looks like this (`U:docs/api.md#L2388-L2414`, struct `U:internal/assistant/loop.go#L130-L137`):

```json
{"items":[{"entity":"task","entityId":"…","create":true,"patch":{"title":"…","project_id":"…","due":{"date":"2026-10-16"}}},
          {"entity":"task","entityId":"…","patch":{"due":{"date":"2026-10-16"}},"base":{"due":{"date":"2026-10-09"}},"shared":false}],
 "limit":50}
```

- **Fields per item:** `entity`, `entityId`, `create`, `patch`, `base`, `shared`.
  - `patch` holds sync op-schema field values. The exact task fields come from WP-04's op schema, not from this section.
  - `base` holds the values the change was planned on. The client uses it for "changed since proposed".
- **Size:** at most 50 entities per change set. Beyond 50, the model offers to continue in a later turn.
- **Item types:** the `capture` skill proposes new tasks and changes to existing tasks ("already in your tasks") instead of duplicates. It may create projects and labels, and never trashes anything (`U:internal/agenttools/skills.go#L119-L133`).
- **Dates:** relative dates are resolved by the model using the request's `timezone` (an IANA zone). Items carry concrete dates.
- **When it arrives:** only after `done.stop_reason = end_turn`. `max_tokens`, `refusal` and `round_limit` produce no change set.
- **Web confirmation step:**
  - `reviewChangeSet` builds a checkbox list.
  - Items whose `base` no longer matches local data are marked stale and unchecked.
  - Items whose entity is gone are dropped, with a note.
  - `refreshReview` checks again right before applying (`U:web/src/lib/assistant.ts#L352-L410`).
  - Items can be edited. A follow-up turn can send the open proposal back as `open_proposal` (v1.4.0+).
  - Auto-apply is off by default. Even when on, it never applies creates (`AUTO_MAX = 3`; only `completed_at`, `due`, `priority` and `labels` on existing tasks), so a capture is always reviewed (`U:web/src/lib/assistant.ts#L446-L449`).
- **Saving N proposals:**
  - The checked items are applied as **one local batch**, one `mutateMany`, with device `assistant:<device-id>`. The inverse is stored for a one-step undo (`U:web/src/lib/undo.ts#L1-L6`, `#L30`).
  - The ops then go through normal sync. This also works offline once the proposal has arrived.

### Partial failures

- **The server writes nothing in the turn**, so a timed-out or broken stream cannot leave partial writes. The turn is simply repeated.
- **Stable IDs:** `entityId` for new entities is **generated by the server when it proposes** (`ids.New()`, or derived from `client_request_id` if the model passes one) and is fixed inside the change set (`U:internal/agenttools/write_helpers.go#L341-L346`). Re-applying the same item writes the same entity, so it cannot create a duplicate.
- **Op deduplication:** `/api/v1/sync` stores ops with `INSERT OR IGNORE` on op id. Resent ops are counted as `duplicates`, not applied again. Ops the author may not write are listed in `rejected`, per op. A schema-invalid op rejects the whole batch with 400 `invalid_op` (`U:docs/sync.md#L443`, `#L405`).
- **What this app must do** (refines the rule in architecture.md):
  - Persist the received change set (with its server-supplied `entityId`s) before showing the review.
  - Write the selected items as one local transaction into the outbox, with op ids generated once.
  - The existing sync retry then gives "no duplicates on retry".
  - Only a **new turn** produces new ids. The `capture` skill reduces duplicates by searching existing open tasks, but only against data that has already synced.

### On-device transcription option

- **The server accepts a text-only path, unchanged.** The assistant turn already takes only text (plus optional photos). An on-device transcript sent as `{"messages":[{"role":"user","text":"<transcript>"}],"timezone":"Europe/Berlin","skill":"capture"}` is exactly what the web client sends with the "This browser" recogniser. No server change is needed for text-only (`U:docs/api.md#L2376-L2382`). The text limit is 256 KB per conversation; 5 min of speech is about 5 KB.
- **Apple SpeechAnalyzer / SpeechTranscriber** (iOS, iPadOS, macOS, Mac Catalyst, visionOS and tvOS 26.0; **not watchOS**). Source: `https://developer.apple.com/documentation/speech/speechtranscriber`, `…/speechanalyzer` (fetched 2026-12-07).
  - The models are system assets downloaded once from Apple's servers and then shared (`…/speech/assetinventory`). Audio processing is on device; the one-time asset download needs network.
  - `DictationTranscriber` is the fallback for older devices. It supports only locales that `SFSpeechRecognizer` supports on device (`…/speech/dictationtranscriber`).
- **German:**
  - On device: `SpeechTranscriber.supportedLocales` is a runtime list (empty on unsupported devices). German is expected but **unverified**; check `supportedLocales` and `installedLocales` on a real iPhone and Mac with Xcode 27 (owner / WP-device).
  - Server side: titles keep the user's wording, so German titles stay German. How well German relative dates are resolved depends on the owner's chosen model (**unknown**; test with the owner's provider).
  - The server speech route takes `language` as two lowercase letters (`de`) (`U:internal/httpapi/speech/speech.go#L123-L141`).
- **Audio upload (alternative):** `voice/transcribe` accepts `full` and `app` tokens (`U:internal/httpapi/speech/speech.go#L40`). A native client would cut pieces of at most 55 s, send them in order and join the text. It only works if the owner connected a speech service.

### Cloudflare limits

Current Cloudflare values (`https://developers.cloudflare.com/fundamentals/reference/connection-limits/`, modified 2026-12-06; `…/support/troubleshooting/http-status-codes/cloudflare-5xx-errors/error-524/`; `…/cache/concepts/default-cache-behavior/`):

- **Proxy Read Timeout: 125 s**, then HTTP 524. This is no longer 100 s; cloudflare.md needs updating. Only Enterprise can change it.
- **Proxy Write Timeout: 30 s**, then 524.
- **Maximum request body:** 100 MB on Free and Pro, 200 MB on Business.
- **Tunnel:** with Cloudflare Tunnel, the CDN timeouts and the `cloudflared` origin timeouts both apply; the shorter one wins.

| Request | Typical size | Server limit | vs Cloudflare |
|---|---|---|---|
| Transcript turn | about 5 KB | 256 KB of text | fine |
| Turn with photos | at most 16 MB | 16 MB | fine |
| Audio piece, AAC 64 kbit/s, 55 s | about 440 KB (estimate) | 5 MB / 60 s | fine |
| Audio piece, WAV 16 kHz/16-bit, 55 s | about 1.8 MB (estimate) | 5 MB / 60 s | fine |

- **Body size never binds.** The server's own limits are far below Cloudflare's.
- **Latency:**
  - A speech piece has a 30 s server timeout, so it stays well under 125 s.
  - A turn may run up to 5 min, but it streams SSE and flushes each event.
  - Cloudflare documents 524 as "no HTTP response within 125 s". Whether a gap of more than 125 s *inside* an already started stream also ends it is not stated. The first byte is only flushed with the first event, so a slow local model with no token or tool call within 125 s risks a 524 (**verify in WP-05**).
  - Cloudflare's default "Response Body Buffering: Standard" may inspect a prefix of the response; whether it delays SSE is **unknown** (WP-05).
- **No polling.** Upstream has no job or polling endpoint for turns. A 524 or a dropped stream means the client repeats the turn. That is safe, because a turn writes nothing.

### Recommendation for decision D5 (audio vs on-device transcript)

**Recommend: on-device transcript (SpeechTranscriber, falling back to DictationTranscriber), editable, sent as text only.** Do not upload audio in v1.

- It matches upstream's default ("This browser" recogniser). The assistant route only ever receives text either way.
- Audio never leaves the device, and the privacy screen can say so in one sentence: "Your words are transcribed on this device; the text goes to your OpenTodo server and to <provider_label> to suggest tasks."
- There is no 55 s chunking, no 5 MB/60 s limit, no 30/min rate limit, and no dependency on the owner running a speech service. Transcription works offline. Upload size and Cloudflare 524 stop mattering for transcription.
- Optional later: offer "This server's speech service" when `me.speech.connected` is true and on-device German is unavailable.

**D5 does not unblock Ramble on its own.** The assistant turn is session-only (see Capability detection). The owner needs a second decision (proposed **D5b**, see Open questions). Until then, Ramble stays hidden for token sign-ins.

### Open questions

| # | Question | Who can answer |
|---|---|---|
| 1 | Installed server version, and whether the assistant is enabled (`GET /api/v1/me/assistant` → `available`, `mode`, `provider_label`). Ramble needs v0.20.0 or later. | Owner / `env:server` |
| 2 | **D5b, session-only turn route.** Options: (a) ask upstream to accept `app`-scope tokens on `POST /api/v1/assistant/turn` (they are minted only by the interactive PKCE app sign-in, not by scripts); (b) get a session cookie natively via `POST /api/v1/auth/login` (+ `auth/mfa`; send no `Origin`, use a JSON body). This doesn't work for passkey- or SSO-only accounts; sessions last 90 days by default (`U:internal/config/config.go#L215`, `U:docs/api.md#L71-L81`); (c) host the server's web assistant in a web view, as upstream's own apps do; (d) no Ramble in v1. | Owner decides; upstream maintainers for (a) |
| 3 | App sign-in redirects to the fixed scheme `opentodo://signed-in`, which belongs to the official app (`U:docs/api.md#L83-L124`). Can a third-party client use it (`ASWebAuthenticationSession` intercepts its own callback scheme), and is that acceptable? | Upstream maintainers / WP-04, WP-15 |
| 4 | Is the account end-to-end encrypted? If so the server refuses turns (409), and Ramble would need the on-device provider loop. | Owner |
| 5 | Is a speech-to-text service connected (`GET /api/v1/me` → `speech.connected`)? This only matters for the audio option. | Owner |
| 6 | Does SSE pass Cloudflare Tunnel and Access unbuffered, and does a stream with a gap over 125 s survive? | WP-05 (record on the real test server) |
| 7 | Does `SpeechTranscriber.supportedLocales` include `de_DE`, and on which of the owner's devices? | **Answered for the Mac (WP-53, 2026-12-07):** on macOS 27.0.1 (M1 Max), `de_AT`, `de_CH` and `de_DE` are supported and installed for `SpeechTranscriber` and `DictationTranscriber`. iPhone still to check in WP-52 |
| 8 | Mapping of change-set `patch` fields (task, project, label, section) onto this app's op schema and outbox. | WP-04 |
| 9 | German date resolution and title quality with the owner's provider and model. | Owner + WP-07 follow-up test on a demo account |

---

## Repeating tasks: complete, skip, reopen and reschedule (D9)

> **Status:** researched for issue #221 (owner decision D9, 2026-12-08: build it for v1 on the server's real behaviour); approved by the owner on 2026-12-08 (PR #222), with the limits listed there accepted for v1 and kept in issue #223. Reopening a skipped record re-checked for issue #83 on 2026-12-09, and the owner decided on 2026-12-10 that this client hides skipped records as upstream does (below). Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`**, the installed version, read from a read-only checkout of that tag. Citation form as in the rest of this document: `U:<path>#L<n>` = `https://github.com/OpenTodoApp/OpenTodo/blob/v1.15.0/<path>#L<n>`.

### What the web app writes

The web app plans every action on a series itself, with the full rule grammar, and writes ordinary sync ops in one batch ("the next due date is a pure function of the rule and dates every device shares", `U:docs/sync.md#L196`). The server holds the same planning as a port, pinned to the app by shared fixtures (`U:internal/sync/occurrences.go#L12-L18`).

| Action | What the app writes, in one batch | Its Undo |
|---|---|---|
| **Complete** a series (the checkmark of its row, the detail) | An *occurrence record*: a new task with the id `NameID("occurrence", seriesId + ":" + date)`, the series' fields as they stand on that date, `recurrence: null`, `series_id`, `occurrence_date` and `completed_at`; and on the series, `due` moved to the next occurrence that has no record (time and zone kept), with `deadline` and a start date moved by the same number of days (`U:web/src/lib/recurring.ts#L191-L203`, `#L276-L295`; `U:web/src/lib/ops.ts#L1355-L1382`). A rotating series also passes `assignee_id` on (`U:web/src/lib/recurring.ts#L297-L301`). At the end condition the series completes like a plain task (`U:web/src/lib/recurring.ts#L281`, `#L285`). | The series' fields back, and the new record trashed and marked undone: `deleted_at`, `completed_at: null`, `skipped: true`, so no live record makes that date an exception and the Trash leaves it out (`U:web/src/lib/undoActions.ts#L83-L99`, `U:web/src/lib/bulk.ts#L38-L50`, `#L185-L197`, `U:web/src/lib/undo.ts#L39-L46`). A later tick revives the record. |
| **Skip** (Shift+K, the detail's Skip) | Only the series' dates move to the next occurrence (calendar rules by the schedule, completion-relative rules as if completed today); a habit also writes that day's record with `completed_at` and `skipped: true`. Skips never count towards `for N times`; the last occurrence cannot be skipped (`U:web/src/lib/recurring.ts#L303-L337`, `U:docs/recurrence.md#L135-L142`). | The series' dates back; a habit's new record goes back to an open occurrence on its date (`U:web/src/lib/undoActions.ts#L256-L289`). |
| **One occurrence alone** (calendar menu, the occurrence panel: complete, skip, move, edit) | The record of that date (open, done or skipped); on the current occurrence the series also moves on; a later date writes only its record; an existing record is updated in place (`U:web/src/lib/seriesPlan.ts#L77-L126`). | The record goes back to "the untouched open occurrence on its date", never to the Trash (`U:web/src/lib/occurrenceActions.ts#L1-L6`, `#L48-L73`). |
| **Reopen** an occurrence record | `completed_at: null`, to which every local write adds `completed_by: null` in the same batch (`withCompletedBy`: "null when reopening"); `skipped` is left as it is. It becomes an open occurrence of its date, the series is not moved back (`U:web/src/lib/ops.ts#L1284-L1292`, `#L376-L391`, `#L497-L498`, `U:docs/recurrence.md#L153-L155`). A record without `completed_at` is open whatever `skipped` holds (`U:web/src/lib/recurring.ts#L63-L66`, `U:internal/sync/occurrences.go#L64-L73`). | Ordinary field undo. |
| **Change a series' due date** (When, dragging, the Due action) | `due`, with `deadline` and a start date moved by the same number of days (`U:web/src/lib/seriesDates.ts#L54-L58`). A date that already has a record of the series or of another piece of its split lineage (done, skipped or moved) is refused before anything is written, with "{date}: already done", "{date} was skipped" or "{date} was moved" (`U:web/src/lib/seriesDates.ts#L19-L35`, `U:web/src/lib/recurring.ts#L141-L152`, `U:docs/recurrence.md#L213-L227`). In a series edit (the task panel, the calendar and timeline, the Schedule sheet: `updateTask`, `calendarEditUndoable`, `seriesEditUndoable`) a new time or zone also goes to the open records that still hold the series' previous time and zone, in the same batch (`U:web/src/lib/seriesPlan.ts#L155-L175`, `U:web/src/lib/ops.ts#L1177-L1202`, `#L1257-L1261`, `U:web/src/lib/undoActions.ts#L127-L139`, `#L195-L211`); the Due action and the When picker's Do on row (`dueUndoable`, `doOnUndoable`) write the series alone (`U:web/src/lib/undoActions.ts#L574-L579`, `#L653-L661`). | Ordinary field undo of the whole batch, carried records included; a record done or skipped since, or whose due changed again, is left (`U:web/src/lib/undo.ts#L63-L65`, `#L277-L290`). |
| **Clear a series' due date, park it in Someday** | A `due: null` on a series also writes `recurrence: null`: "A recurrence rule needs a due date; clearing the date ends the repetition" (`U:web/src/lib/ops.ts#L1153-L1159`). Someday writes `start: "someday"`, `due: null` and `evening: false` through the same path (`U:web/src/lib/ops.ts#L1267-L1273`), "and so ends the repetition" (`U:docs/recurrence.md#L85-L87`). | Parking a series records no undo step (`U:web/src/lib/undoActions.ts#L595-L606`). |

A device that finds a series due on one of its exception dates (it rolled before another device's record arrived) writes the series' `due` to the next free occurrence after a pull (`U:docs/sync.md#L198`).

### What the server offers

The server runs the same planning behind REST routes. Each request is applied as one strict batch through the op log (`U:internal/httpapi/occurrence_actions.go#L13-L18`, `#L110-L155`):

| Route | What it does | Source |
|---|---|---|
| `POST /api/v1/tasks/{id}/occurrences/{date}/complete`, body optional `{"completed_at": <ms>}` | Completes the occurrence of `date`. On the current occurrence: the record (the series' fields copied, `completed_at`, `skipped: false`) and the series' `due`, `deadline` and start moved to the next free date, with the series' relative reminders' `fire_at`; at the end condition the series completes instead and no record is written. On a later date only its record. A date that already has a record updates that record and leaves the series. Answers the record as a task (the series when it ended). | `U:internal/sync/occurrences.go#L339-L404`, `#L406-L418`; `U:internal/httpapi/occurrence_actions.go#L84-L88`, `#L113-L155`; `U:docs/api.md#L802` |
| `POST /api/v1/tasks/{id}/occurrences/{date}/skip` | Skips it: on a plain series' current occurrence the series moves on and no record is written (the answer is then the series); a habit, or a later date, gets a record with `completed_at` and `skipped: true`. | `U:internal/sync/occurrences.go#L383-L402`; `U:docs/api.md#L803` |
| `PATCH /api/v1/tasks/{id}/occurrences/{date}` | Moves (`due`) or edits one occurrence alone; refuses the record's identity and state fields. | `U:internal/httpapi/occurrence_actions.go#L26-L28`, `#L57-L83`; `U:docs/api.md#L804` |
| `PATCH /api/v1/tasks/{id}` with a non-null `completed_at` | The same completion for the current occurrence, without naming a date; also passes a rotation on. | `U:internal/httpapi/collections.go#L548-L556`, `U:internal/sync/recurring.go#L41-L107`, `U:docs/api.md#L760-L766` |
| `GET /api/v1/tasks/{id}/occurrences?from=&to=` | Read only: the current, projected and recorded dates. | `U:docs/api.md#L778-L782` |

- **Who may call them:** ordinary task writes; a signed-in session or a `full` or `admin` token; `403 forbidden` for a viewer of a shared project (`U:docs/api.md#L808`).
- **Errors:** `400 not_an_occurrence` for a date before the current occurrence, a date the series does not produce, or a later date of a rule that repeats after completion; `400 not_recurring` for a task without a rule, a completed or a deleted one; `400 invalid_input` for a malformed date; `404 not_found` (`U:internal/httpapi/occurrence_actions.go#L94-L105`, `U:docs/api.md#L808`, `#L2892-L2893`).
- **The current occurrence** is the series' due date, or the next free date when another device's record made the due date an exception; a series without a due date stands on the server's today (`U:internal/sync/occurrences.go#L175-L196`).
- **"Today" is the server's local date** (the container's time zone; the account's day start is not applied). It decides where a completion-relative rule counts from and where an overdue series catches up to (`U:internal/httpapi/occurrence_actions.go#L94`, `U:docs/api.md#L766`); see Q8.
- **A repeated request is safe.** After a completion or skip of the current occurrence the series stands on a later date, so the same request again is `400 not_an_occurrence` and writes nothing (`U:internal/sync/occurrences.go#L344-L359`; derived from the code, not stated in the docs).
- **What comes back through sync:** the ops the route wrote, stamped with the server clock and the device `server:<boot id>` like every REST write ([SYNC "REST writes"]): the record's fields, the series' `due`, `deadline`, start (and `assignee_id` for a rotation), the reminders' `fire_at`, and `completed_by` for the signed-in account, which the strict batch adds to every completion (`U:internal/sync/service.go#L278-L320`). A device pulls them like any other device's ops.
- **No undo route.** Nothing takes an occurrence action back over REST; `PATCH` of a record with `completed_at: null` reopens it as an open occurrence and leaves the series where it is (`U:docs/api.md#L766`). Upstream's Undo is client-side ops (table above). A strict REST batch refuses moving a series onto a date with one of its records (`409 series_date_taken`), but "a batch that trashes a record and moves the series onto its date (an undo) is accepted", and sync never refuses such a move (`U:internal/sync/series_move_check.go#L9-L17`, `#L48-L50`).
- On an end-to-end encrypted account the server cannot copy the title and notes into the record; the next unlocked device fills them in (`U:docs/api.md#L806`, `U:internal/sync/occurrences.go#L240-L261`). Dayline does this after a pull, for live records under the ID derived from the series and the date, once per record and session (`EncryptedOccurrences.fill`, issue #81). For encrypted accounts, completing or skipping requires server 1.25.1 or later. A personal series can contain encrypted title and notes only. A shared series needs a confirmation for that occurrence. Only the session that received consent can fill missing text on the shared record. See [recurrence-1.1.md](recurrence-1.1.md#encrypted-accounts).

### What this client does (proposal for D9)

This client does not plan a series' dates (issue #221: "No recurrence grammar parsing on the client beyond what the server documents"), so it cannot work out the next date itself. Since issue #312 it reads a rule's text to set one (canonical form, first date, the form older devices read; "Setting, changing and stopping a rule" below), and nothing more. It lets the server plan and writes only what needs no next date:

| Action | This client | Why |
|---|---|---|
| Complete or skip the current occurrence (lists, row actions, detail, Mac, Watch, notification actions) | `POST /api/v1/tasks/{id}/occurrences/{date}/complete` or `/skip`, `{date}` = the series' due date as this device has it, body `{"completed_at": <ms>}`. The outbox is sent first, and the action is refused while the series still has unsent changes. Then a sync run pulls the result. **Needs a connection:** offline, or on any failure, nothing is written locally and the user sees why; the client never guesses the next date. Without a connection the failure says that completing or skipping a repeating task needs one, with Retry; a `403 forbidden` (a viewer of a shared project) has its own message and no Retry (issue #223). **A lost answer:** a repeat is refused with `not_an_occurrence`, or with `not_recurring` when the first request ended the series; after a complete pull the action counts as done when the store shows what it wrote: the record of that date with the request's `completed_at` (a completion, a habit's skip), the series' own `completed_at` with that time (its last occurrence), or for a plain series' skip, which writes no record, the series' `due` moved past that date (with a rule that repeats after completion, to any other date) by a REST write (device `server:…`, below) newer than the due it had, with no record on that date. Retry after a request that got no answer pulls first and compares with the series as it was before that request: an applied action is not sent again, the same date is sent only while the series' `due` and `completed_at` are unchanged, and otherwise nothing is sent (issue #10, [recurrence-1.1.md](recurrence-1.1.md)). | The server plans exactly what the app plans. The explicit date turns a repeat after a lost answer, or a late delivery after the series moved on elsewhere, into `not_an_occurrence` instead of a second completion. A skip by another device through sync carries that device's id, so it is not taken for this one's. |
| Not offered on a series | Without a due date (the server would pick its own today), completed or deleted. A viewer's request is refused by the server (`403 forbidden`) and shown as not allowed by the account's role, not as a conflict. | |
| Undo of a complete or skip | Sync ops in one batch, which works offline: the series' `due`, `deadline` and start back to what they were (with the relative reminders' `fire_at`, as every due change); a record the action created: `deleted_at`, `completed_at: null`, `completed_by: null`, `skipped: true`; a record that existed: its `completed_at` and `skipped` back; a series the action ended: `completed_at: null`. Undo first waits until the action's ops were pulled, so its own ops are newer. Redo sends the same request again. | The web app's undo of a completion (`completeUndoable`). For a habit's skip the web app leaves an open record instead (table above); this client trashes it the same way, which needs no repair of the series afterwards (owner decision 2026-12-10, issue #223 item 1, below). |
| Reopen a done or skipped occurrence record | `completed_at: null` and `completed_by: null`; the refusal of a skipped record is lifted | `setTaskCompleted(false)` with `withCompletedBy`: the same two ops; a record without `completed_at` is open. See "Reopening a skipped record" below. |
| Change a series' due date | `due` plus `deadline` and a start date moved by the same days, one batch, with the reminder ops of any due change. Refused on a date with a live record of any piece of the series' split lineage, or the last date of an earlier piece that ended (`seriesDateTaken`). A new time or zone also goes, in the same batch, to every open record of the series whose due still has the previous time and zone: the record keeps its date and gets the new time and zone, or its date alone when the new due has no time, with its relative reminders' `fire_at`. Undo writes the series' and those records' dues back, leaving a record that was deleted, done or skipped since or whose due changed again. | `duePatch`, `seriesDateRefusal` (`lineageRows`, `exceptionOn`), `planCarry`; issue #223 items 3 and 4, below. This client has one write for a due change, so it carries on every one, also where the web app's Due action and Do on row would not. Like upstream, a record is a task whose ID is the one derived from the series and its date (`NameID("occurrence", seriesId + ":" + date)`, `U:web/src/lib/recurring.ts#L47-L51`, `#L73-L80`, `U:web/src/lib/ids.ts#L57-L68`); a copy with the same `series_id` is neither checked nor carried. A rule that repeats after completion is still refused on a recorded date (upstream lets it move; this client cannot read the rule). |
| Clear a series' due date, park it in Someday | The same write as for any task plus `recurrence: null` in the batch. Undo restores the rule and the dates. | `fullPatch`, `parkTask`. Upstream records no undo for parking a series; restoring the old fields is an ordinary field undo. |
| Repair a series standing on a recorded date (written without a user action; owner decision 2026-12-10, issue #223 item 5) | After every pull that brought ops, and before Complete or Skip on such a series: an open series whose due date has a live record of any piece of its split lineage (`WriteSafety.isException`) reads `GET /api/v1/tasks/{id}/occurrences?from=<due date + 1 day>&to=<due date + 366 days>` and takes the first occurrence with `state: projected` and its own `series_id`. While a range lists no `current` or `projected` date, it reads the next 366 days, at most four ranges in total (`repairRangeLimit`, 1,464 days; issue #10), and before each further range it checks that the series still has the due that was read and may be repaired. A `projected` or `current` date of a later piece ends the search: this piece has ended. A `current` date of the series itself means that it was moved on the server: nothing is written. It writes the date it found through the due change above, in one batch: `due` with that date (time and zone kept), `deadline` and a start date moved by the same days, the cleared time sector and the reminder ops, only while the series still has the due that was read; no undo entry. Skipped: a rule that repeats after completion (the canonical rule contains `after completion`), a series in a project where the account is a viewer (the sync answer's `memberships`), a series with unsent changes. With no `projected` date in the answer (the end condition, the end of a split piece, or past the last range) nothing is written, and the next pull does not ask again until the due changes or the app restarts. A failed or cancelled read writes nothing either, and a later pull starts over. Complete and Skip then name the date the series moved to; a retry after a lost answer names the first attempt's date. **Differences from upstream:** "today" is the server's date (the container's zone, no day start), which matters only when an overdue series catches up; a series with no free date left is not completed here (upstream completes it, with its open subtasks unless the account keeps them); a split piece whose stored `until` is later than its derived end keeps it (upstream rewrites `recurrence` with that `until`, which needs the grammar); in a `for N times` series whose due date holds a skipped record the server's list counts one occurrence more than upstream's repair near the end. | Upstream's devices repair after a pull: "the value is a function of synced rows, so concurrent repairs write the same value" (`U:docs/sync.md#L198`); "Any device that may edit the task then moves it to the next free date" (`U:docs/recurrence.md#L208-L210`); the web app's `seriesUpkeep` (`U:web/src/lib/seriesRepair.ts#L43-L84`, a viewer's series skipped at `#L63`) and `planRepair` (`U:web/src/lib/seriesPlan.ts#L188-L202`, only rules that do not repeat after completion, `actsOnFuture` `#L49-L51`; the dates moved by `moveDates`, `U:web/src/lib/recurring.ts#L191-L197`). The server's first projected date is that next free date (`U:internal/httpapi/occurrences.go#L148-L191`, `U:internal/recurrence/occurrences.go#L27-L72`). Until the repair is pulled elsewhere, the server already acts on the next free date (`U:internal/sync/occurrences.go#L183-L196`), so a device that has not repaired names a date before the current one and gets `not_an_occurrence` (`#L315-L320`); repairing first avoids that. Where the server's date and the device's day differ, last-writer-wins keeps one of two valid free dates. |
| App Intents' Complete Task | The same request through the repository (`CompleteTaskAction`); offline it answers that a connection is needed, and a series without a date is refused as before. | |
| Widgets (not on `main` yet) | A widget's Complete on a series needs the same request and a connection when it runs. | |

### Reopening a skipped record (issue #83)

Issue #83 asked whether reopening a skipped record must also clear `skipped`. Re-checked against upstream `v1.15.0` on 2026-12-09, from the source; not yet watched on the owner's test server.

- **What a reopen writes:** `completed_at: null` and `completed_by: null`, nothing else. `setTaskCompleted(false)` writes `{completed_at: null}` (`U:web/src/lib/ops.ts#L1284-L1292`), and `mutateMany` passes every batch through `withCompletedBy`, which adds `completed_by: null` to a patch that reopens (`U:web/src/lib/ops.ts#L376-L391`, `#L497-L498`). `skipped` stays `true`, and that is fine: the web app and the server both read a record without `completed_at` as open, whatever `skipped` holds (`U:web/src/lib/recurring.ts#L63-L66`, `U:internal/sync/occurrences.go#L64-L73`). Ticking the reopened record again is a plain completion, `completed_at` alone (`planCompletePlain`, `U:web/src/lib/ops.ts#L1338-L1346`), so it reads as skipped again, not as done. This client writes the same ops in both steps (since PR #222).
- **The web app never offers it for a skipped record.** "A skipped occurrence is not shown anywhere apart from a habit's grid; there is no 'restore' for it after the Undo is gone" (`U:docs/recurrence.md#L528-L529`), and "a skipped record is not a completion: it is not listed in Completed, does not match `completed` filters" (`#L140-L141`). A habit's day is changed in its grid with Done, Tiny version, Skipped or Clear, which write the record of that date or trash it (`#L415-L419`); none of them reopens it.
- **What this client shows (owner decision, 2026-12-10; this subsection is approved):** a skipped record is not a completion, as upstream says. The Completed list, a project's Show Completed and completed today (and so the Watch) leave it out and don't count it (`CompletedList.isCompletion`, `CompletedToday`, the stores' completed queries). Nothing is deleted. Until then this client listed skipped records like done ones, with a circle that reopened them. Skipped records exist only for habits and for a later date skipped alone (the web app's occurrence panel); this client's Skip on a habit has the server write one. A skipped record reopened on another device (`completed_at: null`) is an open occurrence again and shows in the open lists. Search still lists completed tasks, skipped records included; it shows a skipped record as **Skipped** (German "Übersprungen"), not as done, and its action is **Undo Skip**, the reopen above (issue #417). The row reads the status the server sends, `completed_at` with `skipped`; nothing else decides it.
- **Optional check from the issue:** on the test server, skip an occurrence of a habit in the web app, reopen it there, and see Dayline show it as an open occurrence of that date (this client no longer offers the reopen itself). Nothing in the source suggests another write.

### Follow-ups researched for issue #223

> **Status:** researched for issue #223 in the same read-only checkout of upstream **`v1.15.0`** (citations as above). **Owner decisions 2026-12-10:** item 1 stays as it is (the record is trashed); item 3 carries the time as upstream does; item 4 checks the lineage, because upstream does; item 5 repairs like the web app with the server's dates (option B of the research on issue #223); item 2 stays open. Items 3, 4 and 5 are implemented (issue #223, the table above).

1. **Undo of a habit's skip.** The web app's skip (`skipNow`, `U:web/src/lib/undoActions.ts#L255-L287`) records one undo step whose base, for a record the skip created, is the record's own fields with `completed_at: null` and `skipped: false` (`#L282-L285`): Undo writes `completed_at: null` and `skipped: false` on the record, which stays live as an open occurrence of its date, and the series' dates back. "Undo right after a skip turns the record back into an open occurrence on its date", because "a record is never moved to the Trash by the app, because a purged record could never be written again" (`U:docs/recurrence.md#L188-L191`). After that the series stands on a date that has a live record, an exception date: the server acts on the next free date instead (`U:internal/sync/occurrences.go#L183-L196`), and a device that finds the series there writes its `due` to the next free occurrence after a pull (`U:docs/sync.md#L198`, `PlanRepair` in `U:internal/sync/occurrences.go#L420`). This client cannot work out that date (no rule grammar), so with the web app's undo the series and the open record would both be listed on that day until another device repairs it. **Decided (owner, 2026-12-10):** keep trashing the record (`deleted_at`, `completed_at: null`, `completed_by: null`, `skipped: true`, as for the undo of a completion); the series goes back to its date with no live record on it, so nothing needs a repair.
2. **"Today" for completion-relative rules.** The routes' body `completed_at` only sets the record's completion time (`U:internal/httpapi/occurrence_actions.go#L84-L88`); "today" is `localToday(s.now())` (`#L94`), which is `zoned.LocalToday`: `now.Local().Format("2006-01-02")` (`U:internal/httpapi/values.go#L22`, `U:internal/zoned/due.go#L76`), the container's local date. No route takes the account's day start or zone, and the same holds for `PATCH /api/v1/tasks/{id}` (`U:internal/httpapi/collections.go#L549`). A client cannot change it. **Owner question:** Q8 (the container's time zone); otherwise an upstream request.
3. **Carrying a new time or zone to open records.** `planCarry` (`U:web/src/lib/seriesPlan.ts#L144-L175`): with a change of the series' `due` time or zone, every open record (from a split date on, for a split) whose `due` still has the series' previous time and zone gets its own date with the new time and zone (`{date}` alone when the new due has no time); done and skipped records, notes and record dates never change. Plain field ops in the same batch, no grammar. The batch's write adds what every due change adds: the cleared time sector and the `fire_at` of the record's relative reminders (`U:web/src/lib/ops.ts#L478-L486`, `#L668-L691`). Undo reverses the batch; a record done or skipped since, or whose due changed again, is left (`U:web/src/lib/undo.ts#L63-L65`, `#L277-L290`). **Decided (owner, 2026-12-10):** carry it as upstream does instead of refusing. Implemented: `WriteSafety.carriedDues`, undo and redo in `LiveRepository` (`CarryPlan`). This client never splits a series, so there is no split date; and it compares the record's due with what the carry wrote instead of a field clock.
4. **The taken-date check over a split series.** "The pieces of a lineage (the root and every task whose `split_from` chain leads to it) … records of any piece are exceptions of all" (`U:docs/sync.md#L200`); `split_from` is `null` or `{"series": id, "date": "YYYY-MM-DD"}` (`U:docs/sync.md#L64`, `U:docs/api.md#L711`; lineage: `U:internal/sync/lineage.go#L35-L80`). This client keeps `split_from` only as a register. Upstream's own check reads the whole lineage: `seriesDateRefusal` takes `lineageRows(id)` (the pieces of the lineage and their records, `U:web/src/lib/lineageRows.ts#L8-L16`) and asks `exceptionOn`, whose exception dates are the records of every piece plus the last date of an earlier piece that ended (`U:web/src/lib/seriesDates.ts#L26-L35`, `U:web/src/lib/recurring.ts#L103-L133`, `#L141-L152`; pieces and their ranges: `U:web/src/lib/lineage.ts#L18-L73`). **Decided (owner, 2026-12-10):** check it the same way, since upstream does. Implemented: `WriteSafety.isException` and `SeriesLineage`, a port of `lineageOf` (at most 50 pieces) and `pieceEnd`.
5. **Repairing a series that stands on a recorded date.** No REST route repairs a series, and the server never writes a repair: `PlanRepair` (`U:internal/sync/occurrences.go#L420-L454`) has no caller in v1.15.0 except the shared fixture test (`internal/sync/series_fixture_test.go`); the refusal of a strict REST move onto such a date (`409 series_date_taken`) uses `ExceptionOn` (`U:internal/sync/series_move_check.go#L76`), not `PlanRepair`. (This item said before that `PlanRepair` runs on the server to refuse such moves; that was wrong.) Devices repair after a pull (`U:docs/sync.md#L198`, `U:web/src/lib/seriesRepair.ts`). The date needs the rule grammar, but the server lists it: the first `projected` date of `GET /api/v1/tasks/{id}/occurrences` (`U:internal/httpapi/occurrences.go#L148-L191`), if need be in a later range. **Decided (owner, 2026-12-10):** repair like the web app with the server's dates. Implemented: `LiveRepository+SeriesRepair.swift`, the row "Repair a series standing on a recorded date" in the table above, with its differences from upstream.
6. **Occurrence actions offline.** The web app plans them on the device with the grammar; the server has no queue for them. Without the grammar this client cannot do them offline; it says so and offers Retry (above).

### Setting, changing and stopping a rule (issue #312)

> **Status: contract change, approved by the owner on 2026-12-10 (PR #316): all six points below as recommended.** Researched for issue #312 in the read-only checkout of upstream **`v1.15.0`** (citations as above). Everything below is implemented in the pull request of issues #312 and #313.

**What the web app writes.**

- **A rule on an existing task** (`setRecurrence` → `planRecurrence`, `U:web/src/lib/ops.ts#L1415-L1453`): the typed text is read with the grammar; a text that is not a rule writes nothing ("Not a rule I understand: {error}. The previous rule is kept.", `U:web/src/app/RecurrenceField.tsx#L137`). The patch is `recurrence` = the canonical rule in the form a 1.0 client reads for the task's due date (`compatibleRule`), and, when the task has no due date, `due: {date}` = the rule's first matching date from the device's logical today (`firstOccurrence`); nothing when the rule is already stored. Documented: "A rule set on a task without a due date gives it one: the first matching date from today on" (`U:docs/recurrence.md#L114-L116`) and "whatever writes a rule (quick add, the Repeat field, …) stores the form 1.0 reads when one gives the same dates" (`#L118-L128`).
- **Stopping**: `recurrence: null`, one plain write; the due date stays (`planRecurrence`, `U:web/src/lib/ops.ts#L1443`; the Repeat field's "Stop repeating", `U:web/src/app/RecurrenceField.tsx#L128`). Clearing the due date or parking the task also stops it (table above).
- **Undo**: one ordinary field step with the patch's old values (`recurrenceUndoable`, `U:web/src/lib/undoActions.ts#L147-L155`). Only an "Also past ones" scope that reaches past records goes another way (`#L113-L118`); the default scope writes the series alone. The rule is not among the fields carried to open occurrence records.
- **A new task with a rule** (Quick Add, `planTask`, `U:web/src/lib/ops.ts#L838-L851`): the task's creating ops carry `recurrence` (compatible form) and, without a due date from the line, `due` = the first matching date. A plain task carries no `recurrence` field at all ("Only recurring tasks carry the field").
- **The Repeat segment of the task panel** (`RepeatPresets`, `U:web/src/app/task-detail/WhenControl.tsx#L220-L266`): the rule in words, then five presets built from the due date (today without one): Every day (`every day`), Every weekday (`every weekday`), Every week on {weekday} (`every <weekday>`), Every month on day {day} (`every <day>` with its ordinal suffix, `every 15th`), Every year on {date} (`every year`); then **Custom…**, the free rule field with a list of suggestions (`RULE_SUGGESTIONS`) and a preview of the next dates. "A preset writes the rule the editor would write for it; rules are English, the labels are not."
- **The rule in words** (`ruleWords`, `U:web/src/lib/recurrenceWords.ts#L1-L62`): built from whole messages per pattern ("Every 2 weeks on Saturday", "Every month on the second Tuesday", "…after completion", "…until {date}", "…, N times"); a rule the device cannot read is shown as stored. The Repeat field takes the English grammar in every language and also quick add's repeat phrases ("elke maandag" → `every monday`, `U:docs/recurrence.md#L20-L24`).

**What this client writes** (the same ops):

| Where | Write | Code |
|---|---|---|
| Task detail Repeat chip (iPhone and Mac) | A preset or a custom rule: one `update` with `recurrence` = `RepeatRule.stored(due:)` and, without a due date, `due: {date}` = the first matching date from the account's today (day start applied); Stop Repeating: `recurrence: null`. One undo step. Not offered for an occurrence record or a done task. Series rules (moving dates with the due date, ending on `due: null` or Someday) apply as before. | `Command.setRepeat`, `TaskDetailModel.setRepeat` |
| Quick Add Repeat chip, typed rules ("every Monday", "jeden Montag") | The `create` carries `recurrence` (compatible form for the task's due date) only with a due date. A typed rule takes the parse route's `fields.recurrence`, and `fields.due` as its first date when the line names no date of its own; that date replaces the context's (Today's) date, as on the web, but not a date the user chose by hand. Choosing No Date or Someday, or × on the date chip, drops the rule. | `QuickAddDraft.taskDraft`, `QuickAddModel.setRepeat`, `QuickAddParseMapping` |

The rule text is read by `RepeatRule` (OpenTodoModel), written from `docs/recurrence.md` (grammar, canonical form, end conditions, first date, older devices), not from upstream's code (AGPL). It was checked once against every `parse`, `first` and `compatible` entry of upstream's `web/src/lib/recurrence.vectors.json` (153 checks, all equal); the vectors are not copied. The client still computes no next occurrence.

**Approved by the owner on 2026-12-10**, each point as recommended:

1. **The write itself**, as above: `recurrence` (and `due` for an undated task) on set or change, `recurrence: null` on stop, `recurrence` in a new task's creating ops. *Recommended: approve; it is the web app's write.*
2. **Presets**: the web app's five, labelled from the due date (Every day, Every weekday, Every week on {weekday}, Every month on day {day}, Every year on {date}), plus Custom… and Stop Repeating. *Recommended: these five, so both apps offer the same menu.*
3. **Custom…** takes the English grammar only, shows the rule in words while typing or "Not a rule I understand", without the web app's suggestion list and date preview. Repeat phrases in other languages work in Quick Add (through the parse route), not in Custom…. *Recommended: approve for now; the suggestions and preview are a follow-up if wanted.*
4. **Scope**: always the series itself, the web app's default; no "This and following" split and no "Also past ones" from this client. *Recommended: approve; those are separate features.*
5. **Not offered** on an occurrence record (it stands for one date of its series) and on a done task. *Recommended: approve.*
6. **Quick Add**: a typed rule's first date replaces the context's date (Today, an Upcoming day), as in the web app, but never a date chosen by hand. *Recommended: approve.*

---

## Workspaces (issue #196)

> **Status:** researched for issue #196 (owner, 2026-12-09: pulled forward). **Contract change: needs the owner's OK before merge.** Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`** (commit `6a91a05a`), the installed version, read from a read-only checkout of that tag. Citation form as in [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9): `U:<path>#L<n>` = `https://github.com/OpenTodoApp/OpenTodo/blob/v1.15.0/<path>#L<n>`.

### What a workspace is on the wire

- **A directory, not a sync scope.** "Workspaces (`workspaces`) are a directory, not a sync scope: projects, labels, views and tasks without a project carry `workspace_id` (absent or null = the account's default workspace) and the device partitions what it shows" (`U:docs/sync.md#L472`). Workspaces, membership and groups are server-side data, "never written to the operation log", delivered by the sync exchange and cached on the device, "so the sidebar, pickers and counts work offline from the cache" (`U:openspec/specs/workspaces/spec.md#L9`).
- **The directory.** "Every exchange returns `workspaces: [{id, name, icon, color, default, role, ownerId, members: [{userId, name, role}], groups: [{id, name, members}]}]` …; devices replace their cached copy each time" (`U:docs/sync.md#L472`). In the OpenAPI file none of the item's fields is required [OAS `postSync`]. A push-only exchange answers with an empty `workspaces` list (`U:docs/sync.md#L456`); this client never sends `push_only`. This client keeps `id`, `name`, `icon`, `color`, `default` and `role` (`SyncResponse.WorkspaceEntry`, `WorkspaceDirectory`); an entry without an `id` is skipped; members and groups are not modelled. A response without the key (an older server) keeps the cached copy.
- **The default workspace.** "Every account SHALL have exactly one *default workspace* … named "Personal" until renamed, which SHALL NOT be deletable"; at the upgrade it holds "every project, label, view and task it had" (`U:openspec/specs/workspaces/spec.md#L9-L13`). The web app translates only the untouched name: `isDefault && name === 'Personal' ? t('Personal') : name` (`U:web/src/lib/workspaces.ts#L293-L296`).
- **The field.** "A project, a label, a saved view and a task without a project SHALL each carry an additive `workspace_id` field, written and synced as an ordinary operation and converging by last-writer-wins; absent or null SHALL mean the account's default workspace" (`U:openspec/specs/workspaces/spec.md#L36`). [SURF] lists `workspace_id` as `nullable_string` in `ops.task`, `ops.project` and `ops.label`. Sections, reminders and the rest "belong to their task's or project's workspace" (same line). On a shared project only the owner may write a project's `workspace_id`, and it must name the author's default workspace or one they belong to, otherwise `forbidden` (`U:docs/sync.md#L472`).
- **A deleted workspace.** The exchange still accepts operations that name it, and the task then shows in the default workspace (below, "Which workspace an entity is in"). Its deletion is not in the operation log: a device learns of it only from the next exchange's `workspaces`. Observed on 1.6.0, 1.14.0 and 1.25.1 with `scripts/qa/multi_server_loopback.py`. So Dayline runs an exchange before it stores a share or a Siri task for a workspace other than the default one (docs/architecture.md, "Accounts that are not open").

### Which workspace an entity is in (`Partition`)

`U:web/src/lib/workspaces.ts#L26-L74`, also stated in `U:docs/sync.md#L472`:

- "An empty, unknown or foreign workspace id reads as the default" (`#L40-L43`). So a project shared with the user from someone else's workspace, or one whose workspace has not arrived yet, is in the user's **default** workspace: "A member of a shared project who is not a member of the project's workspace SHALL see the project in their default workspace" (`U:openspec/specs/workspaces/spec.md#L148`), and "A device that has not received a workspace named by an entity SHALL show that entity in the default workspace until the workspace arrives, and SHALL write nothing" (`#L36`, scenario `#L54-L56`).
- A project is in its **root ancestor's** workspace (`#L45-L55`).
- A task is in its project's workspace when the project is known, else its parent task's, else its own value (`#L57-L74`); "whatever its own `workspace_id` says" (`U:openspec/specs/workspaces/spec.md#L36`, scenario `#L46-L48`).
- A label (and a saved view) is in its own value's workspace (`ownIn`, `U:web/src/lib/workspaces.ts#L195-L201`).
- Parent chains are cut after 64 steps, "the server uses the same bound" (`#L20-L21`).
- **One workspace sees everything:** `partitioned(state)` is `state.list.length > 1`; otherwise no list is filtered (`#L175-L177`, `#L180-L201`). An older client "lists every project, label and task in one sidebar as before" (`U:openspec/specs/workspaces/spec.md#L38-L40`).

This client: `WorkspacePartition` and `WorkspaceScope` (OpenTodoModel), tested against these rules on Linux.

### The current workspace and what it filters

- **Device state.** "Each device SHALL remember the current workspace (never synced; the default workspace on a device that has not chosen one, or whose chosen workspace is gone)" (`U:openspec/specs/workspaces/spec.md#L59`); "Your choice is remembered on each device" (`U:docs/workspaces.md#L25`); stored in the web app's local `meta` table, "never synced, never in the URL" (`U:openspec/changes/archive/2026-10-22-workspaces/design.md#L40`, `U:web/src/lib/workspaces.ts#L95-L98`). A chosen workspace that is gone opens the default "and a toast says the workspace is no longer available" (`U:openspec/specs/workspaces/spec.md#L73-L75`).
- **Everything shows the current workspace.** "Every view, group, count, search and quick add SHALL show and act on the current workspace only: Inbox, Today, Upcoming, Calendar, …, Completed, …, the Favourites, Projects, Labels and Filters groups" (`U:openspec/specs/workspaces/spec.md#L59`); "Pick one and every list, count, search and quick add shows that workspace" (`U:docs/workspaces.md#L23`). So **Inbox, Today and Upcoming are per workspace**: each holds only the tasks the partition places in the current workspace. The official iPhone app's Inbox widget lists "the tasks in your Inbox in the current workspace" (`U:docs/ios-app.md#L83`).
- **There is no "All".** "Per-workspace preferences (theme, language, day start) and a combined Today across workspaces" are non-goals (`U:openspec/changes/archive/2026-10-22-workspaces/design.md#L26`); the switcher lists only the workspaces, "New workspace" and "Manage workspaces" (`U:openspec/specs/workspaces/spec.md#L59`).
- **The switcher.** "The sidebar's header row SHALL be the workspace control: the current workspace's icon or colour and name, opening a switcher that lists the user's workspaces with their Inbox and Today counts, marks the current one" (`U:openspec/specs/workspaces/spec.md#L59`); the order is the default first, then by name (`sortWorkspaces`, `U:web/src/lib/workspaces.ts#L110-L111`). On phones "the control is the drawer's header", and "the bottom tab bar on phones SHALL act on the current workspace" (`U:openspec/changes/archive/2026-10-22-workspaces/design.md#L42`, `U:openspec/specs/workspaces/spec.md#L90`). The web app shows the control also with one workspace (`U:web/src/app/Sidebar.tsx#L127`).
- **Switching** keeps the view when it exists in the target workspace "and open[s] the Inbox otherwise" (`U:openspec/specs/workspaces/spec.md#L59`, scenario `#L65-L67`).
- **Links and notifications** of another workspace switch the device to it, with a toast (`U:openspec/specs/workspaces/spec.md#L89-L94`, `U:docs/workspaces.md#L25`).

### What a client writes

- **New items go into the current workspace.** "New projects, labels and filters, and tasks you add to the Inbox, go into the workspace you are in" (`U:docs/workspaces.md#L29`). "A task without a project or parent lands in the current workspace's Inbox" (`U:web/src/lib/ops.ts#L870-L871`). The value is the current workspace's id, and **nothing** in the default workspace: "null for the default workspace, so devices from before the change and the default by absence agree"; "none in the default one, so the op footprint stays" (`U:web/src/lib/workspaces.ts#L79-L87`, `#L240-L250`). A task with a project or a parent writes nothing.
- **Leaving a project for the Inbox keeps the workspace.** "Leaving its project for the Inbox, a task keeps the workspace it was in (#508)": the move also writes the task's current workspace (`null` for the default) when its own value differs; with one workspace nothing is written (`U:web/src/lib/ops.ts#L1117-L1120`, `U:web/src/lib/workspaces.ts#L203-L220`).
- Creating, renaming, sharing and deleting workspaces go through authenticated REST routes (`U:openspec/specs/workspaces/spec.md#L15-L33`); this client does none of them.

### What this client does (issue #196)

Mapped to the facts above; the trade-offs are in docs/architecture.md, "Workspaces".

| Fact | This client |
|---|---|
| Directory from every exchange, replaced each time | `WorkspaceDirectory` in `sync_meta`, replaced when the key is present; `Repository.workspaces()` |
| `workspace_id` on task, project, label | Read, stored (migration v10, back-filled from the registers) and preserved; LWW like every field |
| Partition rules | `WorkspacePartition` / `WorkspaceScope`, the same rules and bound |
| Current workspace is device state | `WorkspaceSelection`: UserDefaults on this device, one key per account (its random local ID), never synced; gone → default |
| Every list, count, search shows the current workspace | `WorkspaceScopedRepository` filters Inbox, Today, Upcoming, Planned, projects, labels, label lists, search, Completed and the counts |
| No "All" | None |
| Switcher with Inbox and Today counts, default first | The header of the Mac sidebar; on iPhone and iPad the account menu, in every tab and above the sidebar's lists |
| One workspace sees everything | Nothing filtered; **no workspace is listed to switch to** (the web app shows its switcher) |
| New Inbox task in the current workspace, nothing in the default | Quick Add, Quick Entry and the task intents write `workspace_id` on a new task without project or parent, only outside the default |
| Leaving a project for the Inbox keeps the workspace | A move to no project and no parent writes `workspace_id` in the same batch when it differs (`TaskPlacement.workspace`); undo writes the old value |
| Gone workspace: toast; links and notifications switch | Not built: the default opens silently; opening a task of another workspace from a notification or Spotlight does not switch |
| New projects and labels in the current workspace | A new top-level project and a new label get `workspace_id` outside the default workspace (issue #320, [Managing projects, sections and labels](#managing-projects-sections-and-labels-issue-320)) |

Not filtered, on purpose: the Watch's Today and completions, reminder notifications, Spotlight and the background refresh read the whole account, because they run without a window and without a chosen workspace.

## Teams (issue #159)

> **Status:** researched and built for issue #159 (WP-159, team core). **Contract change: approved by the owner (2026-12-10).** Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`** (commit `6a91a05a`), read from a read-only checkout of that tag. Citation form: `U:<path>#L<a>-L<b>` = `https://github.com/OpenTodoApp/OpenTodo/blob/v1.15.0/<path>#L<a>-L<b>`. Comments, mentions and notifications are a separate work package and not covered here.

### Roles

- **Four roles.** "A project SHALL have exactly one `owner` and any number of members with the role `viewer`, `editor` or `admin`" (`U:openspec/specs/project-sharing/spec.md#L8-L9`); the constants are `owner`, `admin`, `editor`, `viewer` (`U:internal/sync/scope.go#L26-L29`). The personal scope (Inbox and unshared projects) counts as `owner` (`roleIn`, `U:internal/sync/scope.go#L106-L116`).
- **What each may write** (`CanWrite`, `U:internal/sync/scope.go#L118-L140`): "viewers write nothing, editors write tasks, admins also write project fields except deleted_at, owners everything". Editors may also write the project's note fields; admins rename, recolour and archive (`U:openspec/specs/project-sharing/spec.md#L31-L32`). So **only `viewer` is read-only** for tasks. The one exception for viewers is comments (`U:docs/sync.md#L470`). Reminders, places and preferences "are per account" (`U:docs/sync.md#L469`), so a viewer's own reminders on a shared task are not a write to the project.
- **Checked at receipt.** "Each op is checked against the author's membership when the server receives it … A refused op is not stored and is listed in `rejected` with its id and reason (`forbidden`, `scope_change` or `not_a_member`) in a 200 response; the rest of the batch is applied. The response's `ops` also carry the current winning op of every refused field the caller can see" (`U:docs/sync.md#L470`).
- **In the client.** "The client SHALL mark shared projects in the sidebar, show the member list and roles from the project header, … and render the project read-only for viewers, all from the locally cached membership so it behaves the same offline" (`U:openspec/specs/project-sharing/spec.md#L159-L160`). The web app's viewer note reads "Read-only: you are a viewer of this shared project. You can still comment." (the English key at `U:web/src/locales/de.json#L3722-L3723`).

### `memberships` on the wire

- **Every exchange** returns the caller's memberships; membership "lives outside the op log (`project_members`) and changes only through the REST routes"; "a device purges a project (and its tasks) that it knew as shared and that is no longer listed" (`U:docs/sync.md#L473`). A push-only exchange answers with an empty list (`U:docs/sync.md#L456`).
- **Shape** (`U:docs/sync.md#L418-L419`, `U:internal/sync/members.go#L42-L84`): `memberships: [{projectId, role, ownerId, members: [{userId, name, email, role, avatarVersion?, via: [{id}]}]}]`; `grants` only on the member route. Members are ordered by role (owner first), then email (`U:internal/sync/members.go#L189`).
- **No e-mail in this client.** The member's `email` is on the wire, but this client **never decodes, stores or logs it**: `SyncResponse.Membership.Member` has no `email` property, so the decoder drops it, and nothing downstream can see it. Names are shown; where a member has no name the app says "Someone else". `avatarVersion` is kept since issue #397 ([Profile pictures](#profile-pictures-issue-397)); `via` is not modelled.

### Who owns a project now

Used only to prove, after a server restore, that a project the account had shared is still its own ([shared-project-restore-warning.md](shared-project-restore-warning.md), issue #81).

- **`GET /api/v1/projects/{id}/members`** answers `{projectId, role, ownerId, members, grants?}` from the caller's current scope. For a project that is not shared it names the caller as `owner` and only member; without access it is a 404 `not_found` (`U:internal/sync/members.go`, `projectRole` and `ProjectMembers`). The ownership is derived from the item's scope, so it is also true for a project the caller just created by sending it again. Names and e-mail addresses are not decoded.
- **`GET /api/v1/projects/{id}/history?limit=200`** answers `{entity, id, changeSets: [{ts, device, userId, changes: [{opId, field, from, to, lost}]}], more, before?}` (`U:internal/sync/trash.go`): the newest change sets of the project itself, not of its tasks, oldest first. With `more`, `before` is the exclusive bound for the page before it. An operation keeps its ID in a backup; a field sent again gets a new one. This client decodes the IDs of `created_at` changes only.

### Assignment

- **The field.** "A task SHALL have an optional assignee, stored as the id of an account. In a shared project the assignee MUST be a current member; in the Inbox or an unshared project it MUST be the owner or empty. The field SHALL be written and synced as an ordinary operation" (`U:openspec/specs/task-assignment/spec.md#L8-L9`).
- **Who may assign.** "Editors, admins and the owner SHALL be able to assign and unassign tasks in a shared project; viewers SHALL NOT. Any member who can assign SHALL be able to assign to any member, including themselves" (`U:openspec/specs/task-assignment/spec.md#L23-L24`). The server's check (`canBeAssigned`, `U:internal/sync/scope.go#L420-L467`): in the personal scope only the author, in a shared project any row of `project_members` for it, whatever the role. An empty value (unassign) is not checked beyond the role.
- **Departure.** When a member leaves or is removed, the server writes `assignee_id: null` ops for that project's tasks assigned to them, "so every device converges on "unassigned" without client logic" (`U:docs/sync.md#L474`).
- **Rows and detail.** "Task rows in shared projects SHALL show the assignee compactly. The detail panel SHALL show the assignee …, with a picker limited to the project's current members from the local membership cache, so it works offline; clearing it SHALL unassign" (`U:openspec/specs/task-assignment/spec.md#L83-L84`).
- **Assigned to me.** Open tasks with `assignee_id` equal to the viewer, sorted by `compareDueThenPriority` (`U:web/src/lib/listGroups.ts#L261-L262`): due date and time, then priority, then position (`U:web/src/lib/ordering.ts#L25-L32`). Listed "only when the user is a member of at least one shared project" (`U:openspec/specs/task-assignment/spec.md#L72-L73`); "rendered from local storage so it works offline" (`#L61-L62`).
- **Others' tasks in the personal views.** "Inbox, Today, Upcoming (with Start with Today too), Anytime, Someday and Next SHALL leave out a task whose assignee is an account other than the viewer, and SHALL keep a task assigned to the viewer and a task with no assignee"; the sidebar's Today count and the badge keep the rule (`U:openspec/specs/task-assignment/spec.md#L241-L242`). Without a known viewer nothing is left out (`assignedToSomeoneElse`, `U:web/src/lib/dayLists.ts#L23-L30`). A project's own list keeps them.
- **The switch.** "Show tasks assigned to others" in the menu of Today, Upcoming, Anytime and Someday, "offered only while the device knows a shared project with a member other than the viewer" (`U:openspec/specs/task-assignment/spec.md#L244`, `U:web/src/app/task-list/ListMenu.tsx#L73-L81`); while on, those lists also list others' tasks (`U:web/src/lib/listGroups.ts#L233-L234`). "The option SHALL be a synced preference of the account, `user_prefs.today_assignees`: `all` turns it on; empty, `mine` and any other value read as off and SHALL not be rewritten. Choosing the item SHALL write one operation locally first: it SHALL work offline, reach the account's other devices with sync and converge by last-writer-wins" (`U:openspec/specs/task-assignment/spec.md#L244`). The web app writes `"all"` or `"mine"` as one op on the `user_prefs` row `me` (`setOthersTasksShown`, `U:web/src/lib/userPrefs.ts#L116-L124`); the server keeps it as a string field of `user_prefs`, empty by default (`U:internal/sync/ops.go#L796-L800`).
- **The own account id.** `GET /api/v1/me` answers `{user, …}` with the signed-in account (`U:internal/httpapi/auth_handlers.go#L370-L384`, `U:docs/api.md#L163`); `user.id` is the id that `assignee_id` and `members[].userId` carry.

### Refusal reasons

From `U:internal/sync/service.go#L223-L235`:

| Reason | When | This client |
|---|---|---|
| `forbidden` | "the author's role (or lack of membership) does not allow the write" | A viewer's write is refused before it is queued (`UnsupportedWrite.readOnlyProject`); one that still reaches the server shows the existing "not allowed" banner |
| `scope_change` | "a task's project_id would move it into another sharing scope; clients copy the task and tombstone the original instead" (also `U:docs/sync.md#L468`, `U:openspec/specs/project-sharing/spec.md#L113-L114`) | Never sent: a move into another scope is the web app's copy plus tombstones ([Deleting a shared project and moving tasks across scopes](#deleting-a-shared-project-and-moving-tasks-across-scopes-issue-334)) |
| `not_a_member` | "a task's assignee_id names an account that may not be assigned in the task's scope … not a current member of the shared project, or not the author for a task in a personal scope" | Checked before it is queued against the cached memberships; a server refusal shows "This person isn't a member of the project." and the server's value |

### What this client does (issue #159)

| Fact | This client |
|---|---|
| Memberships from every exchange | `TeamDirectory` in `sync_meta` (key `memberships`), replaced when the key is present; an answer that crossed another run's answer with a different list is dropped and asked for again, because nothing says which list is newer (`SyncEngine`, "An overtaken answer"); `Repository.team()`; members without e-mail. The one source of membership data: roles for managing projects and the viewer check of the series repair read it too (issue #334) |
| The viewer's own account id | `SignedInAccount.userID` from `/api/v1/me` at sign-in, handed to `LiveRepository`. An account signed in before this build has none: after its next sync run that ends without an error the repository calls `GET /api/v1/me` once and keeps `user.id` in the account's database (`sync_meta`, key `account_user_id`), with no new sign-in (owner decision, 2026-12-10). Until then nothing is hidden and Assigned to me is empty |
| `assignee_id` | Read, stored (migration v11, back-filled from the registers and pending ops), written with `Command.assign`; LWW like every field |
| Viewer read-only | No completion circle, row actions, edits or reordering in a viewer's project (also one whose membership has no role, issue #334); "You can view this project"; Quick Add (also the Mac's Quick Entry), Move to Project and the row's move sheet never offer it, and a typed `#project` that names it is not applied (its words stay in the title; the web app does not filter its parser's projects, so this is this client's rule, issue #334); the user's own location reminders stay possible |
| Shared indicator | A people symbol after a shared project's name in the sidebar (Mac and the open iPhone Duo), the Projects tab (iPhone) and the project header |
| Assigned to me | Built-in list on Mac (sidebar), the open iPhone Duo (sidebar, under Upcoming) and iPhone (Projects tab) while a project is shared; due date, time, priority, position |
| Others' tasks hidden | Today and Upcoming, the Today count (sidebar and tab) and the app icon badge while the switch is off: the counts and the badge follow the switch and always match what Today lists (owner decision, 2026-12-11; **diverges from upstream**, whose sidebar count and badge always leave them out, `U:web/src/lib/sidebarCounts.ts`); "Show tasks assigned to others" in Today's and Upcoming's menu while a shared project has another member. **Synced as `user_prefs.today_assignees`**, as upstream does (owner decision, 2026-12-10, replacing the per-device switch of Q4): `"all"` on, anything else off and kept; the switch writes `"all"` or `"mine"` as one op without a command (not undoable; a final refusal drops it), applies at once, offline too, and converges last writer wins, like "Complete subtasks with parent" |
| Assign, unassign | Member picker in the task detail (iPhone) and the inspector (Mac); "You" in a personal scope |
| Cross-scope move | A copy in the destination plus tombstones, as the web app, also by drag and drop (issue #334, [below](#deleting-a-shared-project-and-moving-tasks-across-scopes-issue-334)) |
| Outside the lists | The Watch's Today and completions, Spotlight and the reminder notifications leave out the tasks assigned to someone else while "Show tasks assigned to others" is off, as Today does, and so does the app icon badge (issue #334; owner decision of 2026-12-11: the badge follows the switch, unlike upstream's, which always leaves them out). Upstream has no Watch, Spotlight or local notifications; leaving reminders of others' tasks unscheduled is this client's rule (upstream's reminder rules do not name the assignee) |

### Profile pictures (issue #397)

Read from upstream at tag `v1.15.0`, citation form as above.

- **The route.** `GET /api/v1/users/{id}/avatar?v=<avatarVersion>` "serves it to the account and to members of a project it shares (404 for anyone else and for no picture), cached for a year at the current version" (`U:docs/api.md#L1154`). It needs a signed-in caller like every API route (`U:internal/httpapi/profile.go#L26`), so a bearer token works and the request goes to the same origin as the rest of the API.
- **The answer** (`handleGetAvatar`, `U:internal/httpapi/avatars.go#L161-L204`): 200 with `Content-Type: image/jpeg` and the file's bytes. The server re-encodes every upload as a 256 × 256 JPEG (quality 85) of at most 512 KB before it stores it (`U:internal/httpapi/avatars.go#L24-L35`), so there is one size and no metadata. `Cache-Control` is `private, max-age=31536000, immutable` when `v` is the current version, else `private, no-cache`; the picture served is always the current one, whatever `v` says.
- **404** `not_found` ("no picture") for an account without a picture **and** for an account that shares no project with the caller; the two cannot be told apart, on purpose.
- **The version.** Members in `memberships` carry `avatarVersion`, left out when the account has no picture (`omitempty`, `U:internal/sync/members.go#L48-L50`). `GET /api/v1/me` does **not** carry it. `GET /api/v1/me/profile` answers `{user, avatarVersion, pendingEmail, emailManagedBy, emailByLink, emailVerified}`, where "`avatarVersion` is 0 without a picture" (`U:docs/api.md#L1148`, `U:internal/auth/profile.go#L40-L41`).
- **Account ids** that may name a picture have the shape `^[A-Za-z0-9-]{1,64}$` (`U:internal/httpapi/avatars.go#L39`).

| Fact | This client |
|---|---|
| Members' versions | `SyncResponse.Membership.Member.avatarVersion`, kept in `TeamDirectory` as `ProjectMember.avatarVersion` (only when above 0) |
| The own version | From the memberships when the account is listed in one. Otherwise `GET /api/v1/me/profile`: once per launch after its first successful sync, then at most every six hours, and when Settings opens (there at most once a minute); only `avatarVersion` is decoded, the e-mail fields are never read |
| The request | `OpenTodoClient.avatar(of:version:)`: the account's client, so the configured origin, the bearer token and the Cloudflare Access handling of every other request. A redirect to another origin is not followed; an Access login page is the Access gate, never a picture. It is not repeated automatically |
| What counts as a picture | `AvatarImageCheck`: a JPEG or PNG by content type and by its first bytes, at most 512 KB and 1024 px a side. Anything else is dropped and the initial stays |
| Cache | `AvatarStore`: one file per account id and version in `Avatars` in the account's data folder (not in backups, deleted at sign-out with the folder). A 404 is remembered for that version; a failure is retried after a minute. Pictures of accounts no longer in a membership are removed |
| Display | Decoded off the main thread at the size drawn (ImageIO thumbnail at the display scale). The initial shows while loading, offline without a cached picture, without a picture and after an error. Name and role are text next to the picture and in the VoiceOver label. Task rows of a shared project end with the assignee's picture or initial; the row's VoiceOver label names the assignee ("Assigned to Alex", "Assigned to you") |
| Not done | Uploading or removing the own picture (`PUT`, `DELETE /me/avatar`); pictures in widgets and on the Watch |

## Maps and place search (issue #93)

> **Status:** researched for issue #93 part 2 (the task detail's Where editor). **Contract change: needs the owner's OK before merge.** Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`**, the installed version, read from a read-only checkout of that tag; citation form as in [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9). Owner decision on issue #93 (2026-12-08): address search goes through this route only, never Apple's MapKit, with no MapKit fallback, and the editor shows when maps are off.

### The route

| Route | What it does | Source |
|---|---|---|
| `GET /api/v1/maps/search?q=…&lang=en&limit=5` | `{results: [{name, address, lat, lon}]}`, at most `limit` (1–10; anything else reads as 5). `q` is trimmed and must be 1 to 200 characters (Unicode scalars), else `400 invalid_input`. `lang` is passed on only for `en`, `de` and `fr`. Answers `Cache-Control: no-store`; "Searches are never cached: what one user typed is not kept on disk". | `U:docs/api.md#L1772`; `U:internal/httpapi/maproutes/maproutes.go#L138-L153`; `U:internal/maps/geocode.go#L26-L52`; [OAS] `getMapsSearch` |
| Who may call it | A session or a `full` or `admin` token. | `U:docs/api.md#L1764` |
| Limit | "30 searches a minute per account with `/reverse`" → `429 rate_limited` ("too many searches, try again in a minute"). | `U:docs/api.md#L1772`; `U:internal/httpapi/maproutes/maproutes.go#L142-L145` |
| Maps off | `404 maps_disabled` "while the owner has maps off" (Settings → Server → Maps, or `OPENTODO_MAPS=off`; a demo instance has maps off by default). | `U:docs/api.md#L1764`, `#L2930`; `U:docs/self-hosting/maps.md` "Turn maps off or change providers" |
| Provider down | `502 maps_unavailable` "the map provider did not answer". | `U:docs/api.md#L2931` |
| What the provider sees | The server fetches "without cookies, tokens or the viewer's address"; the provider (Photon by default) sees "the text typed into the address search" and "never sees accounts, task content or stored locations". | `U:docs/self-hosting/maps.md` "What reaches the provider" |

### The user's maps switch

- **`user_prefs.maps`** (a string, synced through `user_prefs` like `day_start`; `U:internal/httpapi/testdata/v1_surface.json#L2687`): "The user's own switch: anything but "off" reads as on" (`U:web/src/lib/locations.ts#L256-L259`). The web app writes it from **Settings → General → Maps** "on all your devices" (`U:docs/locations-and-places.md#L50`). This client reads it and never writes it (`MapsPreference`, `Repository.showsMaps()`).
- **`/api/v1/me` `maps`** (a boolean; `U:internal/httpapi/testdata/v1_surface.json#L5332`) is the server's switch; the web app asks it before showing maps (`U:web/src/lib/locations.ts#L245-L254`). This client does not read it: with the server's maps off the first search answers `404 maps_disabled`, which the editor shows as maps off. That request reaches only the user's own server.

### Default time reminders (#138)

Dayline reads the signed-in account's synced `user_prefs` (`me`) when a task first gets a due date. `reminder_default_timed` applies to a clock time and `reminder_default_dated` to a date without a time. They hold signed minutes as strings. Zero means at the due time. An absent, empty or invalid setting adds nothing. Date-only reminders use the same local 09:00 anchor as later changes.

The task and the relative reminder share one local transaction and outbox command. The reminder ID uses the same user and task as OpenTodo web 1.28.0 (`web/src/lib/defaultReminder.ts`). Switching between dates and times adjusts an untouched default, or adds one if only the new kind has a default. Other relative reminders and user deletions take precedence. When Undo on the web deletes the default and explicitly clears its offset, the next first date can recreate it. A missing offset or one retained by a deletion keeps the reminder deleted. Receiving tasks through sync does not create reminders. Settings are still edited in OpenTodo.

Undo of a date edit restores the automatic reminder change that went with that edit. If none was made, undoing the edit only recomputes existing firing times. After sync, undoing a new default marks it deleted and clears its offset as web Undo does. Scheduling again considers that change even before the next sync. Redo uses the original offset even if the account preference has changed. A subsequent edit of the reminder takes precedence.

### Editing a location reminder

- Changing a reminder's kind or radius also writes `delivered_at: null` and `dismissed_at: null` in the same op: "A moved firing time, or another circle, fires again" (`U:web/src/lib/reminders.ts#L64-L80`). This client writes `dismissed_at: null` with a changed `kind` or `radius_m` (`LocationReminderDraft.changeCommand`). It does not write `delivered_at`: that field is "written by the server when it pushed the reminder" ([API]), and a location reminder has no `fire_at` the server could push it for ("fired by a phone, never a `fire_at`", [SYNC "Schema (v1)"]), so it stays null (inference; `ReminderChanges` has no `delivered_at`). Everything else about location reminder writes is in docs/architecture.md › Data safety.

### What this client does

- Address search: `OpenTodoClient.searchPlaces` (`safeToRetry: false`, so a refused or failed search is never sent again by the retry policy), called by `LiveRepository.searchPlaces` only while `user_prefs.maps` is not `"off"`; the Where editor sends a search once typing pauses (400 ms) for three to 200 characters that are not coordinates. Errors map to `PlaceSearchError`: `maps_disabled` → maps off, `5xx` → provider unavailable, `429` → too many searches, the error taxonomy's connection errors → needs a connection.
- Not used: `/maps/reverse` (needs a point the user picked or the device's position), the tile, style, font and sprite routes (no map is drawn), `/settings/maps` (owner only), and `place` writes (**Save for reuse**). Each is a follow-up that needs its own decision.

## Managing projects, sections and labels (issue #320)

> **Status:** researched for issue #320. **Contract change, approved by the owner on 2026-12-10 (PR #331)**, with the decisions below. Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`**, the installed version, read from a read-only checkout of that tag; citation form as in [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9).

**Owner decisions of 2026-12-10:** the contract below is approved. Deleting a shared project must be in v1, as part of the Teams follow-up (issue #334); until then this client refuses it. Undo beyond the web app (creating, reordering and deleting a personal project) stays. A shared project with an unknown role counts as a viewer.

### What the web app writes

All of it is ordinary field ops on the `project`, `section`, `label` and `task` entities, so it works offline and converges by LWW like any other field. No REST route is used.

| Change | Ops, in this order | Source |
|---|---|---|
| New project | `name` (trimmed), `color` (the chosen one, or a random one of the project palette), `position`, `archived` false, `parent_id` (null at the top level), `created_at`, `deleted_at` null; a top-level project outside the default workspace also `workspace_id` (a sub-project follows its parent). `position` is now in milliseconds, or one more than the last sibling with the same `parent_id` when that is later. | `U:web/src/lib/ops.ts#L729-L752` |
| Rename, recolour a project | One op per changed field. | `U:web/src/lib/ops.ts#L1470`, `U:web/src/lib/undoActions.ts#L240-L249` |
| Delete a personal project | `parent_id` of each direct live sub-project set to the project's own parent, then the project's `deleted_at`. Its tasks are **not** written: they keep `project_id` and every client hides a task whose project is deleted, so a restore from the Trash is one op. | `U:web/src/lib/ops.ts#L1484-L1511`, `U:docs/sync.md#L522` |
| Delete a shared project | Only its owner; additionally tombstones its tasks and copies the owner's open tasks into the owner's Inbox, and copies its notes. | `U:web/src/lib/ops.ts#L1484-L1500`, `U:docs/sync.md#L522` |
| Archive a project | `archived` true on the project, then on each live project below it that is not archived yet; nothing else. | `U:web/src/lib/ops.ts#L776-L785`, `U:docs/sync.md#L586` |
| Restore an archived project | `archived` false on the one project: "Unarchiving does not cascade". | `U:docs/sync.md#L586`, `U:docs/archived-projects.md#L23` |
| New section | `name` (trimmed, not empty), `project_id`, `position` (the last live section's plus 1000, or now for the first), `created_at`, `deleted_at` null. | `U:web/src/lib/sections.ts#L20-L29` |
| Rename a section | `name` (trimmed), nothing when unchanged or empty. | `U:web/src/lib/sections.ts#L31-L36` |
| Delete a section | The section's `deleted_at`, then `section_id` null on each of its open tasks ("No section"); one Undo step. | `U:web/src/lib/sections.ts#L72`, `U:web/src/lib/undoActions.ts#L461-L464` |
| New label | `name` (trimmed, not empty, unique ignoring case among the current workspace's labels), `color` (the chosen one, else the first of the twelve hues no live label uses, else hue `now % 12`), `position` now, `created_at`, `deleted_at` null, and `workspace_id` outside the default workspace. | `U:web/src/lib/labels.ts#L36-L57` |
| Rename, recolour a label | One op per changed field; a name another label has is refused. | `U:web/src/lib/labels.ts#L59-L69` |
| Delete a label | `labels` without it on every non-deleted task that carries it, then the label's `deleted_at`; one Undo step. | `U:web/src/lib/labels.ts#L128`, `U:web/src/lib/undoActions.ts#L466-L469` |
| Reorder projects, sections, labels | [Manual order](#ordering): the moved item's `position` between its new neighbours, the smallest window around the gap renumbered when no distinct number fits. Projects among their siblings (same parent), sections within their project, labels among all live labels. | `U:docs/sync.md#L331-L340`, `U:web/src/lib/ordering.ts#L148-L240`, `U:web/src/lib/move.ts#L247-L280`, `U:web/src/lib/sections.ts#L57`, `U:web/src/lib/labels.ts#L79-L89` |

**Roles.** A project that is not shared is the user's own (`owner`). Owners and admins edit a shared project (name, colour, position, sub-projects, archived); everyone but a viewer edits its sections; only the owner deletes it; viewers write no positions (`U:web/src/lib/sharing.ts#L23-L25`, `#L79-L88`; `U:docs/sync.md#L340`). The server refuses the rest with `forbidden`.

**Upstream's own docs disagree on project deletion.** `U:docs/sync.md#L586` ("Trees: sub-projects") says a delete also writes `project_id = null` on each open task; the Deletes section (`#L522`) and the web app's code (`ops.ts` `deleteProject`) do not. This client follows the code.

### What this client does

| Fact | This client |
|---|---|
| The ops above | `StructurePlanner` (OpenTodoModel) plans exactly these writes from the local rows, `LocalStructure` queues them like any local change, one command each; Linux tests in `StructureTests` and `LiveStructureTests` (both stores) |
| Archive and restore | `StructureIntent.archiveProject` and `.unarchiveProject` (issue #418). A sub-project shared with a role that may not archive it is left out of the cascade: the web app writes it and the server refuses it, with the same result. Undo of an archive restores exactly the projects it archived. Move Up and Move Down step over the projects that are not archived, as the web app's tree lists only those |
| Delete a shared project | Its owner only, with the web app's ops: [Deleting a shared project and moving tasks across scopes](#deleting-a-shared-project-and-moving-tasks-across-scopes-issue-334) (issue #334) |
| Roles | Read from the sync exchange's `memberships` (`TeamDirectory`, the team core's store, issue #334); a shared project without a known role is treated as a viewer, for its tasks too (`ProjectMembership.isReadOnly`, issue #334), which is stricter than the web app (`owner`). What a role doesn't allow is not offered, and the planner refuses it (`notAllowed`) |
| Undo | Every change is one Undo step that writes the previous values back as new ops (a created item is deleted). The web app offers Undo for edits and for deleting a section or label; this client also offers it for creating, reordering and deleting a personal project (writing `deleted_at` null and the sub-projects' old `parent_id`, which is what a restore from the Trash does) |
| Refused ops | A `project`, `section` or `label` op the server refuses for good is dropped from the outbox, so the next sync shows the server's value |
| Workspaces | A new top-level project and a new label get the current workspace (`WorkspaceScopedRepository`), as in [Workspaces](#workspaces-issue-196) |
| Not built | Re-parenting a project (`moveProject`, `U:web/src/lib/ops.ts#L760-L774`), section colours and icons (`setSectionStyle`), merging labels, project icons, `flow_mode`, project notes |

## Deleting a shared project and moving tasks across scopes (issue #334)

> **Status:** researched for issue #334. **Contract change, approved by the owner on 2026-12-11 (PR #358).** Owner decision of 2026-12-10: deleting a shared project must work in v1 exactly as the web app v1.15.0 does it, with the same ops in the same order. Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`**, read from a read-only checkout of that tag; citation form as in [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9).

"A task never leaves its scope": a `project_id` op that would move a stored task into another sharing scope is refused with `scope_change` (`U:docs/sync.md#L467`, `U:internal/sync/service.go#L223-L235`), so the web app copies the task under a new ID in the destination and tombstones the original. It does that in two places: moving a task between a shared project and the Inbox or a personal project, and deleting a shared project. Both are ordinary field ops in one batch, so they work offline and converge by LWW. No REST route is used.

### What the web app writes

| Change | Ops, in this order | Source |
|---|---|---|
| Delete a shared project | Only its owner (`only the owner can delete a shared project`). (1) A copy of each **open** live task of the project in the owner's Inbox (`copyTasks(…, null, assignableIn(null, …))`: only the owner may stay assigned); (2) `deleted_at` now on **every** live task of the project, completed ones included; (3) for each live standalone note of the project, a copy in the owner's personal notes in the project's workspace (`copyNoteChange(note, null, project.workspace_id)`), then the note's `deleted_at`; (4) as for a personal project, each direct live sub-project's `parent_id`, then the project's `deleted_at`. Tasks and notes in ID order (the web app reads them by the `project_id` index). | `U:web/src/lib/ops.ts#L1484-L1511` |
| Move a task across scopes | The task with its subtree (`descendants`: children by parent in ID order, depth first from the end, each once): a copy of each in the destination, the moved task's copy with the placement's other fields (`section_id`, a kept `workspace_id`) and `position` now; then `deleted_at` now on each original. Only members of a shared destination, or the user in a personal one, stay assigned. Leaving a project for the Inbox keeps the workspace the task was in. | `U:web/src/lib/ops.ts#L1092-L1130`, `#L1185-L1195` (`updateTask`), `U:web/src/lib/tree.ts#L141-L162`, `U:web/src/lib/sharing.ts#L44-L48` |
| A task's copy (`copyTasks`) | `COPY_FIELDS` in this order: `title`, `description`, `notes_doc`, `priority`, `due`, `labels`, `estimate_minutes`, `deadline`, `start`, `evening`, `span`, `day_part`, `energy`, `sector`, `recurrence`, `series_id`, `assignee_id`, `completed_at`, `completed_by`, `position`, `created_at`, `origin`; the overrides on top (a field already there keeps its place, a new one goes after them). Left out when they carry nothing: `notes_doc` unless a non-empty string, `day_part` unless a string, `energy` and `sector` unless non-empty, `origin` unless an object, `completed_by` unless completed (then `null` when unknown), `assignee_id` unless a string (and `null` unless the person may be assigned in the destination). Then `project_id`, `parent_id` (the copy of a copied parent, else `null`), `deleted_at` null, and each custom field value as `fields.<id>` last. `section_id` and `blocked_by` stay behind. A field the row never received has its `OP_DEFAULTS` value. | `U:web/src/lib/ops.ts#L1040-L1090`, `#L454-L464` (`unfoldFieldPatches`), `U:web/src/generated/opSchema.ts#L1385-L1404` |
| A note's copy (`copyNoteChange`) | A new ID with `title`, `notes_doc` (or `""`), `description` (or `""`), `labels` (or `[]`), `project_id` null, `workspace_id`, `position`, `created_at` (now when it has none), `deleted_at` null. | `U:web/src/lib/ops.ts#L1513-L1527` |
| Confirmation | "Delete “{name}”?" — "It is deleted for every member. Copies of its # open tasks go to your Inbox." | `U:web/src/app/menus/projectMenu.tsx#L123-L129` |

`mutateMany` adds three things to every batch (`U:web/src/lib/ops.ts#L478-L495`). For these copies: the note-pair rule merges each copied `notes_doc` with the new row's empty document, which returns it unchanged, and writes its projection as `description`, which the stored text already is (`U:docs/sync.md#L222`); `completed_by` and the sector clears do nothing for new rows; **default reminders** (`defaultReminderChanges`, `U:web/src/lib/defaultReminder.ts`) would add the user's default reminder to a copy that has a due date.

### What this client does

| Fact | This client |
|---|---|
| The ops above | `StructurePlanner` (OpenTodoModel, `StructureIntent.deleteProject` and `.moveTaskAcrossScopes`, with `ScopeCopy`) plans exactly these writes in this order from the stored rows: each task's and note's winning field values from the registers and the outbox (`EntityRecord`, `LocalStructure.snapshot`), fields this client does not model included. `LocalStructure` queues them as one local change. Linux tests: `ScopeCopyTests` (the ops and payloads against upstream's rules), `LiveStructureTests` and `LiveTeamTests` (both stores, through the fake server), `FixtureTeamTests`, `TeamFeaturesTests` |
| New IDs | Lowercase UUIDs, as the web app's `uuid()` |
| Who | Deleting: the owner of a shared project (`ProjectRights.canDeleteProject`), from the same menus as a personal project, with the web app's confirmation text in English and German, without the count. Moving: Move to Project, its sheet, the row's move and a drop on a project or the Inbox in the sidebar (issue #336), whenever the user may write tasks in both projects; a viewer's project is not offered as a target and takes no drop |
| Subtasks | A move across scopes is one command: the repository copies the subtree (`SubtreeMove` sends no separate move for the subtasks there) |
| Undo | One Undo step, as for every structure change: the originals get `deleted_at` null again and the copies `deleted_at` now. **Beyond the web app**, which has no Undo for deleting a project (it is restored from the Trash, without the copies being removed) and whose move Undo is its generic one; kept by owner decision of 2026-12-11 |
| Refused ops | Like a project op, a refused copy op is dropped from the outbox (also `note` ops, which no screen lists); the next pull shows the server's state |
| The task detail | An open detail follows the copy after a move across scopes (`Repository.replacement(of:)`; its comments are the copy's, none, as in the web app), and the original again after Undo |

### Gaps and owner decisions (2026-12-11)

- **Undo:** kept (owner decision). Both changes are one Undo step here, beyond the web app (above).
- **Default reminders:** none on the copies, accepted for v1 (owner decision). Copies bypass manual scheduling and therefore do not create a default. Existing reminders are not copied, as in the web app.
- **End-to-end encrypted accounts:** copies carry the stored values unchanged (owner decision). Checked against upstream: **the web app does not do quite the same.** Its rows hold the decrypted text, so `copyTasks` copies plaintext, and its sync encrypts content fields on upload except in a shared project: "Shared projects are never encrypted" (`U:docs/e2ee.md#L48`, `U:web/src/lib/ops.ts#L1040-L1090`). So:
  - *Out of a shared project* (a move to the Inbox or a personal project, a shared project's deletion): the source is plaintext, so this client's copies are plaintext too, where the web app would upload them encrypted. A web device later encrypts them on sight, and "Purge plaintext history" removes the plaintext ops (`U:docs/e2ee.md#L182`).
  - *Into a shared project*: the web app copies the decrypted text. This client cannot decrypt, and copying the ciphertext would put unreadable text before every member, so it **refuses** the move of a task whose subtree holds an encrypted value (`StructureError.cannotMoveTask`, "The task can't move there."; Linux test `ScopeCopyTests.moveRefusals`). Such a move is made in the web app. **Owner decision of 2026-12-11:** keep this refusal; decrypting and copying the text is a follow-up.
- **Notes** are not shown by this client; their copies and tombstones are written only because the web app writes them.
- **Count in the confirmation:** the web app names the number of open tasks; this client's text does not (accepted by the owner, 2026-12-11).
- **The task detail** follows the copy after a move across scopes, and the original again after Undo (`Repository.replacement(of:)`, for changes made on this device during the launch).

## Add to note (issue #321)

> **Status:** researched for issue #321. **Contract change, approved by the owner on 2026-12-10 (PR #331):** Add to Note writes the sync op `appends.<id>`, so it works offline. Citations as above.

- **The note becomes a document.** The web app turns every note it opens into a Yjs document (`notes_doc`); this client cannot merge Yjs, so it shows such a note read-only (`TaskItem.canEditNotes`, docs/architecture.md › Data safety).
- **Appending never replaces.** "A plain-text writer that only adds text (the CLI, MCP, `POST …/append`) writes one key of the field family `appends.<append-id>` on a task or a note (an id of 1 to 64 of `[A-Za-z0-9_-]`; content, so encrypted on encrypted accounts) holding the Markdown text, and never `description` or `notes_doc`". A device that holds the document inserts the text at its end and writes the key back as `""`. The server accepts a non-empty value only for a key that has no value yet (`append_taken`), at most 100 pending appends per entity (`too_many_appends`) and at most 64 KB of projection plus pending appends (`too_large`); a viewer gets `forbidden`. Plain-text readers show the note as its `description` followed by the pending appends in clock order (`U:docs/sync.md#L83`, `#L225`).
- **The REST route** `POST /api/v1/tasks/{id}/note/append` `{id?, text}` writes the same op server-side and needs a connection (`U:docs/api.md#L222`, `#L926`).

**What this client does.** **Add to Note…** under a note that is a document writes one `appends.<id>` op with a random ID, queued like any change, so it works offline and a retry is idempotent (`Repository.appendToNote(_:text:appendID:)`). It is refused, with a message, for an end-to-end encrypted note (this client writes no encrypted values), for a viewer and for text over 20,000 characters (well inside the server's 64 KB). Pending appends (values that are not empty) are shown under the read-only note, "Not synced yet" until the server has them (`Repository.noteAppends(of:)`). An append is not undoable: the web app has no Undo for it either, and another device may already have folded it into the document. A refused append (`append_taken`, `too_many_appends`, `too_large`, `forbidden`) shows as a failed change like any other.

## Comments (issue #159, T7)

> **Status:** researched for issue #159 (teams, part T7). **Contract change: needs the owner's OK before merge.** Every statement cites upstream `OpenTodoApp/OpenTodo` at tag **`v1.15.0`** (commit `6a91a05a`), the installed version, read from a read-only checkout of that tag; citation form as in [Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9). Owner decision Q8 (2026-12-10): comments are read **and** written in the task detail; viewers may comment; mentions later; reactions only if cheap and fully defined upstream.

### The entity

| Field | Upstream | This client |
|---|---|---|
| `task_id`, `author_id` | "string (task id, account id; required, fixed at creation)" (`U:docs/sync.md#L117`) | Read and stored; written once, on create |
| `parent_id` | "string (comment id) or null" (`#L118`) | Read (threads); written `null` (no replies are written here) |
| `body` | "string (markdown, at most 64 KB like every value)" (`#L119`) | Read; written trimmed, refused on the device above 64 KB measured as the JSON string's UTF-8 bytes (`CommentText`) |
| `mentions` | "array of strings (account ids, and `group:<group id>` …; filtered at receipt)" (`#L120`) | Not read; written `[]` on create, as the web app's composer without mentions (`U:web/src/lib/comments.ts#L33-L37`) |
| `reactions.<account id>` | "array of distinct reaction names, at most six, from `thumbs_up`, `heart`, `check`, `eyes`, `party`, `question`" (`#L121`); "Clients fold the family into a `reactions` map on the comment row" (`#L243`) | **Not built**: needs the field family folded into the row and a picker; left for a later decision (owner rule: only if cheap) |
| `created_at` | number (`#L122`) | Read; written on create |
| `edited_at`, `deleted_at` | "number or null" (`#L123`) | `edited_at` read ("edited"), written `null` on create; `deleted_at` read (placeholder), written by Delete and cleared by its undo |
| `guest_name` | "the name a guest typed on a task page" (`#L124`) | Read; shown as "<name> (guest)" |
| `page_id` | "the task page a guest's reply came through" (`#L125`) | Not read |

A create writes `task_id, author_id, body, parent_id, mentions, created_at, edited_at, deleted_at`, in that order, like the web app's `createComment` ("task_id and author_id first: they place and authorize the comment", `U:web/src/lib/comments.ts#L33-L37`). Delete writes `deleted_at` alone (`#L58-L60`).

### Rules

- **Authorship, checked per op at receipt:** "`author_id` must equal the submitting account"; "`body`, `mentions`, `edited_at`, `parent_id` and `created_at` are accepted only from the author. `deleted_at` is accepted from the author, a project admin and the owner. A violation is refused with reason `forbidden` and the server's value travels back in `ops`" (`U:docs/sync.md#L239`). The author is the signed-in account's server ID, `user.id` of `GET /api/v1/me` (`U:docs/api.md#L163`), stored at sign-in (`SignedInAccount.userID`); without it nothing is written ("sign in to comment", `U:web/src/lib/comments.ts#L27-L28`).
- **Viewers may comment:** "a viewer may create comments and edit or delete their own. This is the only exception to "viewers write nothing"" (`U:docs/sync.md#L240`).
- **Rate limit:** "60 comments per minute …; further creations are refused with reason `rate_limited` and are not stored" (`U:docs/sync.md#L244`). A refused comment disappears from the thread, its text goes back into the empty field, and the field says so.
- **Delete:** "clients show a "comment deleted" placeholder in its place in the thread" (`U:docs/sync.md#L245`). Who may delete: "The author, project admins and the owner" (`U:web/src/lib/comments.ts#L67-L71`). This client offers Delete for the user's own comments only: the role is not known on this branch (it comes with the team core).
- **Threads:** "derived from `parent_id`: a reply to a reply belongs to the same thread, a reply whose parent is unknown, on another task or part of a cycle starts its own thread" (`U:docs/sync.md#L246`); order by creation time, then id (`byCreation`, `U:web/src/lib/comments.ts#L78`, `#L107-L108`). `CommentThreads.order` implements both and hides a thread whose every comment is deleted.
- **Scope and purge:** "A comment lives in the scope of its task …; purging a task purges its comments" (`U:docs/sync.md#L238`). This client drops the comments of a purged task with it.
- **Encryption:** an encrypted account's personal scope carries ciphertext in `body` and `guest_name` (`U:docs/sync.md#L124`). An encrypted body shows "Encrypted comment"; no comment is written on a task whose title is encrypted.

### Not built (blocked or left out)

- **Mentions** (owner: later), **replies and editing** (the thread shows them), **reactions** (see above), **attachments** on comments.
- **Member names:** a comment by someone else shows the name the membership lists give (the task's project first, then any shared project; issue #334); "Team member" where none gives a name (a former member, or an empty name).
- **REST** `GET/POST /api/v1/tasks/{id}/comments`: not used; comments travel in the sync exchange like every entity.

## Team notifications (issue #159, T5)

> **Status:** researched for issue #159 (teams, part T5). **Contract change: needs the owner's OK before merge.** Citations as in [Comments](#comments-issue-159-t7). Owner decision Q7 (2026-12-10), option (b): local notifications derived from the sync ops this device pulls; no push, no polling of any route.

### What upstream offers

- **Web push only.** "Assigned to me: someone else assigns you a task"; "Completed or reopened: someone else completes or reopens a task assigned to you"; "Each device decides for itself, and both are off until you turn them on" (`U:docs/assignment-notifications.md#L19-L23`). "The iPhone and Android apps don't receive these pushes yet" (`#L37`).
- **The rules:** "Never for your own changes"; "At most one about the same task every five minutes, however often it's ticked and unticked"; "They are best effort: one that can't be delivered right away is not sent later" (`U:docs/assignment-notifications.md#L27-L31`). The server emits `Assigned` "when an assignment to someone other than its author wins" (`U:internal/notify/notify.go#L18-L33`) and `StatusChanged` "to its assignee when that is not the batch's author" (`#L148-L160`); status pushes pause per task and recipient for `statusCooldown = 5 * time.Minute` (`U:internal/push/notify.go#L26-L29`).
- **In-app notifications:** `GET /api/v1/notifications` and `POST /api/v1/notifications/{id}/read` (`U:docs/api.md#L1656-L1680`), the bell. Not used (owner decision: derive from the ops).

### What this client derives, from the pulled ops

Each served op carries `actor`, "the author's account id" (`U:docs/sync.md#L31`). After an exchange is applied, `TeamSignals.collect` (OpenTodoSync) reads every pulled op that **won** its register and was not written by this device:

| Op | Signal | Notification (`TeamNotificationRules`) |
|---|---|---|
| `task.assignee_id` = an account id | `assigned(to:)` | "Assigned to you" when it names the user and `actor` is someone else |
| `task.completed_at` = a time / `null` | `completed` / `reopened` | "Completed by a team member" / "Reopened by a team member" when the task's assignee is the user and `actor` is someone else |
| `comment.created_at` of a comment that is not deleted | `commented` | "New comment" when `actor` is someone else and the task is assigned to the user or was created by them (the `actor` of the task's pulled `created_at` op, or this device wrote it) |

- **Switches:** Settings › Notifications › Shared Tasks: Assigned to me, Completed or reopened, Comments on my tasks; per device, all off by default; turning one on asks for notification permission.
- **Limits:** at most one notification per task every five minutes on this device (kept across launches); none for a change pulled more than 24 hours after it was made (best effort, this client's reading of "not sent later"); none from the first copy of an account or a catch-up page, which replay history.
- **When:** only when the app syncs: in the foreground, while the Mac app runs, and in a background refresh. A tap opens the task in the account that received it.
- **Text:** the task's title, never an encrypted one ("A shared task" instead), and for a comment its first words on one line (`Excerpt is the start of the comment body on one line`, `U:internal/notify/notify.go#L73`).

### Gaps

- **Away periods** ("Not while your away period pauses reminders", `U:docs/assignment-notifications.md#L28`): this client does not know them; notifications are not paused.
- **In front:** upstream shows the bell instead of a push while the app is in front (`#L29`); this client has no bell and shows the banner.
- **Names:** upstream says "Ben assigned you a task" (`#L20`; its push titles `{name} assigned you a task`, `{name} completed a task`, `{name} reopened a task`, `U:web/src/locales/messages.json`). This client says the same with the name the memberships give for the op's `actor` (any shared project; issue #334), and "Ben commented" for a comment, which upstream does not push; without a name it says "Assigned to you", "Completed by a team member", "Reopened by a team member" or "New comment".
- **Task authors:** a task's creator is known only from a `created_at` op pulled with `actor` since migration v12, or from this device; older tasks of others count as not created by the user.

## OpenTodo 1.20.0 compatibility check (issue #25)

> **Status:** compared on 2026-12-14 for issue #25; related checks in issues #13 and #16. This is a comparison of public upstream sources plus fixture tests. On 2026-12-18 two local Dayline repositories also exercised sync, lost replies, ordering and live updates against an isolated 1.20.0 server. These checks cover part of Q15. The tested version stays **1.15.0**, the minimum stays **1.6.0**, and the pinned schema is unchanged. Citations `U:<path>#L<n>` in this section are upstream `OpenTodoApp/OpenTodo` at tag **`v1.20.0`** (commit `2d73ff89`), from a read-only clone [V120]. The comparison is with release 1.20.0; it says nothing about the pre-1.0 release 0.20.0, which is below the minimum.

### What was compared

| | v1.15.0 (installed, pinned) | v1.20.0 |
|---|---|---|
| Tag commit | `6a91a05adae766ba8caebf2f60a56ced726b0f70` | `2d73ff89ad5b97f15e5a04057fdcf37ff2cc4600` ("Prepare 1.20.0 (#2843)", 2026-12-12) |
| Release asset `openapi.json`, SHA-256 | `46e1099ba72e7d3d27e6ec48f6dbc0eba6656ac7236f2d4b9b52f7062029024d` | `256695df6881b57f912c270d8872b8dd0e000f2832dacfa1571983c56a99eb05` |
| Size, `openapi`, `info.version` | 1,815,570 bytes, `3.1.1`, `1.15.0` | 1,953,339 bytes, `3.1.1`, `1.20.0` |
| Paths, operations, schemas | 311, 438, 14 | 334, 480, 17 (new: `Goal`, `GoalLink`, `GoalMetricEntry`) |
| Recorded v1 surface: routes, error codes | 443, 171 | 485, 180 |

- **Source of the 1.20.0 schema:** `https://github.com/OpenTodoApp/OpenTodo/releases/download/v1.20.0/openapi.json`, read 2026-12-14. It was read for this comparison only and is **not** committed. `openapi.yaml` still holds the v1.15.0 asset; a fresh download of that asset had the checksum in the file's header.
- **Recorded v1 surface** (`U:internal/httpapi/testdata/v1_surface.json` at both tags, compared entry by entry): 0 entries removed, 0 changed, 281 added. Upstream's own test keeps it so: it "adds new entries and never removes or changes one".
- **OpenAPI operations:** 0 removed, 42 added.
- **Operations this client calls**, compared field by field: `GET /api/v1/health`, `GET /api/v1/me`, `GET` and `POST /api/v1/tasks`, `PATCH` and `DELETE /api/v1/tasks/{id}`, `GET /api/v1/projects`, `POST /api/v1/sync`, `GET /api/v1/sync/events`, `POST /api/v1/quick-add/parse`. Nothing was removed; what differs was added (`time_format` on `me`; four task fields on `POST` and `PATCH`; `kind` on the members of `memberships` and `workspaces` in the sync answer). The client's other routes (labels, sections, place search, profile, profile pictures) were checked for existence only.
- **`docs/sync.md`:** the only differences are three comment rows (`note_id`, `anchor`, `resolved_at`), a paragraph about the web app's tabs and the Presence bullet. It does not list `note.shelved_at`, `resurface` or `comment.visibility`; those are in the recorded surface, in `U:internal/sync/ops.go` and in the CHANGELOG. It still says: "A client that receives an op for an entity it does not know (an older build talking to a newer server) ignores it without failing the batch; the cursor still advances" (`U:docs/sync.md#L186`).

The source comparison alone does not establish runtime behaviour (Q15).

### What a 1.20.0 server adds, and what this client does with it

Since v1.15.0 the op schema gained fields on comments, notes, tasks, projects, labels, saved locations and preferences, and the entities `resurface`, `form`, `goal`, `goal_link` and `goal_metric_entry` (recorded surface, `ops`). This client keeps a register for every pulled op, whatever its entity or field, and derives rows only from the fields it models (`RowMaterializer`, OpenTodoSync); it never writes a field it does not model, and after a server restore it sends every register back as it was.

| Addition | Upstream | This client |
|---|---|---|
| Comments on a passage of a note: `comment.note_id`, `anchor`, `resolved_at` (1.20.0) | `note_id`: "string or null: the standalone note a passage comment is on, instead of `task_id` (exactly one of the two; fixed at creation)"; `anchor`: "the commented passage on a thread's first comment, JSON `{quote, before, after}` (content: encrypted for an encrypted account)"; `resolved_at`: "when the thread was resolved; anyone who can see the comment may set or clear it" (`U:docs/sync.md#L125-L127`). The web app writes `note_id, author_id, body, parent_id`, `anchor` on a thread's first comment, `mentions, created_at, edited_at, deleted_at`, and no `task_id` op (`U:web/src/lib/noteComments.ts#L79-L88`); the schema default of `task_id` is `""` (`U:internal/sync/ops.go#L453`). "Comments on a note don't notify anyone yet and stay out of the project's activity" (`U:docs/write-together.md#L30`). | **Never a task comment.** A comment row exists only with a known `author_id` and a `task_id` that is not empty (`SyncedRows.comment`), so a comment on a note has no row: no task's conversation shows it, and it gives no "New comment" signal ([Team notifications](#team-notifications-issue-159-t5)) and no diagnostic. Its fields stay registers. Not shown: standalone notes are out of scope ([Notes](#notes)). |
| `comment.visibility` (1.17) | "`""` (an internal note) or `"public"` (a reply the requester sees). Written once when the comment is created and never changed; on any other task it has no effect" (`U:internal/sync/ops.go#L465-L469`). | Kept as a register, not read. A comment this client writes carries no `visibility`, so on a desk request it is an internal note (the default). |
| `note.shelved_at` (1.20.0) | Number or null (`U:internal/sync/ops.go#L341`); a shelved note "leaves the Notes list, the Stream, the graph and the sidebar, and search still finds it" [CL 1.20.0]. | Kept as a register. |
| `resurface` (1.20.0) | "One row per note the user has decided on, entityId = the note's id"; personal scope, "also for a note of a shared project"; `next_day` (`YYYY-MM-DD`), `step` (0 to 3 in the intervals 3, 7, 30, 90 days), `seen_day` (`U:internal/sync/ops.go#L1121-L1132`). | An entity kind this client does not know: kept as registers, no row, no diagnostic. |
| `presence` event on `GET /api/v1/sync/events` (1.20.0) | "A `presence` event `{"note": id, "clients": [{client, user_id, name, state}]}` says who else has a note open …; the server sends it only to the people in that note …. It is held in memory only and never in the op log" (`U:docs/sync.md#L501`). Sent by `PUT`/`DELETE /api/v1/notes/{id}/presence` (`U:docs/api.md#L238`). | Skipped: only `ops` events are read (`SyncEvent`, OpenTodoAPI; [Endpoints](#endpoints)), whatever the payload. The client never calls the presence routes, so it is never listed as present. |
| Task `billable`, `billing_text` (1.16.0), `request_status`, `requester` (1.17) | Recorded surface, `ops.task`. | Registers; unknown keys of REST answers are ignored. Never written, so an edit of another field leaves them as they are. |
| Project `billable`, `desk`; label and project preference `hidden_props`; saved location `managed_by`; eleven `user_prefs` fields (among them `notes_per_day`, `today_hidden_props`, `goals`) | Recorded surface, `ops`. | Registers. |
| Entities `form` (1.17), `goal`, `goal_link`, `goal_metric_entry` (1.18.0) | Recorded surface, `ops`. | Registers, like `resurface`. |
| `kind` on a member (1.18.0) | `"agent"` for an agent account, left out otherwise (`U:internal/sync/members.go#L55`). | Not decoded: an agent account is listed like any other member ([Teams](#teams-issue-159)). |
| `time_format` on `GET /api/v1/me` (1.18.0) | [CL 1.18.0]. | Ignored. |
| Sharing with sub-projects (1.17) | `"subprojects": true` on the member and grant routes, answered with `subprojects: {changed, skipped}`; "Each sub-project stays a separately shared project" (`U:docs/api.md#L1546-L1548`). | The routes are not called. A sub-project shared along is its own `memberships` entry and is handled like any shared project. |
| Nine error codes: `a2a_disabled`, `confirmation_invalid`, `confirmation_unavailable`, `desk_unavailable`, `form_expired`, `form_invalid`, `form_unavailable`, `member_limit`, `own_key_missing` | Recorded surface, `errors`. | Error codes are an open set here (`OpenTodoErrorCode`); an unknown one is classified by its HTTP status. |

Found while comparing: the recorded surface at v1.15.0 already lists `project.no_next_action`, so of the fields the Status paragraph and the release table give to 1.16.0 only `billable` and `billing_text` are new there.

### Access changes (evidence for issue #16)

- **Removal from a workspace (1.20.0, security).** "Removing someone from a workspace also ends their access to its sub-projects. A sub-project that is in the workspace through its parent kept a direct share with the removed person" [CL 1.20.0]. This describes a removal performed on that release. A version number alone cannot confirm a change in membership.
- **What this client does.** It has no access rule of its own. Every exchange's `memberships` and `workspaces` replace the stored copies, and a project it knew as shared that is no longer listed is purged with its tasks and their comments ([Teams](#teams-issue-159), [Workspaces](#workspaces-issue-196)). Check each project independently, including after a server upgrade. A listed sub-project remains accessible until the server omits its membership. Dayline removes its local data on that exchange without sending any writes.
- **Deactivated accounts (1.20.0).** "Nothing writes in a deactivated account's name any more": this is about server-side writes (routines, reminders, connections) [CL 1.20.0]. What a device of a deactivated account is answered is **unknown → server**.
- **Agent accounts (1.18.0, 1.20.0).** "Only an agent account's owner can add it to a project or a workspace, also by its address" [CL 1.20.0]. Server side; this client adds no members.

### Fixtures and tests

Everything is invented: the fictional accounts Ada, Bela and the agent account "Chore manager", `example.com` addresses, made-up IDs. Nothing was recorded from a server. The tests run on GitHub-hosted CI with the package's other tests.

| Question of issue #25 | Evidence |
|---|---|
| A 1.20.0 server's answers are read | `OpenTodoAPITests/Server120CompatibilityTests` with `Fixtures/synthetic-v1.20.0-health-200`, `-tasks-200`, `-sync-200` and `-sync-events-200`: the version reads as newer than tested; the task list and a sync answer with 46 ops of nine entity kinds, both directories and an unknown top-level key decode; `presence` events are skipped while `ops` events and pings arrive |
| Comments on a note stay out of task conversations | `OpenTodoSyncTests/Server120CompatibilityTests`, `noteCommentsStayOutOfTaskConversations`: a thread on a note (with `anchor`, a reply, `resolved_at`, and one comment carrying the default `task_id` `""`) beside a task comment; only the task comment is a row and only it is signalled |
| Unfamiliar entities, fields and events do not break sync | Same suite, `unfamiliarEntitiesAndFields` (over several pages, cursor at the end, registers equal to the server's, nothing written); for events, `presenceEvents` in the API suite |
| Unsupported fields survive unrelated edits | Same suite, `unmodelledFieldsSurviveUnrelatedEdits`: after a new title, a priority and a completion only those three fields are sent, every other register on the server is unchanged, and a restored server gets them all back |
| Workspace access changes, sub-projects included | Same suite, `agentMembersAndSubProjects` (no e-mail address stored), `workspaceRemovalEndsSubProjectAccess` (1.20.0) and `subProjectFollowsMembership` (independent grants across a version change, followed by an explicit revocation) |

### Result

- **Tested version: unchanged, 1.15.0.** The comparison found only additions, and the fixture tests show that this client reads them. Local live checks covered only a subset of the protocol, so `ServerVersion.testedBaseline` stays 1.15.0 and a server reporting 1.20.0 is "newer than tested" (`ServerCompatibility`). Raising it needs the compatibility checks to pass against a real 1.20.0 server (Q15) and, with it, the 1.20.0 schema pinned by the [Pinning procedure](#pinning-procedure).
- **Minimum: unchanged, 1.6.0, and independent of the tested version.** Nothing found here is needed from a server; every addition is ignored or kept. A later tested version would not move the minimum.
- **Pinned schema: unchanged.**
- **Existing baseline:** the package's tests against the v1.15.0 contract are unchanged and run in the same CI job.

---

## 10. Open questions

| # | Question | Why it matters | Who can answer |
|---|---|---|---|
| Q1 | ~~Which OpenTodo version is installed on the test and production servers?~~ **Answered: v1.15.0** (owner, 2026-12-07); schema pinned. | Pins `openapi.yaml`; sets the tested baseline and the floor check. | owner |
| Q2 | Exact `version` string a release image reports in `/api/v1/health` (`v1.16.0` or `1.16.0`, or `dev`)? | Version parsing and the "server too old" screen. | server (owner: one `curl`) |
| Q3 | Is the owner's account end-to-end encrypted? | Content arrives as `enc:v1:…`; the client would need the key-record unlock flow and AES-GCM decrypt, or must show placeholders. | owner |
| Q4 | Sync scope: full offline replica (Path 3: Yjs note merging, recurrence projection, `NameID`, trees, reminders) or a hybrid (sync for the outbox and pull, REST for recurring completion and note text)? | Largest effort driver for WP-03/sync; affects the outbox design. Not a server fact. | lead + owner decision |
| Q5 | Does the owner use shared projects or workspaces? | Scopes, roles (`forbidden` refusals), `memberships`, catch-up replay. Workspaces are supported since #196 ([Workspaces](#workspaces-issue-196)); shared projects and roles are still not. | owner |
| Q6 | Will the owner create a **Full**, all-workspaces token for the app? | `read`, `agent` and workspace-limited tokens cannot sync (403). | owner |
| Q7 | Is `user_prefs.day_start` / `week_start` readable over REST (e.g. `/api/v1/me`)? | Today bucketing for a client that does not pull `user_prefs` via sync. **Not blocking this client:** it pulls `user_prefs` through sync and reads both from the synced registers (day start #113, week start #188). Still open for a REST-only client. | server / upstream |
| Q8 | Time zone of the owner's server container? | REST completion and skipping of repeating tasks use the server's local date: where a completion-relative rule counts from and where an overdue series catches up to ([Repeating tasks](#repeating-tasks-complete-skip-reopen-and-reschedule-d9)). | owner |
| Q9 | Will `/api/v1/push/apple` ever accept bearer tokens, and can the relay serve a third-party bundle id (topic), or must we run our own relay? | WP-06 is blocked for APNs without one of these. | upstream |
| Q10 | Should clients always back off on 429 without `Retry-After`; is there a recommended minimum sync interval? | Polling and retry policy. (Upstream lists both as open.) | upstream |
| Q11 | ~~Does swift-openapi-generator accept OpenAPI `3.1.1` and the 1.8 MB / 438-operation file, with an operation filter?~~ **Answered in WP-20 (#48):** it accepts and builds the filtered file, but drops every `anyOf [$ref, null]` property (no `due` on tasks), can't send `null` in a PATCH, and makes `priority` a frozen enum. The client is hand-written over URLSession; `openapi.yaml` stays the reference. Note: the schema says DELETE answers 200 with no content, api.md says 204; the client accepts any 2xx. | Tooling for OpenTodoAPI. | answered |
| Q12 | Why is there no `v1.12.0` tag although 1.12.0 is in the CHANGELOG as released? | Only matters if the owner runs 1.12.0: pin from the server's `/api/v1/openapi.json` instead. | upstream |
| Q13 | With Access mode B (D4), will the owner bypass `/api/v1/health`, `/healthz` and `/api/v1/openapi.json` in Access, or must the app sign in to Access before it can even read the version? | Order of the sign-in probe (cloudflare.md). | owner / WP-05 |
| Q14 | Is `OPENTODO_PUSH` on and is the Apple relay switch on? | WP-06. | owner |
| Q15 | Does the client behave against a real 1.20.0 server as the fixtures say ([OpenTodo 1.20.0 compatibility check](#opentodo-1200-compatibility-check-issue-25))? | The local two-client check covered part of this matrix. Until the rest is verified, the tested version stays 1.15.0 and a 1.20.0 server reads as "newer than tested". | server (owner, after an upgrade; test account, WP-05) |
| Q16 | Does a 1.20.0 server ever serve a `comment.task_id` op for a comment on a note (its schema default is `""`), and does it purge a note's comments with the note? | The client shows a comment only under a task ID that is not empty, so either answer keeps such comments out of task conversations; the fixtures cover both forms. | upstream / server |

**On Ramble open question 8 (addressed to WP-04):** per WP-07, a change set's `patch` holds sync op-schema field values. Those field names and value kinds are the op schema in section 3 (authoritative list: [SURF] `ops.task`, `ops.project`, `ops.label`, `ops.section`). How they enter this app's outbox depends on Q4 (full sync engine or hybrid).
