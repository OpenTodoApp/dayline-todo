# Public release notes

## Changelog

Include a short user-facing changelog line in the pull request or use `none` for internal changes. See [Contributing](../CONTRIBUTING.md).

### Prepare and recover local release notes

From a clean topic branch, use the actual previous and current build commits. Save the merged PR descriptions as numbered Markdown files such as `42.md` in a temporary directory outside the checkout. The following example reads local files only. Replace the build number, commit variables and directory with the values for your build.

```sh
python3 scripts/release/changelog.py build --build 42 --since "$PREVIOUS_SHA" --until "$BUILD_SHA" --bodies-dir "$BODIES"
```

For a tagged release, use `python3 scripts/release/changelog.py release --tag "$TAG" --bodies-dir "$BODIES"` with the existing release tag. To rehearse without touching release files, run `python3 -m unittest discover -s scripts/release -p 'test_changelog.py'`. The tests create disposable repositories and local tags.

If interrupted, inspect the diff and rerun the same command with the original inputs. The script keeps an existing HTML entry, including reviewed edits, and rebuilds the feed and tester notes. If the HTML itself is incomplete, restore only the interrupted edit from the clean starting revision before retrying. Never substitute a later HEAD for the original build commit.

Compare the entries in `website/changelog.html`, `website/changelog.xml` and `TestFlight/WhatToTest.en-US.txt`. Check the tester instructions against the PRs in that range. Commit the three reviewed files together, push the branch and open a draft PR against main with the build number and source commit. Leave the local PR descriptions and generated social drafts out of the commit.

See the [1.1 distribution review](1.1-distribution.md) and [historical evidence](1.0-evidence-review.md).

## Local archive signing

For local signing with existing profiles, use `scripts/release/archive.sh --local-archives-only`.
It stops after verification without export, upload or provisioning updates.
Only when the maintainer has approved Xcode provisioning for Dayline, add
`--update-profiles --expect-bundle-id "$OPENTODO_EXPECT_BUNDLE_ID"` to
`--local-archives-only`. This checks the selected app and extension IDs
and requires successful Release CI on the clean revision before archiving.
Confirm the selected team and existing signing identity in Xcode first.
Automatic provisioning can change capabilities and signing profiles.
The separate `--no-upload` mode allows provisioning updates and exports signed packages.

## Push builds

The universal iOS target builds with push off by default. In 1.1 the [opt-in setup and registration](push-relay.md) run only on iPhone. The iPad uses local reminders. A default build names no relay, has no push entitlement and needs no push capability on the App ID. The Mac app, the Watch app and the extensions never have push.

`Config/DaylinePush.xcconfig` turns it on. The settings below must agree.

| | Debug | Release |
| --- | --- | --- |
| `DaylinePushRelayURL` in Info.plist | `https://push.dayline-todo.app` | `https://push.dayline-todo.app` |
| `DaylinePushEnvironment` in Info.plist | `development` | `production` |
| Entitlements file | `App/OpenTodo-iOS-Push.entitlements` | `App/OpenTodo-iOS-Push.entitlements` |

With push off, both keys are empty strings. `UIBackgroundModes` lists `remote-notification` in every build. The mode does nothing without the entitlement.

**Dayline 1.1.0 iOS uploads require push.** Use `scripts/release/archive.sh --push` and repeat `--push` with `--upload-only`. The upload check reads the archived version. The Xcode Cloud TestFlight hook rejects a 1.1.0 iOS archive without push. Use the local release path for the signed export check. Local development, unsigned CI builds and Mac releases remain independent of APNs. To check an archive without an upload, run:

```sh
scripts/release/archive.sh --push --platform ios --local-archives-only
```

For a build from Xcode, make `#include "DaylinePush.xcconfig"` the last line of `Config/Local.xcconfig`. Remove it before a release without push, because `archive.sh` refuses push settings without `--push`. For other command line builds, pass `-xcconfig Config/DaylinePush.xcconfig` to `xcodebuild`.

The App ID needs the Push Notifications capability. Modes that allow provisioning updates let Xcode add it to the developer account. These are the default upload, `--no-upload`, `--upload-only` and `--update-profiles`. Get the maintainer's approval first.

