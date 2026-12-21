#!/bin/bash
# Direct Mac distribution. See docs/direct-mac.md. Keep credentials outside the checkout.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
[[ $# == 3 ]] || { echo "Usage: $0 archive|export|package OUTPUT_DIRECTORY BUILD" >&2; exit 2; }
mkdir -p "$2"
out="$(cd "$2" && pwd -P)"
build="$3"
[[ "$build" =~ ^[0-9]+[.][0-9]+$ ]]
version=$(python3 -B -c 'from scripts.release.changelog import marketing_version, Path; print(marketing_version(Path.cwd()))')
archive="$out/Dayline.xcarchive"
app="$out/export/Dayline.app"
team="${OPENTODO_TEAM_ID:?Set the developer team ID}"
bundle="${OPENTODO_BUNDLE_ID:?Set the app bundle identifier}"
[[ "$team" =~ ^[A-Z0-9]{10}$ && "$bundle" != com.example.* ]]

verify() {
    local product="$1" plugins="$1/Contents/PlugIns" part
    [[ $(plutil -extract CFBundleShortVersionString raw "$product/Contents/Info.plist") == "$version" ]]
    [[ $(plutil -extract CFBundleVersion raw "$product/Contents/Info.plist") == "$build" ]]
    [[ $(plutil -extract CFBundleIdentifier raw "$product/Contents/Info.plist") == "$bundle" ]]
    # Refuse a Store archive even when the version and bundle ID match.
    LC_ALL=C grep -aFq 'https://github.com/OpenTodoApp/dayline-todo/releases' "$product/Contents/MacOS/Dayline"
    codesign --verify --deep --strict --all-architectures "$product"
    for part in "$product" "$plugins/OpenTodoWidgets.appex" "$plugins/OpenTodoShare.appex"; do
        local binary
        binary=$(plutil -extract CFBundleExecutable raw "$part/Contents/Info.plist")
        local archs
        archs=$(lipo -archs "$part/Contents/MacOS/$binary")
        [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]
        codesign -d --entitlements - --xml "$part" > "$out/$(basename "$part").plist" 2>/dev/null
        if [[ "$product" == "$app" ]]; then
            local details
            details=$(codesign -dv --verbose=4 "$part" 2>&1)
            grep -q '^Authority=Developer ID Application:' <<<"$details"
            grep -q "^TeamIdentifier=$team$" <<<"$details"
            grep -q '^Timestamp=' <<<"$details"
            grep -q '(runtime)' <<<"$details"
            [[ $(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$out/$(basename "$part").plist") == true ]]
        fi
    done
    python3 scripts/release/verify_archive.py --archive "$archive" --platform macos \
        --build-number "$build" --export-method developer-id --expect-bundle-id "$bundle" \
        --app-entitlements "$out/Dayline.app.plist" --widgets-entitlements "$out/OpenTodoWidgets.appex.plist" \
        --share-entitlements "$out/OpenTodoShare.appex.plist"
}
if [[ "$1" == archive ]]; then
    [[ ! -e "$archive" ]]
    xcodebuild archive -project OpenTodo.xcodeproj -scheme OpenTodo -configuration Release \
        -destination 'generic/platform=macOS' -archivePath "$archive" -derivedDataPath "$out/dd" \
        -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates -jobs 6 \
        DEVELOPMENT_TEAM="$team" BUNDLE_ID_PREFIX="$bundle" CURRENT_PROJECT_VERSION="$build" \
        'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DAYLINE_DIRECT'
    verify "$archive/Products/Applications/Dayline.app"
    exit
fi
if [[ "$1" == export ]]; then
    verify "$archive/Products/Applications/Dayline.app"
    [[ ! -e "$app" ]]
    python3 - "$out/DeveloperID.plist" "$team" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'wb') as f:
    plistlib.dump(dict(method='developer-id', destination='export', signingStyle='automatic',
                       teamID=sys.argv[2], manageAppVersionAndBuildNumber=False), f)
PY
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/export" \
        -exportOptionsPlist "$out/DeveloperID.plist" -allowProvisioningUpdates
    verify "$app"
    exit
fi
[[ "$1" == package ]] || exit 2
issuer=$(cat "${OPENTODO_ASC_ISSUER_ID_FILE:?}")
key="${OPENTODO_ASC_KEY_PATH:?}"
keyID="${OPENTODO_ASC_KEY_ID:?}"
verify "$app"
name="Dayline-$version-macOS-universal.dmg"
stage="$out/image"
notarize() {
    local file="$1" report="$2"
    xcrun notarytool submit "$file" --key "$key" --key-id "$keyID" --issuer "$issuer" \
        --wait --timeout 30m --output-format json > "$report"
    [[ $(plutil -extract status raw "$report") == Accepted ]]
}
mkdir "$stage"
ditto "$app" "$stage/Dayline.app"
ln -s /Applications "$stage/Applications"
install -m 644 LICENSE "$stage/License.txt"
chmod -R a+rX "$stage/Dayline.app"
chmod 755 "$stage"
codesign --verify --deep --strict --all-architectures "$stage/Dayline.app"
ditto -c -k --keepParent "$stage/Dayline.app" "$out/Dayline.zip"
notarize "$out/Dayline.zip" "$out/notary-app.json"
xcrun stapler staple "$stage/Dayline.app"
xcrun stapler validate "$stage/Dayline.app"
syspolicy_check distribution "$stage/Dayline.app"
hdiutil create -fs HFS+ -format UDZO -volname "Dayline $version" -srcfolder "$stage" "$out/$name"
if [[ -n "${OPENTODO_DMG_IDENTITY:-}" ]]; then
    codesign --timestamp --sign "$OPENTODO_DMG_IDENTITY" "$out/$name"
    codesign --verify --strict "$out/$name"
    details=$(codesign -dv --verbose=4 "$out/$name" 2>&1)
    grep -q '^Authority=Developer ID Application:' <<<"$details"
    grep -q "^TeamIdentifier=$team$" <<<"$details"
fi
notarize "$out/$name" "$out/notary-result.json"
xcrun stapler staple "$out/$name"
xcrun stapler validate "$out/$name"
hdiutil verify "$out/$name"
(cd "$out" && shasum -a 256 "$name" > "$name.sha256")
