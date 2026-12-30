# Push contract of OpenTodo 1.34.0

What a server asks of Dayline before it wakes an iPhone, checked against a real instance. This folder changes nothing in the app, the server or the relay.

## Run it

On a Mac, with the system's Python and OpenSSL and the [official 1.34.0 binary](https://github.com/OpenTodoApp/OpenTodo/releases/tag/v1.34.0) (61 MB, commit `bdb3190b`):

```sh
curl -fLo /tmp/opentodo-darwin-arm64 https://github.com/OpenTodoApp/OpenTodo/releases/download/v1.34.0/opentodo-darwin-arm64
chmod +x /tmp/opentodo-darwin-arm64
nice -n 18 python3 scripts/push/contract/check.py /tmp/opentodo-darwin-arm64
```

It takes about 20 seconds. Any file but the pinned release is refused. The server, its owner, its members and their reminders are synthetic and are removed afterwards. macOS refuses the server every connection that leaves the machine.

[stub_relay.py](stub_relay.py) stands in for the relay over HTTPS. It checks bodies and signatures as the protocol says, records every request and contacts nobody. Its certificate comes from an authority made for the run. OpenTodo verifies it as always, but against that authority instead of the Mac's: `SSL_CERT_FILE`, with `GODEBUG=x509sslcertoverrideplatform=1` because this release was built with Go's older default. No keychain is touched. A certificate from another authority or for another name is refused (`test_12`).

## What Dayline has to do

**Preflight.** Any member may read `GET /api/v1/settings/push/apple-relay`: `{"enabled", "url", "urlFixedBy"}`. Dayline's API token is enough for this. Go on only if `enabled` is true, `url` is exactly Dayline's relay and `GET /api/v1/me` names the expected account. 404 means that the server runs without push. Only the owner can turn the switch on or set the address (`test_01`, `test_02`, `test_15`).

**Ask for a web session.** Registering, reporting the schedule, removing by ID and the status route accept the `opentodo_session` cookie and no token. Read tokens get 403 `insufficient_scope` on the writes. Full, admin and native app sign-in tokens get 403 `session_required`. So a normal user who connected Dayline with a token has to sign in once more, knowingly. Send `Origin` with the server's address on every write: a `DELETE` without it gets 403 `bad_origin` (`test_03`, `test_04`).

**Plan for the end of that session.** It lasts 90 days unless the server sets `OPENTODO_SESSION_DAYS`, and using it does not prolong it. When it expires, is signed out or ends with a password change, the due token gets 401 and the server sends no more wakes. Nobody tells the phone. Dayline should keep the end date, ask in time, and show push as off after a 401 (`test_11`).

**Register** with `POST /api/v1/push/apple` (201):

| Field | Value |
| --- | --- |
| `deviceId` | the device ID Dayline's sync sends, unchanged (`opentodo-apple:<uuid>`). With any other value the phone is woken for its own changes. The experiment's bare upper-case UUID is wrong (`test_06`). |
| `token` | the APNs token in hex, 64 to 200 digits |
| `environment` | `production` or `development`, as in the signed entitlement. TestFlight is `production`. |
| `dueToken` | 32 random bytes as base64url without padding |
| `includeContent` | `false`. With `true` the due route also answers task titles. |

Five registrations an hour for each user, refused ones included. Then 429 with `Retry-After`. Do not retry 502 `relay-unreachable` in a loop (`test_05`, `test_12`).

**Report the schedule** with `PUT /api/v1/push/apple/{id}/schedule`, after the local notifications are really set:

- `cursor` is the sync cursor those notifications reflect. A change after it leads to a refresh, or to a due wake at the reminder's time.
- `until` (milliseconds) is how far they reach. The server believes it: an unchanged reminder up to then gets no wake. Dayline sets at most 64 notifications within seven days, snoozes included. If any did not fit, `until` has to end just before the first of them, or that reminder is lost on both sides (`test_07`).

**Renew** when the report answers `"renew": true`: the handle ends within 7 days (it lasts 30), the relay refused it, or the server uses another relay. Run the preflight again first. In the same session leave out `dueToken`; the ID and the token stay. In a new session that gets 404, so send a new `dueToken`, which ends the old one. Register again as well after 404 from a report (`test_08`, `test_09`).

**On a wake** trust nothing in it. There are only two:

```json
{"aps":{"content-available":1},"v":1}
{"aps":{"alert":{"title-loc-key":"PUSH_DUE_TITLE","loc-key":"PUSH_DUE_BODY"},"mutable-content":1,"sound":"default","category":"opentodo.reminder"},"v":1}
```

The first asks for a sync and a new report. The app needs both localized strings for the second. Dayline 1.1 uses only the generic alert. An optional service extension could also read `GET /api/v1/push/apple/due` with `Authorization: Bearer <dueToken>`: `{"reminders":[{"id","taskId","fireAt"}]}`, open tasks from five minutes ago to one minute ahead, 30 reads an hour. The due token opens nothing else. A local notification for the same reminder may already have fired, so compare `id` and `fireAt`.

**Opt out** with `DELETE /api/v1/push/apple/due` and the due token (204). It works without the cookie and while the owner's switch is off. An OpenTodo 401 with code `unauthorized` means the token is no longer accepted. This cannot prove a registration was deleted if the user was deactivated. Do it before the account or the token is dropped (`test_10`).

## Limits no client can lift

- One relay address for the whole server. Pointing it at Dayline's relay takes push from the official OpenTodo app there. Only owners who accept that can offer it.
- No push with an API token alone. That needs a change in OpenTodo.
- At most one refresh in 20 minutes, about ten seconds after the change, and 4 due wakes an hour and 24 a day for each device (from the source). Local notifications stay the main path.
- A relay at a private or loopback address needs the owner's "allow private network targets". Setting it through the web interface says so. With `OPENTODO_APPLE_RELAY` the server starts, and each registration fails with 502 (`test_01`, `test_14`).

## Not covered

- Read in the source only: the 30 due reads an hour, the caps on wakes, the 20 minutes between refreshes, the due route's window, and `OPENTODO_SESSION_DAYS`.
- Apple, a phone, the notification extension and the Go relay. The stub shows what the server sends and accepts, not that anything is delivered.
- The Swift client. The checks speak HTTP directly, and to the server over plain loopback HTTP. In production that leg has to be HTTPS.
- Sign-in with a second factor or single sign-on, and end-to-end encrypted accounts.
- Real time: expiry is simulated by setting the session's end in the disposable database, and an old handle by a relay that grants 7 days.
