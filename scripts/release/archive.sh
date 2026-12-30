#!/usr/bin/env bash
# Archives OpenTodo for TestFlight and uploads it to App Store Connect: the universal iPhone and iPad app (with
# the Watch app embedded) and the Mac app. Owner checklist and first-time setup:
# docs/release.md.
#
# Usage (on a Mac with Xcode, from anywhere):
#   scripts/release/archive.sh [--build-number <n>] [--platform ios|macos|all]
#                              [--expect-bundle-id <id>] [--push] [--no-upload | --upload-only | --local-archives-only [--update-profiles]]
#
#   --build-number      CFBundleVersion of this build, for iPhone, iPad, Watch and Mac alike.
#                       Default: the UTC time, <yyyymmdd>.<hhmm without leading zeros>, which
#                       always grows. Never committed: project.yml keeps 1.
#   --platform          ios, macos or all (default all).
#   --expect-bundle-id  The app's bundle ID in App Store Connect (default: the environment
#                       variable OPENTODO_EXPECT_BUNDLE_ID). The iOS and Mac apps must have
#                       <id>, the Watch app <id>.watchkitapp: checked before archiving and
#                       in the archives. A mismatch stops the script before any upload.
#   --push              Make the iPhone and iPad app with push on (Config/DaylinePush.xcconfig;
#                       docs/release.md, "Push builds"). Required for 1.1.0 iOS uploads.
#                       The Mac app never has push. Before an upload, the iOS package
#                       is exported once more into the output folder and its signature checked.
#   --local-archives-only  Sign and check archives with installed profiles. No provisioning
#                          updates, export or upload. No App Store Connect key is read.
#   --update-profiles   Allow Xcode provisioning for local archives after successful Release CI.
#                       Requires --local-archives-only and the expected bundle ID. Uses the
#                       account in Xcode and can change Apple developer account settings.
#   --no-upload         Export the signed builds into the output folder instead of uploading.
#   --upload-only       Archive nothing: check the archives of an earlier run in
#                       build/release/<n>/ again, then export and upload them. Needs
#                       --build-number <n>.
#
# Signing: automatic, with the team and bundle ID prefix from Config/Local.xcconfig;
# -allowProvisioningUpdates lets Xcode create missing App IDs, profiles and certificates.
# Signed in either with the Apple ID in Xcode (Settings › Accounts) or with an App Store
# Connect API key with role Admin (docs/release.md), given only through these environment
# variables (the key file stays outside the repository, mode 600):
#   OPENTODO_ASC_KEY_PATH  OPENTODO_ASC_KEY_ID
#   OPENTODO_ASC_ISSUER_ID, or OPENTODO_ASC_ISSUER_ID_FILE: a file outside the repository
#   that holds the issuer ID
#
# Output: build/release/<build-number>/ (git-ignored): the archives, xcodebuild logs, the
# checked entitlements and, with --no-upload, the exported packages; --upload-only writes its
# logs into a new subfolder upload-<UTC time>/. On screen: paths and check results.
# Keep raw xcodebuild logs and signed entitlements private.
set -euo pipefail
# Written for the bash 3.2 in macOS: an empty array is expanded as ${a[@]+"${a[@]}"}.

start_dir="$(pwd)"
cd "$(dirname "$0")/../.."
root="$(pwd -P)"

build_number=""
platform="all"
upload=1
upload_only=0
local_only=0
update_profiles=0
push=0
expected_bundle_id="${OPENTODO_EXPECT_BUNDLE_ID:-}"

