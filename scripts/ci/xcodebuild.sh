#!/usr/bin/env bash
# Runs xcodebuild with the given arguments against OpenTodo.xcodeproj and shortens the log
# with xcbeautify when it is installed (GitHub's macOS images ship it). Exit status is
# xcodebuild's.
#
# Usage: scripts/ci/xcodebuild.sh build -scheme OpenTodo -destination 'generic/platform=macOS'
set -euo pipefail

cd "$(dirname "$0")/../.."

# Ephemeral CI builds have no editor consuming Xcode's symbol index. Keep
# archive and local behaviour intact, and always honour an explicit override.
if [[ ${GITHUB_ACTIONS:-} == true && ( ${1:-} == build || ${1:-} == build-for-testing ) ]]; then
    case " $* " in
        *" COMPILER_INDEX_STORE_ENABLE="*) ;;
        *) set -- "$@" COMPILER_INDEX_STORE_ENABLE=NO ;;
    esac

    # Only a plan written by this job's build can replace project discovery.
    if [[ $1 == build-for-testing && ${GITHUB_JOB:-} =~ ^(iphone|ipad|ax5)$ && -d ${RESULTS:-} ]]; then
        touch "$RESULTS/ui-build-start"
    fi

    # On a named iPhone simulator ONLY_ACTIVE_ARCH still builds the embedded
    # Watch app for Intel and arm64. Keep general builds and overrides intact.
    if [[ $1 == build-for-testing && $(uname -m) == arm64 ]]; then
        destinations=0
        native=false
        previous=
        for argument in "$@"; do
            case "$argument" in
                -arch|ARCHS=*) native=false; break ;;
                -destination) destinations=$((destinations + 1)) ;;
                "platform=iOS Simulator,id="*)
                    if [[ $previous == -destination && $argument != *,arch=* ]]; then native=true; fi ;;
            esac
            previous=$argument
        done
        if [[ $destinations == 1 && $native == true ]]; then set -- "$@" ARCHS=arm64; fi
    fi
fi

if command -v xcbeautify >/dev/null 2>&1; then
    renderer="terminal"
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        renderer="github-actions"
    fi
    xcodebuild -project OpenTodo.xcodeproj "$@" 2>&1 | xcbeautify --renderer "$renderer"
else
    xcodebuild -project OpenTodo.xcodeproj "$@"
fi
