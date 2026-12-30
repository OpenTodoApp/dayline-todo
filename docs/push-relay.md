# Optional iPhone push in Dayline 1.1

The [1.1.0 iOS release](release.md#push-builds) includes relay support. Enrollment requires separate consent for one account on one iPhone. The ordinary build and local reminders work without a relay. The production relay and physical delivery still need verification.

## Before changing a server

OpenTodo 1.34.0 chooses **one Apple relay for the whole instance**. A Dayline relay uses the Dayline app's Apple team and topic. Replacing the official relay takes its service away from official-app users on that instance. Start with a separate test instance. No Dayline client changes this setting.

The administrator needs to configure and enable the exact HTTPS origin `https://push.dayline-todo.app` on an instance reserved for this route. Do this only once the relay is live and reachable. Local reminders continue to work if the owner declines. The relay has no access to the task database.

## On the phone

1. Use a push-enabled build. Turn on reminders and allow notifications. Use an account with a direct HTTPS server address at the root of its host.
2. Open Settings, Notifications, Set Up Push Reminders. Read the notice and choose Agree and Sign In. Use the same user as the current Dayline account. OpenTodo requires a web session even when the regular API token has full access. A normal member can register.
3. Dayline opens an isolated, temporary browser for this server. Cross-origin sign-in, Cloudflare Access and servers under a path are unsupported. Dayline checks the signed-in user and the server's relay setting before sending a device token.
4. To stop, use Turn Off Push Reminders. Changing accounts or turning off reminders also stops this enrollment. If the phone is offline, the server may still send alerts until it confirms the removal. Reopen Dayline on a working network and use Retry. A pending removal prevents registering another account.

The web session has its own expiry, 90 days by default in OpenTodo 1.34.0. It can also be revoked or ended by a password change. Until Dayline next contacts the server, it may not know that remote delivery has stopped. Sign in again when prompted. Opening an encrypted account before its first unlock preserves a matching enrollment without starting a sync. A blocked or replaced account loses its enrollment. A deleted app can leave credentials in the device Keychain. An enrollment for a missing account is removed when the app can read its account list again.

## Delivery and privacy

- The private device Keychain holds the web session and a separate token for this registration. The latter can remove it even after the session is discarded. The sync device ID matches the ID used to write changes, so the server can skip the phone's own changes.
- The OpenTodo server sends the relay a device token, Apple environment and wake key. Later requests carry a handle, wake type, timestamp and signature. The relay can observe network addresses and delivery times. Task text, credentials for OpenTodo and account IDs stay out of those requests.
- A visible push says only that there is a reminder. This version has no notification service extension. It does not show a task title or offer an action on a task. A background push asks the app to run an ordinary automatic sync. It cannot pick an account or bypass a pause. [Apple can delay or discard a background update](https://developer.apple.com/documentation/usernotifications/pushing-background-updates-to-your-app).
- Local notifications remain essential. The app reports its sync cursor and the time through which local scheduling covers the account. The server may wake it for a change after that cursor or a reminder beyond that time. A stale report can cause a duplicate or missed notification. OpenTodo's relay limits a device to four due wakes per hour, 24 per day and three background wakes per hour. This is unsuitable for time-critical alarms.

Only the latest plan is sent, including a shorter horizon after restore. A network or server failure triggers up to three further attempts, after 2, 10 and 60 seconds. A plan still waiting in memory can be retried on foreground entry. On relaunch Dayline recomputes coverage from pending notifications. An overdue relative reminder on a repeating task can shorten coverage enough to cause duplicate alerts. The server may continue to use an earlier report while the phone is unreachable.

## Release verification

See [Push builds](release.md#push-builds) and the [pinned server checks](../scripts/push/contract/README.md). Before distributing, verify the production entitlement in an exported build, a dedicated Apple provider key and the TLS endpoint. Test sandbox and production separately. Do not mix their tokens.

Use a physical iPhone and a disposable account. Verify a reminder created elsewhere with Dayline in front, backgrounded and closed. Check for a single alert inside the local schedule and a generic alert beyond it. Verify a silent refresh, expired session, switching accounts during setup, loss of connectivity while opting out, reconnect, removal on sign-out and a locked encrypted account. Verify that neither the relay nor proxy access logs contain tokens or task details. Retain the normal local-only build until these checks pass.

## Integration tests

The push-enabled simulator build ran 68 tests across `RelayHostTests`, `RelayClientTests`, `RelaySignInTests` and `RelayEnrollmentTests`. The default build passed the same tests plus 14 existing notification tests. The built products contained the development environment and trusted HTTPS origin in the opt-in case and two empty values in the default case. The tests use synthetic credentials, substitute storage and simulated responses. The separate OpenTodo contract test used a real 1.34.0 server with a substitute relay. None of these tests establishes live Apple delivery.
