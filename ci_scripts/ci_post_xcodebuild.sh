#!/bin/bash
# Xcode Cloud post-xcodebuild script: runs after each xcodebuild command, also when it failed.
# docs/release.md, "Xcode Cloud".
#
# Archive actions: runs the release checks of scripts/release/archive.sh on the new archive
# (scripts/release/verify_archive.py: no server address, not the placeholder bundle ID, Watch app,
# its complication and the widget and Share extensions embedded with matching IDs and numbers,
# App Group, export compliance, privacy manifests, entitlements; for a Mac archive also the app's
# Keychain access group, which the export keeps as archived and never adds, audit I-2).
# A failed check fails the action, so the build does not reach TestFlight. Xcode Cloud chooses
# the build number itself, so the check takes it from the archive and verifies that the Watch
# app and every extension have the same one. For a Mac archive it then checks the app Xcode
# Cloud signed for App Store Connect (see check_distributed_app). Then it drops tester notes
# written for another version (see the end).
set -euo pipefail

# shellcheck source=ci_scripts/common.sh
source "$(dirname "$0")/common.sh"
require_xcode_cloud
describe_action

if [[ "${CI_XCODEBUILD_ACTION:-}" != "archive" ]]; then
    exit 0
fi
if [[ "${CI_XCODEBUILD_EXIT_CODE:-1}" != "0" ]]; then
    echo "xcodebuild archive failed (exit ${CI_XCODEBUILD_EXIT_CODE:-?}); no archive to check."
    exit 0
fi

case "${CI_PRODUCT_PLATFORM:-}" in
    iOS) platform=ios ;;
    macOS) platform=macos ;;
    *) fail "Unexpected platform '${CI_PRODUCT_PLATFORM:-}' for an archive; OpenTodo archives iOS (with the Watch app) and macOS." ;;
esac

# Prints the first Dayline.app under the directory "$1"; nothing when there is none.
app_under() {
    # "|| true": an unreadable folder on the way must not end the script (set -e, pipefail).
    find "$1" -type d -name Dayline.app -prune -print 2>/dev/null | sort | head -n 1 || true
}

# Prints the Dayline.app that "$1" holds: "$1" may be the app itself, a directory with the app,
# an installer package, or a directory with one. A package is expanded into the new directory
# "$2". Prints nothing when no app is found.
find_distributed_app() {
    local signed="$1" expanded="$2" found="" package=""
    if [[ -d "$signed" ]]; then
        if [[ "$(basename "$signed")" == Dayline.app ]]; then
            echo "$signed"
            return 0
        fi
        found="$(app_under "$signed")"
        if [[ -n "$found" ]]; then
            echo "$found"
            return 0
        fi
        package="$(find "$signed" -type f -name '*.pkg' -print 2>/dev/null | sort | head -n 1 || true)"
    elif [[ -f "$signed" && "$signed" == *.pkg ]]; then
        package="$signed"
    fi
    if [[ -n "$package" ]] && pkgutil --expand-full "$package" "$expanded" >/dev/null 2>&1; then
        app_under "$expanded"
    fi
}

# The Mac app as Xcode Cloud hands it to App Store Connect (security review S10). The archive is
# signed for development without a provisioning profile, so the archive check leaves "signed
# with an application identifier" to the export (--export-method app-store-connect, as
# scripts/release/archive.sh does). Xcode Cloud names the exported, App Store signed product in
# CI_APP_STORE_SIGNED_APP_PATH; when the app can be found there, its entitlements must hold the
# application identifier (or a Keychain access group), or the action fails. Apple's reference
# does not say whether that path is a directory, the app or a package, so all three are
# handled; without the variable or without an app in it the check is reported as skipped and the
# archive's own checks stand. They include the Keychain access group (keychain-access-groups,
# App/OpenTodo-Mac.entitlements) that build 20261213.904 lacked, so a skip here no longer lets an
# app without it through (audit I-2). "$1": a directory for temporary files.
check_distributed_app() {
    local checks="$1" signed="${CI_APP_STORE_SIGNED_APP_PATH:-}" distributed
    local name="macos: distributed app is signed with an application identifier (data protection keychain)"
    if [[ -z "$signed" ]]; then
        echo "skip  $name: CI_APP_STORE_SIGNED_APP_PATH is not set"
        return 0
    fi
    if [[ ! -e "$signed" ]]; then
        echo "skip  $name: nothing exists at CI_APP_STORE_SIGNED_APP_PATH"
        return 0
    fi
    distributed="$(find_distributed_app "$signed" "$checks/distributed")"
    if [[ -z "$distributed" ]]; then
        echo "skip  $name: no Dayline.app found at CI_APP_STORE_SIGNED_APP_PATH (not the app, a directory with it or a package that expands to it)"
        return 0
    fi
    # An app whose entitlements cannot be read fails in verify_archive.py: it has no application
    # identifier either.
    codesign -d --entitlements - --xml "$distributed" >"$checks/distributed.entitlements.plist" 2>/dev/null || true
    python3 scripts/release/verify_archive.py --signed-app-entitlements "$checks/distributed.entitlements.plist" \
        || fail "The Mac app signed for App Store Connect failed its entitlement checks and must not reach TestFlight. See the failed checks above."
}