The entitlements file says `development` for Release too. Automatic signing archives with a development profile, and the App Store Connect export signs the app again for `production`. The archive check therefore accepts `development` and leaves the final value to the export. Before any upload, `--push` exports the iOS package into the output folder and checks that its relay, environment, signature and App Store profile all fit production. The upload is a second export of the same archive with the same options.

A Release build started from Xcode, for example in Instruments, is signed for development but reports `production`. Its push token doesn't work there. Pass `DAYLINE_PUSH_ENVIRONMENT=development` to `xcodebuild` for such a build. To check a signed device build, run `python3 scripts/release/verify_archive.py --signed-ios-app` with the options from its `--help`.

If `Config/Local.xcconfig` sets `OPENTODO_APP_ENTITLEMENTS`, that file replaces the push entitlements and `--push` stops before archiving. Xcode Cloud archives have push off, and its archive check refuses push.

## TestFlight approval

Prepare two archives for the same revision. The universal iOS app, widgets and Share extension must each declare both iPhone and iPad. The iOS archive also carries the companion Watch app and complication. Build macOS separately. Before distribution, open the same TestFlight build on iPhone and iPad and verify the Watch install from a paired iPhone.

On Apple Watch, open Today with a connected account. Check that the top-right button shows a distinct plus on the Iris fill and opens dictation. Check the live toolbar on small and large displays. The list snapshots cover only the sections below it.

On Mac, click in the middle of a wrapped title and insert a space, a word and a time. Check the insertion point after each key, including when a date suggestion appears. Repeat in notes. If it jumps, record the build, macOS version, keyboard layout and whether a suggestion, resize or sync coincided with the jump.

Open the same task on another device. Place the caret between two words on Mac without typing. Add a prefix on the other device, wait for the change to appear on Mac and type a space. The space should land between the same two words. Repeat with a suffix, then undo the remote edit before typing. Check notes as well as the title. Also check a change received while an input method is composing text.

On iPhone and iPad, select a word in a note. On another device insert a line immediately before the selection. After sync, type a replacement. Only the original word should change. Repeat with emoji and right-to-left text. Then start a local edit, change the note elsewhere and undo just the local typing. Leave the field and reopen the task on both devices. Both should show the remote text. Repeat with the title and with cancelled keyboard composition.

Use two test servers with matching project names. Start a task in Quick Add on one server and have another test user change that project to view-only. Add should keep the text and show a refusal. Pick an editable project explicitly and save. Check the task appears once there and in neither server's Inbox. Repeat the [lost destination and interrupted save checks](multi-server-labs.md#capture-retries-and-shortcuts) before and after upgrading a test account from 1.0.

On iPad, check with a hardware keyboard and a trackpad:

- Show and hide the sidebar, open a task beside its list and close it, in portrait and landscape.
- Edit a title, then resize the window to its narrowest and back. The text and the keyboard stay in the field.
- Type a period in the title. Cancel with `⌘.` and press ↓ once. The saved title returns and the next task opens. Repeat with Return to save the edit and ↑ to move back.
- Hold `⌘` for the list of commands and try those in [the iPad keyboard reference](help/ipad-keyboard.md). `⌘⌫` in a text field deletes text, not the task.
- Move through a list with the arrow keys and rest the pointer on rows, chips and sidebar items.
- Open two windows side by side and one task in a window of its own. A tapped reminder opens in the window used last.

