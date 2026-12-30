# App Review notes

A draft for the maintainer, checked against the code. It is not a submission or a legal statement. Check it against the build you submit, and complete the [open points](#open-points-for-the-maintainer) first.

## Text for the Notes field

> Dayline is a task app for OpenTodo, a self-hosted task server. It is part of the OpenTodo organisation on GitHub (github.com/OpenTodoApp), where OpenTodo's developer is a co-owner of the Dayline repository.
>
> **You don't need a server or an account to review the main app.** On first launch choose Continue, then "Try the Demo Data", then "Get Started". The demo holds sample tasks on the device, sends nothing to a server and starts fresh at every launch. To leave it, open Settings and choose "Connect a Server…".
>
> Next to everyday tasks, the demo holds a sample project, "Caschys Blog". Its tasks link to that blog (stadt-bremerhaven.de) and to its pages on social networks; a link opens in the browser only when tapped. Dayline's developer writes for Caschys Blog, and the idea for Dayline came from articles about OpenTodo there.
>
> To try the timeline, go to Today and choose Timeline. Use a task’s menu to move it or change its duration. Undo reverses the last change.
>
> To try Ramble, open Quick Add in the main window and choose Ramble. Type a short note with one task per line, review the suggestions and select Add. Demo data supports typing only. To record, use a signed-in account on a supported device and allow microphone access. Speech recognition and task suggestions run on the device. Dayline keeps no recording.
>
> Widgets, the Share extension, Siri and Shortcuts, Spotlight, reminder notifications and the Apple Watch app follow a signed-in account only. On the demo data they show a signed-out or empty state.
>
> To test sharing with an encrypted account, sign in and unlock it once. Share a short note from another app to Dayline and choose “Save as Task”. The extension encrypts the note on this device. Open Dayline and unlock the same account to see it in the Inbox. The extension cannot read existing tasks. If saving is unavailable, “Copy Text” uses the device clipboard, where other apps may read the text.
>
> Links to other apps start disabled. Settings › Privacy lets you allow an app or action. Dayline shows the full address and asks every time before opening such a link, until you turn the question off for that app or action on this device. Cancel leaves the link unopened.
>
> Dayline has no accounts of its own, no ads, no analytics and no tracking. People sign in to a server that they or someone they trust runs.
>
> Settings › About › Support Dayline offers three optional, repeatable one-time tips via Apple in-app purchase. All functionality is free. There are no subscriptions, rewards or paid features.
>
> Permissions are asked only when a feature is turned on:
> - Calendars: Settings › Today & Upcoming › Show Calendar Events. Read only, on the device.
> - Open Quick Add › Ramble and start recording to request microphone access. Typing works without it.
> - Settings › Notifications controls reminders. Time Sensitive Notifications start off and apply only to explicitly timed reminders and their short snoozes.
> - Location (iPhone and iPad): Settings › Notifications › Location Reminders. "Always" is needed so that a reminder can fire on arriving at or leaving a place while the app is closed. The position stays on the device.
> - Local network: only when the server is on the local network.
>
> Background modes (fetch, processing) sync tasks with the person's server and refresh reminders, widgets and the Watch.
>
> Privacy policy: Settings › Privacy › Privacy Policy, and the first welcome page.

### Additional Notes for push-enabled 1.1 builds only

Include the following paragraph only after verifying the signed build, relay and reviewer account. The demo and an API token alone cannot exercise web sign-in.

> Push reminders are optional and off by default. On an iPhone with local reminders enabled, open Settings › Notifications › Set Up Push Reminders, choose Agree and Sign In, then sign in to the same account on the server’s own page. This connects one account on this device. The server reaches Apple through the Dayline relay. Visible pushes show a generic reminder. The remote notification background mode lets a silent push request a normal sync. To disconnect, choose Turn Off Push Reminders. Local reminders continue to work.

## What the archive check confirms

[`verify_archive.py`](../scripts/release/verify_archive.py) fails an archive when one of these is not true. Release CI runs it on unsigned iOS and Mac archives.

| Topic | Check |
| --- | --- |
| Hidden features (guideline 2.3.1) | No Labs code, strings or help in any file. [Labs](labs-access.md) exists in Debug builds only. |
| Test code | No fake sign-in and none of the UI tests' launch arguments (`--show-sign-in`, `--ramble-available`, the reset defaults) in any file. They exist in Debug builds only. |
| Ramble | The iOS and Mac apps explain microphone use. Signed Mac apps have the audio input entitlement. Extensions have neither microphone access nor a microphone purpose string. |
| Time Sensitive Notifications | Signed iOS and Mac apps have the entitlement. Widget, Share and complication extensions do not. |
| Name | The app, the Watch app, the widgets, the Share extension and the Watch complication are all named Dayline. |
| Privacy manifests | Every bundle has one and declares no tracking. |
| Required-reason API | The app, the Watch app and the widgets declare UserDefaults with CA92.1. |
| Sign-in on the Mac | The Mac app's entitlements declare its Keychain access group, which the App Store Connect export keeps as archived. |
| Signed archives | The iOS and Mac apps declare Time Sensitive Notifications. The Mac app also declares audio input for Ramble. The unsigned rehearsal cannot check signed entitlements. |

## Privacy manifests

| Bundle | Required reason | Why |
| --- | --- | --- |
| App | CA92.1 | Settings of the app itself |
| App | [C617.1](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons) | Detect a replaced or modified database in the app container before writing to it |
| Watch app, widgets | CA92.1 | They link `OpenTodoDesignSystem`, whose accent setting takes the app's own defaults. Release contains that type but doesn't call it there today, so this is the cautious declaration |
| Share extension, Watch complication | None | They don't link the design system |
| SQLCipher framework | E174.1, C617.1, 3B52.1 | Check the framework's own manifest in each archive using the [distribution checklist](1.1-distribution.md#signing-and-distribution-gates) |

Checked the app, extensions, Watch and package sources on 23 December 2026. `SealedSQLiteStore` reads file identity, size and modification time to reject stale writers. The archive check verifies the app’s declaration on both platforms. The App Group queue requests only directory and symbolic link flags. The search found no use of system boot time, disk space or active keyboard APIs in Dayline’s own sources. The Mac Debug app contained separate manifests for GRDB and SQLCipher. Repeat the check on the signed archives.

## Third-party code

Dayline 1.1 ships GRDB.swift and SQLCipher.swift on Apple platforms. Settings › About › Licences shows the MIT notice for GRDB and the BSD 3-Clause notice for SQLCipher. Check both dependencies and their privacy manifests in the signed archives before submission. `LegalInformationTests` fails when the package gains a dependency without a notice or when the text differs from the pinned version's file.

## App privacy answers

Use the table below only as the **local-reminders build** baseline for 1.0 and 1.1 without push. Confirm the settings of the actual submitted archive against the [privacy policy](../website/privacy.html). Dayline syncs tasks with the person’s own server. Apple processes tips through StoreKit. Dayline verifies the transaction locally and never forwards purchase details. When a server is behind Cloudflare Access and the person chooses to sign in to Access in the browser, the app asks Cloudflare's relay (`login.cloudflareaccess.org`, or `login.fed.cloudflareaccess.org` on Cloudflare's FedRAMP platform) for the result of that login. The request carries only a public key made for this one login, and the answer is encrypted so that only the device can read it ([`AccessHandover`](../Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/BrowserLogin/AccessHandover.swift), privacy policy, "Signing in through Cloudflare Access"). The login itself runs in the browser, between the person, Cloudflare and the sign-in methods the server's operator chose.

