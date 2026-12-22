#!/usr/bin/env bash
# A host-based XCTest run can find SQLCipher in Xcode's build folder even when
# the standalone app cannot launch. Check the actual bundle before UI tests and export.
set -euo pipefail

contents="${1:?expected a macOS Dayline.app}/Contents"
binary="$contents/MacOS/Dayline"
library="$contents/Frameworks/SQLCipher.framework/Versions/A/SQLCipher"
if [[ ! -f "$library" ]]; then
    echo "Dayline.app is missing the embedded SQLCipher framework." >&2
    exit 1
fi

architectures="$(lipo -archs "$binary")"
[[ -n "$architectures" ]] || exit 1
for arch in $architectures; do
    lipo "$library" -verify_arch "$arch"
    if ! otool -arch "$arch" -l "$binary" | awk '
        $1 == "cmd" { rpath = ($2 == "LC_RPATH") }
        rpath && $1 == "path" && $2 == "@executable_path/../Frameworks" { found = 1 }
        END { exit !found }
    '; then
        echo "Dayline ($arch) lacks the macOS runpath @executable_path/../Frameworks for SQLCipher." >&2
        exit 1
    fi
done