Dispatch **Release CI** on `main`. For a squash merge of an internal owner PR, the workflow can reuse the latest successful PR run when the merge and PR have identical Git trees and the same base. It requires the private Apple matrix, all seven [private groups](workflow.md#internal-apple-matrix) including the separate iPad result, and the public package and aggregate jobs. All private results must be available by the end of the successful PR run. Missing evidence, a different tree or a focused run selects Full CI. Select `force_full` to repeat all tests. Either route checks the changelog feed and validates unsigned iOS and macOS archives, including extensions and Watch. It has no signing credentials or upload step.

The default local upload path and Xcode Cloud archive hook require a clean checkout and a successful latest Release CI run for that commit on `main`. If GitHub cannot confirm the run, retry after access returns. Local `--no-upload` remains available offline. For `--upload-only`, use the original clean revision. Rebuild archives with missing, dirty or mismatched revision records. Keep the existing signing, entitlement and device checks.

The archive check also confirms that Labs is absent, that every bundle is named Dayline and that the privacy manifests are complete. See [App Review notes](app-review.md) for the reviewer text and the open points before a submission.

## Builds without a tag

Write optional tester instructions under What to test. The maintainer prepares signed builds separately.

## Roadmap

The source is [roadmap.md](roadmap.md). Run `python3 scripts/release/roadmap.py --help` for the page generator.

## Export compliance

For 1.1, the app and embedded targets omit both `ITSAppUsesNonExemptEncryption` and `ITSEncryptionExportComplianceCode`. The archive verifier rejects either key. This leaves [Apple's questions](https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-export-compliance-information-for-beta-builds/) open for each uploaded build. Check both platforms in TestFlight. Hold TestFlight testing and distribution while compliance is unresolved.

**Historical decision for 1.0 only (2026-12-11, issue #356).** The owner recorded `NO` for 1.0 based on system protection for user data and bundled code for authentication. The detailed 1.0 analysis below is historical.

### 1.1 development update (2026-12-21)

The decision above covers the 1.0 release. The 1.1 source tree adds encryption of personal content for already encrypted accounts. This is separate from authentication. Encrypted sessions use a page-encrypted local database. Ordinary accounts continue using plaintext SQLite files. Shared workspaces and metadata require separate review. The 1.1 Release build can use this code. Recheck the submission answers for 1.1 before distribution.

| Purpose | Source | Implementation |
| --- | --- | --- |
| Opt into reminder delivery on iPhone | `RelayEnrollment.swift`, `RelayEnrollmentStorage.swift` | Apple CryptoKit generates a random 256-bit registration credential and computes a local HMAC-SHA256 to detect changes of APNs device token. The device-only Keychain holds the web session and revocation material. |
| Sign in for push, register and report local scheduling | `RelaySignInWebView.swift`, `RelayClientTransport.swift` | System TLS in a nonpersistent WKWebView and an ephemeral URLSession. No custom certificate handling or bundled encryption for these requests. |
| Read and write protected fields | `EncryptedContent.swift`, called by `EncryptedExchange.swift` | Apple CryptoKit AES-256-GCM with authenticated register context |
| Unlock an existing account | `UnlockEncryption.swift` | Apple CommonCrypto PBKDF2-HMAC-SHA256 for a passphrase, CryptoKit SHA-256 and HKDF-SHA256 for recovery, CryptoKit AES Key Wrap for unwrapping |
| Load the device key for sync | `EncryptedAccountTransport.swift`, `KeychainCredentialStore.swift` | CryptoKit SymmetricKey and the system Keychain with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` |
| Migrate an earlier encrypted account | `SealedSQLiteStore.swift`, `KeychainCredentialStore.swift` | Apple CryptoKit AES-256-GCM authenticates the previous format with account and server context. SHA-256 detects changes to the source during conversion. Each account keeps an independent key in the device-only Keychain. |
| Bind a discard confirmation to one unchanged private or revoked shared edit | `BlockedTextDiscard.swift` | Apple CryptoKit HMAC-SHA256 with a random, process-local key. No ticket is persisted or sent. |
| Verify a discard confirmation for an entire group of uploads | `BlockedUploadGroup.swift` | `DiscardSeal` uses the same process-local HMAC to cover the group and its dependencies. |
| Check whether tasks changed before deletion | `GuardedDeletions.swift` | `SharedIntent.digest` uses SHA-256 for local comparison of the registers and the combined record. |
| Assign stable IDs to copies made from the trash | `LiveRepository+Trash.swift` | `NameID.make` uses the app's SHA-256 implementation. This use was present in 1.0. |
| Match an offline change to the original sharing decision | `EncryptedSharedIntent.swift` | Apple CryptoKit SHA-256 digest of the queued value for local comparison |
| Encrypt the account database page by page (Apple builds) | `SealedSQLiteStore.swift`, `LegacySQLiteImport.swift` (both `import SQLCipher`), GRDB 7.12.1 vendored in `Packages/OpenTodoKit/Vendor/GRDB.swift` | On Apple hosts the vendored GRDB manifest pins `SQLCipher.swift` to SQLCipher 4.22.0. The app links this library in place of system SQLite for all accounts. Only encrypted accounts use a database key. `LiveRepository+AccountBound.swift` opens that store. `SealedSQLiteStore.swift` derives an account-bound raw database key with CryptoKit HKDF-SHA256 and passes it to GRDB's `usePassphrase`. A Linux build keeps GRDB's system SQLite without encryption |
| Save an Inbox task from the Share extension for an encrypted account | `SealedShare.swift` | Apple CryptoKit HPKE with X25519, HKDF-SHA256 and ChaCha20-Poly1305. `SharedContainer+ShareInbox.swift` seals a command. `ShareInboxKeyStore.swift` creates or retrieves the private key in the app’s Keychain. `AccountShareInbox.swift` opens the command for its destination account. See [encrypted shares](encrypted-share-inbox-1.1.md). |
| Protect local server favorites | `ServerFavorites.swift` | System file protection until first authentication on iOS, with backup exclusion. The file contains local aliases and cached pins for accounts verified as unencrypted. |
| Protect encrypted accounts and drafts | `EncryptedSessionStorage.swift` | Owner-only permissions, backup exclusion and system file protection until first authentication on iOS. The registry and folder names remain outside the sealed database. |
| Keep snoozes for inactive ordinary accounts | `HeldSnoozeFiles.swift` | System file protection until first authentication on iOS. The file holds reminder and task IDs and times. It contains no task text. |

The [SQLCipher.swift manifest](https://github.com/sqlcipher/SQLCipher.swift/blob/356aa093b6b29a66b015f6adb11cf08663504a48/Package.swift) pins the binary archive by checksum. The iOS arm64 and macOS arm64 and x86_64 framework binaries contain the strings `4.22.0`, `commoncrypto` and `aes-256-cbc`. They import CommonCrypto functions for encryption, HMAC and key derivation. The framework's own short bundle version is `1.0`. Use the package pin and compare each archived architecture with the pinned binary. During the signed database check, confirm the SQLCipher version, provider and active cipher on a test database without logging credentials or data. The strings and imports alone cannot establish the active settings.

The 1.0 decision covers OS data protection and bundled authentication code. SQLCipher introduces third-party encryption of user data. The owner needs to complete an export review before distributing any 1.1 build. This inventory is not legal advice. For each upload, verify the processing and export status in App Store Connect before adding any testers.

Before distributing 1.1, review the actual archive and the complete inventory against [Apple's encryption documentation table](https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/) and [export compliance overview](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance/). Confirm the answers for every distribution territory, including France, and record the owner's decision here. The inventory tests check the source changes. They cannot establish an exemption. The existing declaration remains unchanged pending that review.

### What ships in 1.0 (inventory, searched 2026-12-11)

Searched in `App`, `Watch`, `Extensions` and `Packages/OpenTodoKit/Sources`; [`scripts/release/crypto_inventory.py`](../scripts/release/crypto_inventory.py) repeats the search.

| Use | Where | Algorithm, and whose code | Encrypts user data? | Talks to |
| --- | --- | --- | --- | --- |
| HTTPS for the API, sync, the Access metadata request and the relay poll | `HTTPTransport.swift` (`URLSession`, ephemeral, no cookie or credential store, no certificate handling of its own) | TLS as the system negotiates it. App Transport Security is at its defaults except `NSAllowsLocalNetworking`: a server on the local network may be reached without TLS | Yes, in transit: tasks and credentials. The system's TLS | The server the user chose; during browser sign-in also Cloudflare's relay |
| Sign-in window inside the app | `AccessLoginWebView.swift` (`WKWebView`, non-persistent store) | The system's TLS in WebKit | The sign-in pages only | The server's Cloudflare Access login and the identity provider it sends the user to |
| Sign-in in the system browser | `WebAuthenticationBrowser.swift` (`ASWebAuthenticationSession`) | The browser's TLS; the app sees none of it | No | Cloudflare Access and the identity provider, from the browser |
| Credentials at rest | `KeychainCredentialStore.swift` (`SecItem…`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`); `RetiredLabsCredentials.swift` (`SecItemDelete` only: removes the items Labs left, once) | The system's Keychain | Credentials, not tasks | Nobody |
| Files at rest | `LiveRepository+SQLite.swift` (database folder), `Accounts.swift` (account list), `WatchTransport.swift` (Watch bridge files), `SharedContainer.swift` (iOS and Watch App Group files), `AvatarStore.swift` (profile pictures): data protection class "until first user authentication" | The system's file data protection. The database is plain SQLite through GRDB, without SQLCipher | Yes, at rest. The system's | Nobody |
| iPhone and Watch link | `PhoneWatchLink.swift`, `WatchConnectivityLink.swift` (`WCSession`) | Apple's WatchConnectivity; the app adds nothing | Yes, in transit, by the system | The user's own paired Watch |
| Random numbers | `NaClBox.swift` (`SecRandomCopyBytes`) | The system's generator, for the one-time key pair below | No | Nobody |
| **Opening the Access sign-in handover** | `Curve25519.swift`, `Salsa20.swift`, `Poly1305.swift`, `NaClBox.swift` in `OpenTodoCredentials/NaCl`; called from `AccessHandover.swift` and `BrowserAccessLogin.swift` | **The app's own Swift code:** NaCl `crypto_box`, that is X25519 key agreement ([RFC 7748](https://www.rfc-editor.org/rfc/rfc7748)), HSalsa20 key derivation and XSalsa20-Poly1305 with a 256-bit key (published by D. J. Bernstein; Poly1305 also in [RFC 8439](https://www.rfc-editor.org/rfc/rfc8439)). Checked against published test vectors | **No.** It decrypts one message per sign-in: the Access token that Cloudflare sealed to a key pair made for that sign-in. The key pair lives in memory until the sign-in ends. The app never encrypts with it (`seal` is internal and used by tests only) | Cloudflare's relay `login.cloudflareaccess.org`: the public key goes out, the sealed token comes back |
| Name-based IDs | `NameID.swift` | The app's own SHA-256 (FIPS 180-4), a hash | No: nothing is encrypted; it derives the IDs of repeating tasks' occurrences | Nobody |

The handover box and the SHA-256 are linked into the iPhone, iPad and Mac app only. The Watch app, the Watch complication and the widget and Share extensions link neither, hold no credentials and make no network connection (the Watch reaches the server through the iPhone).

Not present: CryptoKit, CommonCrypto or any third-party cryptographic library; certificate pinning or any other change to the system's trust evaluation; an encrypted database; end-to-end encryption of tasks; any protocol besides HTTPS. The only third-party code that ships is GRDB.

### Why the 1.0 answer is "No"

1. **Apple's rule for the key.** The value is `NO` when the app "doesn't use encryption, or if it only uses forms of encryption that are exempt from export compliance documentation requirements", and "the use of encryption that's built into the operating system—for example, when your app makes HTTPS connections using URLSession—is exempt from export documentation upload requirements" ([Complying with Encryption Export Regulations](https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations), [`ITSAppUsesNonExemptEncryption`](https://developer.apple.com/documentation/bundleresources/information-property-list/itsappusesnonexemptencryption)). Every row above except the handover and the hash is encryption "limited to that within the Apple operating system", for which Apple asks for no documentation ([Export compliance documentation for encryption](https://developer.apple.com/help/app-store-connect/reference/export-compliance-documentation-for-encryption)). A hash encrypts nothing.
2. **The handover box is authentication.** The US rules that Apple's questions point to ([Overview of export compliance](https://developer.apple.com/help/app-store-connect/manage-app-information/overview-of-export-compliance)) control items that use "cryptography for data confidentiality", and define that as any cryptographic function **other than**, among others, "authentication" and "key management in support of" it (Commerce Control List, Category 5 Part 2, ECCN 5A002.a, Technical Note 1; software follows through 5D002: [Supplement No. 1 to Part 774](https://www.ecfr.gov/current/title-15/part-774/appendix-Supplement%20No.%201%20to%20Part%20774)). "Authentication" there includes "all aspects of access control where there is no encryption of files or text except as directly related to the protection of passwords, Personal Identification Numbers (PINs) or similar data to prevent unauthorized access" ([15 CFR § 772.1](https://www.ecfr.gov/current/title-15/section-772.1)). The box does exactly that and nothing else: it unwraps a sign-in token, which is data of the same kind as a password, on its way from the browser to the app; the X25519 step is the key agreement for it. No file, task or other text of the user passes through it, and the app has no way to apply it to anything else.
3. **The algorithms are published, not proprietary.** "Non-standard cryptography" in the US rules means functionality that is proprietary or unpublished: not adopted by a standards body "and [not] otherwise been published" (§ 772.1; Apple quotes the same definition in its overview). X25519 and Poly1305 are specified in RFCs (7748 and 8439, informational documents of the IRTF, and X25519 is part of TLS 1.3); XSalsa20 and the box construction are published and widely implemented (NaCl, libsodium, Go's `x/crypto`), though XSalsa20 itself has no document of the IETF, ISO or IEEE.

Regulation text read from the eCFR as in force on 2026-11-01; Apple's pages on 2026-12-11.

### Judgement calls for 1.0

The decision is the owner's, and so is the liability: Apple states that "you're responsible for all liabilities associated with misinterpretation of export regulations or claiming exemption inaccurately" (overview, above). These points are not settled by the sources and are confirmed by the owner before the first build goes to external testers or to the App Store:

- **Apple's table reads differently on its face.** It lists "an industry standard algorithm, not provided within the Apple operating system" as needing a French encryption declaration when the app is offered in France. The "No" here relies on point 2: that an algorithm used for authentication alone is not what that row means. Apple's public pages do not say so in these words. The questions App Store Connect itself asks (App Information › App Encryption Documentation › +) are behind the owner's login and were not read for this record. **The owner runs through them once**, answering for the inventory above, and checks that they end in "no documentation required". If they do not, the key becomes `YES` with Apple's code (`ITSEncryptionExportComplianceCode`) or the documents Apple names, and this section changes.
- **Whether a token is "similar data" to a password** in the sense of § 772.1, and whether shipping a general-purpose box implementation that the app only ever uses to open that token counts as authentication only. This record argues yes to both; an authority could see it differently. The code's capability is narrower than a library's (only `open` is reachable from the app), which the tests below keep true.
- **XSalsa20 has no standards-body document.** Under the US definition, published is enough. Apple's shorter wording ("not accepted by international standard bodies") could be read more strictly. If the owner wants no doubt here, the alternative is to answer the questionnaire as "standard algorithm, not from the OS" and file what it asks for.
- **France.** French law has its own declaration for supplying cryptography; whether its exception for means that only authenticate covers this app was not checked against the French text. It matters only if the app is offered in France.
- **Annual self-classification report.** Apple notes that an app using exempt encryption "might alternatively be required to submit a year-end self-classification report to the U.S. government". Whether one is due for a free app that relies on the system's TLS is decided by [15 CFR § 740.17](https://www.ecfr.gov/current/title-15/section-740.17)(b) and (e)(3) and the mass-market note (Note 3 to Category 5 Part 2); this record does not answer it.

### Keeping the record true

Any new use of encryption changes this section first, and the answer if needed. [`scripts/release/test_crypto_inventory.py`](../scripts/release/test_crypto_inventory.py) (run with the release tests and by the Linux CI job) fails when a shipped source file starts or stops using cryptography, when the NaCl folder gains a file, when anything but the Access handover uses the box, when `seal` becomes callable from the app, when a cryptographic library or a certificate check appears, when a file gains or loses an Apple cryptography API or a SQLCipher marker (`import SQLCipher`, `usePassphrase`, `PRAGMA key` and the like), or when a dependency appears, disappears or changes its version pin or `#if` condition in `Packages/OpenTodoKit/Package.swift` or in a package it vendors by `path:` (today `Vendor/GRDB.swift/Package.swift`), or when the `Vendor` folder gains a package. The vendored GRDB sources themselves are not scanned per file; the pinned SQLCipher dependency stands for them. It reads source text, so it shows where to look; it cannot prove what a Release binary links. `verify_archive.py` checks that no unreviewed answer or code ships in 1.1.