| Question | Answer | Why |
| --- | --- | --- |
| Do you or your third-party partners collect data from this app? | **No, we do not collect data from this app** ("Data Not Collected") | No analytics, crash reporter, advertising or tracking SDK, and no server of the developer. |
| Contact info, user content (tasks, comments, notes) | Not collected | Synced only with the person's own OpenTodo server; the developer has no access. |
| Location | Not collected | Location reminders compare the position with the reminder's area on the device; the position is never stored or sent. Place search goes to the person's server. |
| Identifiers | Not collected | The sync device ID is random and goes only to the person's server. No advertising or vendor identifier is read. |
| Usage data, diagnostics | Not collected | "Copy Diagnostics" only copies to the clipboard. "Report a Problem" opens GitHub's public form in the browser; the person decides what to submit there. TestFlight crash reports and feedback are Apple's, under Apple's terms. |
| Calendar events | Not collected | Read on the device only, never stored or sent. |
| Tracking | **No** | No data is linked with other companies' data or shared with data brokers (`NSPrivacyTracking` false in every manifest). |

### Push-enabled 1.1 review

Do not carry the local-only “Data Not Collected” answer over to a push-enabled submission without review. Check the [push route and release tests](push-relay.md#delivery-and-privacy) and the [archive settings](release.md#push-builds).

- The device Keychain holds the web session and revocation token. OpenTodo receives the sync device ID, Apple device token, environment, sync cursor and local scheduling horizon.
- The Dayline relay receives the Apple token, environment and wake key from OpenTodo. Later deliveries use a registration handle, wake type, timestamp and signature. The relay can observe network addresses and timing. It receives no task text, OpenTodo credentials or account IDs. Apple and the relay can see the target device and timing.
- Before submission, verify the deployed relay and proxy’s actual storage, logging, retention and deletion practices. Check what identifiers and delivery metadata each party handles and whether any can be linked to a person. Confirm App Privacy answers with the maintainer, reconcile the manifests and published English and German policy with the findings, and verify opt-out on a physical device. Keep any reviewer credentials in App Store Connect only.

## Optional tips

In App Store Connect, create three consumable purchases for the shared iPhone, iPad and Mac app. Use the names and descriptions in the [local StoreKit catalog](../Tests/OpenTodoTests/DaylineTips.storekit). Set the German prices below and check availability and pricing for other storefronts. Dayline displays the localized names and prices returned by StoreKit.

| Product ID | English | German | Germany |
| --- | --- | --- | --- |
| `dayline.tip.coffee` | Small coffee | Kleiner Kaffee | €0.99 |
| `dayline.tip.cake` | Coffee and cake | Kaffee und Kuchen | €2.99 |
| `dayline.tip.generous` | Generous tip | Großzügige Unterstützung | €4.99 |

For local testing select the catalog in the Xcode scheme under Run › Options › StoreKit Configuration. Leave the shared scheme unchanged. Check cancellation, approval, repeat purchases and the test purchase confirmation. [TestFlight uses the sandbox](https://developer.apple.com/documentation/storekit/testing-at-all-stages-of-development-with-xcode-and-the-sandbox), so these purchases do not charge testers. Disable the local catalog before testing App Store Connect products in the sandbox. Verify the paid apps agreement and banking and tax setup, add review screenshots and [submit the first purchases with the app version](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-in-app-purchase).

## Open points for the maintainer

- **Test account.** To let App Review try widgets, Siri, notifications and the Watch, provide a server and an API token in App Store Connect's sign-in fields. Never put them in this repository.
- **App privacy answers.** Review the [build-specific answers](#app-privacy-answers) before entering them in App Store Connect. They must match the [privacy policy](../website/privacy.html) and the manifests. Only the maintainer can give them, including whether the Cloudflare relay request described there changes any answer.
- **Archive privacy report.** Compare the signed archive’s privacy report with the manifests, including the report for GRDB.
- **Caschys Blog in the demo (guideline 5.2.1).** Keep the blog operator's written consent to show the blog's name and links ready in case App Review asks.
- **Export compliance.** The owner must confirm the [export compliance review](release.md#export-compliance) for the submitted build.
- **iPad.** The README, the release guide and the [roadmap](roadmap.md) all list iPad for version 1. Add iPad screenshots and run the iPad checks of the [release guide](release.md) on the build you submit.
