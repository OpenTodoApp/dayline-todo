# Direct Mac downloads

The GitHub edition is a universal Release build for macOS 26 and later. Its About page links to GitHub Releases. Updates are manual. The StoreKit transaction observer and tip section are inactive. Install only one edition at a time because both use the same bundle identifier, Keychain group and shared container.

## Prepare a build

Start from the reviewed revision of the direct Mac edition with a clean checkout. Use Xcode 27.2 and a fresh output directory outside the repository. Set these environment variables locally. Keep keys, generated profiles, account details and private logs out of the release.

- `OPENTODO_TEAM_ID` and `OPENTODO_BUNDLE_ID` select the existing team and app. The Mac development certificate and profiles for the app, widgets and Share extension must be available to Xcode.
- Sign in to Xcode with access to Developer ID signing for the selected team. The export uses that account.
- `OPENTODO_ASC_KEY_PATH`, `OPENTODO_ASC_KEY_ID` and `OPENTODO_ASC_ISSUER_ID_FILE` authorize notarization.
- `OPENTODO_DMG_IDENTITY` selects a local Developer ID Application signing identity for the disk image if available. The enclosed app and extensions always require Developer ID signatures.

Run these commands from the repository root with the chosen build number. The direct Mac flag is supplied only for this archive.

```sh
out=$(mktemp -d)
scripts/release/direct_mac.sh archive "$out" 20261221.652
scripts/release/direct_mac.sh export "$out" 20261221.652
scripts/release/direct_mac.sh package "$out" 20261221.652
```

The export uses Xcode automatic signing. The package step sends the app and then the disk image to Apple's notary service. Keep the two JSON results. If a submission times out, check its ID with `xcrun notarytool info` before resubmitting. A checksum is generated only after stapling.

## Verify and publish

Check the SHA-256 file in the output directory. Mount the DMG read-only and copy Dayline to a fresh folder. Verify the app with `codesign --verify --deep --strict --all-architectures`, `syspolicy_check distribution` and `spctl --assess --type execute`. Launch this copy and check the version. Avoid opening another installation in parallel.

Tag the exact source commit with a separate tag such as `macos/1.0.0`. Tags beginning with `v` may start TestFlight. Attach only the DMG and its SHA-256 file to a draft GitHub release. Compare both downloads with the local files before publishing. Retain the archive and dSYMs privately.