cd "${CI_PRIMARY_REPOSITORY_PATH:?CI_PRIMARY_REPOSITORY_PATH is not set}"
archive="${CI_ARCHIVE_PATH:?CI_ARCHIVE_PATH is not set}"
app="$archive/Products/Applications/Dayline.app"
[[ -d "$app" ]] || fail "No Dayline.app in the archive at CI_ARCHIVE_PATH."

if [[ "$platform" == macos ]]; then
    info="$app/Contents/Info.plist"
else
    info="$app/Info.plist"
fi
build_number="$(python3 -c 'import plistlib, sys; print(plistlib.load(open(sys.argv[1], "rb")).get("CFBundleVersion", ""))' "$info")"
[[ -n "$build_number" ]] || fail "The archived app has no build number (CFBundleVersion)."

checks="$(mktemp -d)"
trap 'rm -rf "$checks"' EXIT
# The app record's bundle ID (CI_BUNDLE_ID) is the second source: the archive must carry exactly
# that ID, and the Watch app <id>.watchkitapp.
# The workflow "TestFlight" distributes through App Store Connect, which signs the app again
# with a distribution profile: the same rule as archive.sh with its export options.
# Cloud archives can go straight to TestFlight. The 1.1.0 iOS release needs
# archive.sh --push and its signed export check before distribution.
verify_args=(--for-upload --archive "$archive" --platform "$platform" --build-number "$build_number"
    --expect-bundle-id "${CI_BUNDLE_ID:?CI_BUNDLE_ID is not set}" --export-method app-store-connect)
codesign -d --entitlements - --xml "$app" >"$checks/app.entitlements.plist" 2>/dev/null \
    || fail "Could not read the app's entitlements."
verify_args+=(--app-entitlements "$checks/app.entitlements.plist")
if [[ "$platform" == ios ]]; then
    codesign -d --entitlements - --xml "$app/Watch/OpenTodoWatch.app" >"$checks/watch.entitlements.plist" 2>/dev/null \
        || fail "Could not read the Watch app's entitlements."
    verify_args+=(--watch-entitlements "$checks/watch.entitlements.plist")
    plugins="$app/PlugIns"
    # The Watch complication (WP-51); verify_archive.py reports it when it is missing.
    complication="$app/Watch/OpenTodoWatch.app/PlugIns/OpenTodoWatchComplication.appex"
    if [[ -d "$complication" ]]; then
        codesign -d --entitlements - --xml "$complication" >"$checks/complication.entitlements.plist" 2>/dev/null \
            || fail "Could not read the Watch complication's entitlements."
        verify_args+=(--complication-entitlements "$checks/complication.entitlements.plist")
    fi
else
    plugins="$app/Contents/PlugIns"
fi
# The widget and Share extensions (WP-51); verify_archive.py reports one that is missing.
if [[ -d "$plugins/OpenTodoWidgets.appex" ]]; then
    codesign -d --entitlements - --xml "$plugins/OpenTodoWidgets.appex" >"$checks/widgets.entitlements.plist" 2>/dev/null \
        || fail "Could not read the widget extension's entitlements."
    verify_args+=(--widgets-entitlements "$checks/widgets.entitlements.plist")
fi
if [[ -d "$plugins/OpenTodoShare.appex" ]]; then
    codesign -d --entitlements - --xml "$plugins/OpenTodoShare.appex" >"$checks/share.entitlements.plist" 2>/dev/null \
        || fail "Could not read the Share extension's entitlements."
    verify_args+=(--share-entitlements "$checks/share.entitlements.plist")
fi

echo "Checking the $platform archive (build $build_number)..."
python3 scripts/release/check_sqlcipher.py "$app" "$platform" || fail "SQLCipher failed its release checks."
python3 scripts/release/verify_archive.py "${verify_args[@]}" \
    || fail "The $platform archive failed its release checks; it must not reach TestFlight."
if [[ "$platform" == macos ]]; then
    check_distributed_app "$checks"
fi

# Tester notes: Xcode Cloud uploads TestFlight/WhatToTest.<locale>.txt (next to the project) as
# "What to Test" with the build. The changelog workflow writes them, naming the version on the
# first line. On a tag build, notes written for another version are removed, so testers never
# read the last version's notes; this never fails the build. docs/release.md, "Changelog".
python3 scripts/release/changelog.py check-tester-notes --tag "${CI_TAG:-}" --dir TestFlight \
    || echo "warning: could not check the tester notes; they are uploaded as they are."