usage() { awk 'NR == 1 { next } /^# Signing:/ { exit } { sub(/^# ?/, ""); print }' "$0"; }
fail() { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }
# A path given relative to the folder the script was started in, made absolute.
absolute() { # <path>
    case "$1" in
        /*) printf '%s\n' "$1" ;;
        *) printf '%s\n' "$start_dir/$1" ;;
    esac
}
# Whether a file lies inside this repository.
inside_repository() { # <file>
    case "$(cd "$(dirname "$1")" && pwd -P)/" in
        "$root"/*) return 0 ;;
    esac
    return 1
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --build-number) [[ $# -ge 2 ]] || fail "--build-number needs a value"; build_number="$2"; shift 2 ;;
        --platform) [[ $# -ge 2 ]] || fail "--platform needs a value"; platform="$2"; shift 2 ;;
        --expect-bundle-id) [[ $# -ge 2 ]] || fail "--expect-bundle-id needs a value"; expected_bundle_id="$2"; shift 2 ;;
        --local-archives-only) local_only=1; upload=0; shift ;;
        --update-profiles) update_profiles=1; shift ;;
        --push) push=1; shift ;;
        --no-upload) upload=0; shift ;;
        --upload-only) upload_only=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) usage >&2; fail "unknown argument" ;;
    esac
done

case "$platform" in
    ios) platforms=(ios) ;;
    macos) platforms=(macos) ;;
    all) platforms=(ios macos) ;;
    *) fail "--platform must be ios, macos or all" ;;
esac
has_ios=0
[[ "$platform" == macos ]] || has_ios=1
[[ $push -eq 0 || $has_ios -eq 1 ]] || fail "--push is for the iPhone and iPad app: use --platform ios or all"
if [[ $update_profiles -eq 1 ]]; then
    [[ $local_only -eq 1 ]] || fail "--update-profiles requires --local-archives-only"
    [[ -n "$expected_bundle_id" ]] || fail "--update-profiles requires an expected bundle ID"
fi

if [[ $upload_only -eq 1 ]]; then
    [[ $local_only -eq 0 ]] || fail "--upload-only and --local-archives-only exclude each other"
    [[ $upload -eq 1 ]] || fail "--upload-only and --no-upload exclude each other"
    [[ -n "$build_number" ]] || fail "--upload-only needs the --build-number of the archives in build/release/"
fi
if [[ -z "$build_number" ]]; then
    stamp="$(date -u +%Y%m%d%H%M)"
    build_number="${stamp:0:8}.$((10#${stamp:8:4}))"
fi
[[ "$build_number" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] \
    || fail "build number must be one to three integers separated by dots, e.g. 42 or 20261208.905"

if [[ -n "$expected_bundle_id" ]]; then
    [[ "$expected_bundle_id" =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] \
        || fail "the expected bundle ID must be a reverse-DNS bundle ID, e.g. com.example.opentodo"
    [[ "$expected_bundle_id" != *.watchkitapp ]] \
        || fail "give the app's bundle ID as the expected one, without .watchkitapp"
fi

[[ "$(uname -s)" == "Darwin" ]] || fail "archiving needs a Mac with Xcode"
command -v xcodebuild >/dev/null 2>&1 || fail "xcodebuild not found"
[[ -f Config/Local.xcconfig ]] \
    || fail "Config/Local.xcconfig is missing: cp Config/Example.xcconfig Config/Local.xcconfig, then fill it in (docs/release.md)"

# App Store Connect API key: never printed, only its file's permissions are checked.
auth=()
if [[ $local_only -eq 1 ]]; then
    if [[ $update_profiles -eq 1 ]]; then
        echo "Local archives only. Checking Release CI before Xcode can update signing profiles."
    else
        echo "Local archive checks only. Using installed signing profiles."
    fi
else
    issuer_id="${OPENTODO_ASC_ISSUER_ID:-}"
    if [[ -n "${OPENTODO_ASC_ISSUER_ID_FILE:-}" ]]; then
        [[ -z "$issuer_id" ]] || fail "set OPENTODO_ASC_ISSUER_ID or OPENTODO_ASC_ISSUER_ID_FILE, not both"
        issuer_file="$(absolute "$OPENTODO_ASC_ISSUER_ID_FILE")"
        [[ -f "$issuer_file" ]] || fail "OPENTODO_ASC_ISSUER_ID_FILE is not a file"
        if inside_repository "$issuer_file"; then
            fail "keep the issuer ID file outside the repository"
        fi
        issuer_id="$(tr -d '[:space:]' <"$issuer_file")"
        [[ -n "$issuer_id" ]] || fail "the file in OPENTODO_ASC_ISSUER_ID_FILE is empty"
    fi
    if [[ -n "${OPENTODO_ASC_KEY_PATH:-}${OPENTODO_ASC_KEY_ID:-}$issuer_id" ]]; then
        [[ -n "${OPENTODO_ASC_KEY_PATH:-}" && -n "${OPENTODO_ASC_KEY_ID:-}" && -n "$issuer_id" ]] \
            || fail "set all three of OPENTODO_ASC_KEY_PATH, OPENTODO_ASC_KEY_ID, OPENTODO_ASC_ISSUER_ID (or OPENTODO_ASC_ISSUER_ID_FILE), or none"
        key_path="$(absolute "$OPENTODO_ASC_KEY_PATH")"
        [[ -f "$key_path" ]] || fail "OPENTODO_ASC_KEY_PATH is not a file"
        if inside_repository "$key_path"; then
            fail "keep the App Store Connect key outside the repository"
        fi
        # Group and others must have no access: -rw------- (mode 600) or stricter. ls, because
        # stat's options differ between macOS and Linux (the script's tests run on Linux).
        # shellcheck disable=SC2012
        key_permissions="$(ls -ld "$key_path" | cut -c 1-10)"
        if [[ "${key_permissions:4:6}" != "------" ]]; then
            warn "the API key file has permissions $key_permissions; restrict it with: chmod 600 \"$key_path\""
        fi
        [[ "$issuer_id" =~ ^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$ ]] \
            || warn "the issuer ID does not look like one (a UUID, shown above the Team Keys in App Store Connect)"
        auth=(-authenticationKeyPath "$key_path"
            -authenticationKeyID "$OPENTODO_ASC_KEY_ID"
            -authenticationKeyIssuerID "$issuer_id")
        echo "Signing in to App Store Connect with the API key from the environment (it needs role Admin)."
    else
        echo "Signing in to App Store Connect with the Apple ID in Xcode › Settings › Accounts."
    fi
    auth=(-allowProvisioningUpdates ${auth[@]+"${auth[@]}"})
fi

out="build/release/$build_number"
if [[ $upload_only -eq 1 ]]; then
    [[ -d "$out" ]] || fail "$out does not exist: --upload-only needs the build number of an earlier run"
    for p in "${platforms[@]}"; do
        [[ -d "$out/OpenTodo-$p.xcarchive" ]] \
            || fail "$out/OpenTodo-$p.xcarchive is missing; choose the platforms with --platform"
    done
    # A folder of its own for this attempt: the earlier run's logs and exports stay as they are.
    work="$out/upload-$(date -u +%Y%m%d%H%M%S)"
    [[ ! -e "$work" ]] || fail "$work already exists: try again in a second"
else
    [[ ! -e "$out" ]] \
        || fail "$out already exists: pick another build number (build numbers never repeat), or upload its archives with --upload-only"
    work="$out"
fi
revision=$(python3 scripts/release/release_gate.py --revision)
if [[ $update_profiles -eq 1 ]]; then
    [[ "$revision" =~ ^[0-9a-f]{40}$ ]] || fail "A clean checkout is required for provisioning"
fi
if [[ $upload_only -eq 1 ]]; then
    [[ -f "$out/revision" && "$(cat "$out/revision")" == "$revision" ]] \
        || fail "Archive revision missing or different from HEAD. Rebuild before uploading."
fi
derived_data="build/release/DerivedData"
project=(-project OpenTodo.xcodeproj -scheme OpenTodo)
if [[ $push -eq 1 ]]; then
    project+=(-xcconfig Config/DaylinePush.xcconfig)
fi

# The build settings of one configuration, kept in memory.
settings() { # <configuration> [platform]
    xcodebuild "${project[@]}" -configuration "$1" -destination "generic/platform=${2:-iOS}" \
        -showBuildSettings 2>/dev/null
}
# One value from settings() output; empty when the setting is missing or empty.
value() { # <settings> <name>
    printf '%s\n' "$1" | awk -v name="$2" \
        '!found && $1 == name && $2 == "=" { sub(/^[^=]*= ?/, ""); print; found = 1 }'
}

check_bundle_id() { # <target label> <resolved ID> <expected ID>
    if [[ "$2" == "$3" ]]; then
        echo "  $1 bundle ID matches the expected ID."
    else
        echo "  $1 bundle ID does not match the expected ID." >&2
        return 1
    fi
}

if [[ $upload_only -eq 0 ]]; then
    echo "Checking signing settings..."
    release_settings="$(settings Release)" || fail "Could not read release settings"
    [[ -n "$release_settings" ]] || fail "xcodebuild -showBuildSettings failed; run it by hand to see why"
    [[ -n "$(value "$release_settings" DEVELOPMENT_TEAM)" ]] \
        || fail "DEVELOPMENT_TEAM is empty: set it in Config/Local.xcconfig"
    prefix="$(value "$release_settings" BUNDLE_ID_PREFIX)"
    [[ -n "$prefix" && "$prefix" != com.example* ]] \
        || fail "BUNDLE_ID_PREFIX is the placeholder: set your own in Config/Local.xcconfig"
    app_id="$(value "$release_settings" PRODUCT_BUNDLE_IDENTIFIER_APP)"
    watch_id="$(value "$release_settings" PRODUCT_BUNDLE_IDENTIFIER_WATCH)"
    [[ -n "$app_id" && -n "$watch_id" ]] \
        || fail "could not resolve PRODUCT_BUNDLE_IDENTIFIER_APP and _WATCH (Config/Base.xcconfig)"
    if [[ -n "$expected_bundle_id" ]]; then
        matches=1
        for p in "${platforms[@]}"; do
            case "$p" in
                ios) check_bundle_id "iPhone app" "$app_id" "$expected_bundle_id" || matches=0 ;;
                macos) check_bundle_id "Mac app" "$app_id" "$expected_bundle_id" || matches=0 ;;
            esac
        done
        if [[ $has_ios -eq 1 ]]; then
            check_bundle_id "Watch app" "$watch_id" "$expected_bundle_id.watchkitapp" || matches=0
        fi
        [[ $matches -eq 1 ]] || fail "Check BUNDLE_ID_PREFIX in Config/Local.xcconfig. Nothing was archived."
    else
        echo "No expected bundle ID given (--expect-bundle-id or OPENTODO_EXPECT_BUNDLE_ID); comparison skipped."
    fi
    # Relay, APNs environment and entitlements file are on together or off together. The archive
    # is checked again (verify_archive.py); this saves archiving for nothing.
    if [[ $has_ios -eq 1 ]]; then
        push_relay="$(value "$release_settings" DAYLINE_PUSH_RELAY_URL)"
        push_environment="$(value "$release_settings" DAYLINE_PUSH_ENVIRONMENT)"
        app_entitlements_file="$(value "$release_settings" OPENTODO_APP_ENTITLEMENTS_FILE)"
        if [[ $push -eq 1 ]]; then
            [[ "$push_relay" == "https://push.dayline-todo.app" ]] \
                || fail "DAYLINE_PUSH_RELAY_URL is not Dayline's relay (Config/DaylinePush.xcconfig). Nothing was archived."
            [[ "$push_environment" == production ]] \
                || fail "DAYLINE_PUSH_ENVIRONMENT must be production in Release (Config/DaylinePush.xcconfig). Nothing was archived."
            [[ "$app_entitlements_file" == App/OpenTodo-iOS-Push.entitlements ]] \
                || fail "The app would not be signed with App/OpenTodo-iOS-Push.entitlements; does Config/Local.xcconfig set OPENTODO_APP_ENTITLEMENTS? Nothing was archived."
            echo "  Push is on for the iPhone and iPad app."
        else
            [[ -z "$push_relay$push_environment" && "$app_entitlements_file" != App/OpenTodo-iOS-Push.entitlements ]] \
                || fail "Push is on in the build settings, for example in Config/Local.xcconfig. Give --push or turn it off. Nothing was archived."
        fi
        unset push_relay push_environment app_entitlements_file
    fi
    if [[ $update_profiles -eq 1 ]]; then
        for p in "${platforms[@]}"; do
            resolved="$release_settings"
            if [[ "$p" == macos ]]; then
                resolved="$(settings Release macOS)" || fail "Could not read Mac signing settings"
            fi
            [[ "$(value "$resolved" DEVELOPMENT_TEAM)" == "$(value "$release_settings" DEVELOPMENT_TEAM)" ]] \
                || fail "Signing teams differ between platforms"
            check_bundle_id "$p app" "$(value "$resolved" PRODUCT_BUNDLE_IDENTIFIER)" "$expected_bundle_id"
            check_bundle_id "$p widgets" "$(value "$resolved" PRODUCT_BUNDLE_IDENTIFIER_WIDGETS)" "$expected_bundle_id.widgets"
            check_bundle_id "$p share" "$(value "$resolved" PRODUCT_BUNDLE_IDENTIFIER_SHARE)" "$expected_bundle_id.share"
            if [[ "$p" == ios ]]; then
                check_bundle_id "Watch widgets" "$(value "$resolved" PRODUCT_BUNDLE_IDENTIFIER_WATCH_COMPLICATION)" \
                    "$expected_bundle_id.watchkitapp.widgets"
            fi
        done
        unset resolved
        python3 scripts/release/release_gate.py --expect-revision "$revision" \
            || fail "Release CI must pass before updating signing profiles"
        auth=(-allowProvisioningUpdates)
    fi
    unset release_settings prefix app_id watch_id
else
    echo "Upload only: checking, exporting and uploading the archives in $out; nothing is archived."
fi
# The Debug server's host must not end up anywhere in a release build (verify_archive.py).
debug_settings="$(settings Debug)" || fail "Could not read Debug settings"
OPENTODO_RELEASE_FORBIDDEN_TEXT="$(value "$debug_settings" OPENTODO_SERVER_URL)"
unset debug_settings
export OPENTODO_RELEASE_FORBIDDEN_TEXT

mkdir -m 700 -p "$work"

export_options="scripts/release/ExportOptions.plist"
# The same options, but into a folder instead of App Store Connect.
local_export_options="$work/ExportOptions.plist"
if [[ $upload -eq 0 || $push -eq 1 ]]; then
    cp scripts/release/ExportOptions.plist "$local_export_options"
    plutil -replace destination -string export "$local_export_options"
fi
if [[ $upload -eq 0 ]]; then
    export_options="$local_export_options"
fi
# The method of the export options actually used. verify_archive.py needs it: an App Store
# Connect export signs the app again with a distribution profile, so a Mac archive signed for
# development without a profile need not hold an application identifier yet (S10).
export_method="$(python3 -c 'import plistlib, sys
with open(sys.argv[1], "rb") as file:
    print(plistlib.load(file).get("method", ""))' "$export_options")" \
    || fail "could not read the export method from the export options"

# Keeps raw xcodebuild output in a local log and reports its path on failure.
run_logged() { # <log> <xcodebuild arguments...>
    local log="$1"
    shift
    if xcodebuild "$@" >"$log" 2>&1; then
        return 0
    fi
    echo "xcodebuild failed. Inspect the private log at $log." >&2
    return 1
}

# The signed entitlements of a bundle as an XML plist.
entitlements() { # <bundle> <output plist>
    codesign -d --entitlements - --xml "$1" >"$2" 2>/dev/null \
        || fail "could not read the entitlements of $1"
}

# Checks the app in an exported iOS package made with push on: signature, profile, relay and
# environment must all be the production ones. Only the export decides that, not the archive.
check_push_export() { # <export folder>
    local ipa="" file app checks="$work/ios-push"
    for file in "$1"/*.ipa; do
        [[ -f "$file" ]] || continue
        [[ -z "$ipa" ]] || fail "[ios] more than one package in $1"
        ipa="$file"
    done
    [[ -n "$ipa" ]] || fail "[ios] no package in $1"
    mkdir -m 700 "$checks"
    unzip -q "$ipa" -d "$checks/package" || fail "[ios] could not unpack the exported package"
    app="$checks/package/Payload/Dayline.app"
    [[ -d "$app" ]] || fail "[ios] no Dayline.app in the exported package"
    entitlements "$app" "$checks/entitlements.plist"
    security cms -D -i "$app/embedded.mobileprovision" >"$checks/profile.plist" 2>/dev/null \
        || fail "[ios] could not read the provisioning profile of the exported app"
    local args=(--signed-ios-app "$app" --app-entitlements "$checks/entitlements.plist"
        --profile "$checks/profile.plist" --push-environment production)
    if [[ -n "$expected_bundle_id" ]]; then
        args+=(--expect-bundle-id "$expected_bundle_id")
    fi
    python3 scripts/release/verify_archive.py "${args[@]}" | tee "$work/ios-push-checks.txt" \
        || fail "[ios] the exported app failed its push checks; nothing was uploaded"
}

# Every platform is archived and checked before anything is exported or uploaded, so a
# failed check on one platform never leaves the other one uploaded.
for p in "${platforms[@]}"; do
    case "$p" in
        ios) destination="generic/platform=iOS" ;;
        macos) destination="generic/platform=macOS" ;;
    esac
    archive="$out/OpenTodo-$p.xcarchive"

    if [[ $upload_only -eq 0 ]]; then
        if [[ $update_profiles -eq 1 ]]; then
            [[ "$(python3 scripts/release/release_gate.py --revision)" == "$revision" ]] \
                || fail "Checkout changed before provisioning"
        fi
        echo "[$p] Archiving build $build_number..."
        run_logged "$work/$p-archive.log" archive "${project[@]}" -configuration Release \
            -destination "$destination" -archivePath "$archive" -derivedDataPath "$derived_data" \
            ${auth[@]+"${auth[@]}"} CURRENT_PROJECT_VERSION="$build_number"
        echo "[$p] Archive: $archive"
    fi

    echo "[$p] Checking the archive..."
    app="$archive/Products/Applications/Dayline.app"
    python3 scripts/release/check_sqlcipher.py "$app" "$p" || fail "[$p] the app failed its SQLCipher checks"
    verify_args=(--archive "$archive" --platform "$p" --build-number "$build_number")
    verify_args+=(--export-method "$export_method")
    if [[ $upload -eq 1 ]]; then
        verify_args+=(--for-upload)
    fi
    if [[ -n "$expected_bundle_id" ]]; then
        verify_args+=(--expect-bundle-id "$expected_bundle_id")
    fi
    entitlements "$app" "$work/$p-app.entitlements.plist"
    verify_args+=(--app-entitlements "$work/$p-app.entitlements.plist")
    if [[ "$p" == ios ]]; then
        if [[ $push -eq 1 ]]; then
            verify_args+=(--push)
        fi
        entitlements "$app/Watch/OpenTodoWatch.app" "$work/$p-watch.entitlements.plist"
        verify_args+=(--watch-entitlements "$work/$p-watch.entitlements.plist")
        plugins="$app/PlugIns"
        # The Watch complication (WP-51); verify_archive.py reports it when it is missing.
        complication="$app/Watch/OpenTodoWatch.app/PlugIns/OpenTodoWatchComplication.appex"
        if [[ -d "$complication" ]]; then
            entitlements "$complication" "$work/$p-complication.entitlements.plist"
            verify_args+=(--complication-entitlements "$work/$p-complication.entitlements.plist")
        fi
    else
        plugins="$app/Contents/PlugIns"
    fi
    # The widget and Share extensions (WP-51); verify_archive.py reports one that is missing.
    if [[ -d "$plugins/OpenTodoWidgets.appex" ]]; then
        entitlements "$plugins/OpenTodoWidgets.appex" "$work/$p-widgets.entitlements.plist"
        verify_args+=(--widgets-entitlements "$work/$p-widgets.entitlements.plist")
    fi
    if [[ -d "$plugins/OpenTodoShare.appex" ]]; then
        entitlements "$plugins/OpenTodoShare.appex" "$work/$p-share.entitlements.plist"
        verify_args+=(--share-entitlements "$work/$p-share.entitlements.plist")
    fi
    python3 scripts/release/verify_archive.py "${verify_args[@]}" | tee "$work/$p-checks.txt" \
        || fail "[$p] the archive failed its checks; nothing was uploaded"
done

# Record provenance only after all archives pass. A local rehearsal can run offline.
[[ "$(python3 scripts/release/release_gate.py --revision)" == "$revision" ]] \
    || fail "Checkout changed during archiving"
if [[ $upload_only -eq 0 ]]; then
    printf '%s\n' "$revision" > "$out/revision"
fi
if [[ $upload -eq 1 ]]; then
    python3 scripts/release/release_gate.py || fail "Release CI must pass before upload"
fi

if [[ $local_only -eq 1 ]]; then
    echo "Local archives checked in $out. Distribution signing remains unverified. No export or upload."
    exit 0
fi

# An upload leaves no package to look at. So the iOS package is first exported from the same archive
# with the same options into a folder and checked, before any platform is uploaded.
if [[ $push -eq 1 && $upload -eq 1 ]]; then
    echo "[ios] Exporting once without upload to check push signing..."
    run_logged "$work/ios-push-export.log" -exportArchive -archivePath "$out/OpenTodo-ios.xcarchive" \
        -exportOptionsPlist "$local_export_options" -exportPath "$work/push-check-ios" \
        ${auth[@]+"${auth[@]}"} || fail "[ios] the export for the push check failed; nothing was uploaded"
    check_push_export "$work/push-check-ios"
fi

declare -a results=()
for p in "${platforms[@]}"; do
    archive="$out/OpenTodo-$p.xcarchive"
    if [[ $upload -eq 1 ]]; then
        echo "[$p] Uploading to App Store Connect..."
    else
        echo "[$p] Exporting..."
    fi
    if ! run_logged "$work/$p-export.log" -exportArchive -archivePath "$archive" \
        -exportOptionsPlist "$export_options" -exportPath "$work/export-$p" \
        ${auth[@]+"${auth[@]}"}; then
        if [[ -n "${results[*]+set}" ]]; then
            printf '%s\n' "${results[@]}" >&2
        fi
        retry_check=""
        if [[ -n "$expected_bundle_id" ]]; then
            echo "Set OPENTODO_EXPECT_BUNDLE_ID to the expected bundle ID before retrying." >&2
            retry_check=' --expect-bundle-id "$OPENTODO_EXPECT_BUNDLE_ID"'
        fi
        if [[ $push -eq 1 && "$p" == ios ]]; then
            retry_check="$retry_check --push"
        fi
        fail "[$p] export failed. To try again without archiving: scripts/release/archive.sh --upload-only --build-number $build_number --platform $p$retry_check"
    fi
    if [[ $upload -eq 1 ]]; then
        results+=("$p: build $build_number uploaded; it appears in App Store Connect › TestFlight after processing.")
    else
        if [[ $push -eq 1 && "$p" == ios ]]; then
            check_push_export "$work/export-ios"
        fi
        results+=("$p: build $build_number exported to $work/export-$p (not uploaded).")
    fi
done

echo
echo "Done. Output: $root/$work"
printf '%s\n' "${results[@]}"
