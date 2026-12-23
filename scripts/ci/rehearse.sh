#!/bin/bash
# Called from the clean release checkout, including when tooling is newer.
set -euo pipefail
out=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dayline-rehearsal.XXXXXXXX")
echo "Release rehearsal: $out"
python3 scripts/release/changelog.py feed
git diff --exit-code -- website/changelog.xml
for platform in iOS macOS; do
  archive="$out/$platform.xcarchive"
  scripts/ci/xcodebuild.sh archive -derivedDataPath "$out/DerivedData" -scheme OpenTodo -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$archive" \
    -disableAutomaticPackageResolution CODE_SIGNING_ALLOWED=NO \
    BUNDLE_ID_PREFIX=org.dayline.ci DEVELOPMENT_TEAM=CI00000000 CURRENT_PROJECT_VERSION=1
  python3 scripts/release/check_sqlcipher.py "$archive/Products/Applications/Dayline.app" \
    "$(echo "$platform" | tr '[:upper:]' '[:lower:]')"
  python3 scripts/release/verify_archive.py --archive "$archive" \
    --platform "$(echo "$platform" | tr '[:upper:]' '[:lower:]')" \
    --expect-bundle-id org.dayline.ci --build-number 1
done
git diff --exit-code -- '*.resolved'
