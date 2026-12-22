#!/usr/bin/env bash
# Runs swift-format lint over all Swift sources with the committed .swift-format config.
#
# swift-format reports two kinds of findings:
#   - Rule findings ([NeverForceUnwrap], [Spacing], [TrailingWhitespace], ...). These are
#     configurable in .swift-format and always fail the check.
#   - Line-layout findings from its pretty printer: [Indentation], [AddLines], [RemoveLine],
#     [LineLength], [TrailingComma]. These cannot be switched off in the config, and the existing
#     code uses Xcode-style aligned continuation lines that the pretty printer would re-wrap.
#     They are listed but do not fail the check, unless LINT_LAYOUT=strict.
#
# It also fails on a UI test that launches the app without the shared launch helper
# (Tests/OpenTodoUITests/AppLaunch.swift), which always passes --fixtures (issue #139), and
# on merge conflict markers left in any tracked file (one reached docs/ on main once), on
# a workflow job that runs on a self-hosted runner without the fork guard (issue #260), on
# a UI test class outside a top-level `#if os(iOS)` or `#if os(macOS)` block (issue #224), and
# on `accentColor` in the app's and the Watch's code (issue #319), and on an App Intent text that
# contains "Apple", which App Store Connect refuses after the upload (ITMS-90626; intent_texts.py).
# It also fails on a String Catalog that misses a shipped language, breaks a placeholder or
# plural form, or holds a language that is not complete yet (localization_coverage.py).
#
# Usage: scripts/ci/lint.sh            (from anywhere; needs `swift format`, Swift 6 toolchains ship it)
#        LINT_LAYOUT=strict scripts/ci/lint.sh
# Fix locally: swift format format --in-place --recursive <paths>   (review the diff before committing)
set -euo pipefail

cd "$(dirname "$0")/../.."

paths=(App Watch Extensions Tests Packages/OpenTodoKit/Sources Packages/OpenTodoKit/Tests)
layout_categories='Indentation|AddLines|RemoveLine|LineLength|TrailingComma'

# UI tests launch the app only through the shared helper, which always passes --fixtures
# (issue #139): since WP-24 the app is live by default, and a launch without it would show the
# sign-in flow or the account stored on the machine that runs the tests. So outside the helper's
# file no XCTest source may create the app with `XCUIApplication()` or call `.launch()`.
launch_helper='Tests/OpenTodoUITests/AppLaunch.swift'
launch_findings=""
while IFS= read -r file; do
    [[ "$file" == "$launch_helper" ]] && continue
    # Code only: lines that are comments are skipped.
    found="$(grep -nE 'XCUIApplication\([[:space:]]*\)|\.launch\([[:space:]]*\)' "$file" | grep -vE '^[0-9]+:[[:space:]]*//' || true)"
    [[ -n "$found" ]] && launch_findings+="$(printf '%s\n' "$found" | sed "s|^|$file:|")"$'\n'
done < <(grep -rlE --include='*.swift' '^import XCTest' "${paths[@]}" || true)

# Self-hosted runners (#260): a job that runs on the owner's Mac must not run code from a fork.
# Every such job in .github/workflows needs the same-repository condition in its `if:`, and no
# workflow there may use pull_request_target (it runs with secrets and a write token, even for
# forks). Line-based: a job starts at a two-space key under `jobs:`, and only its lines before
# `steps:` count (runs-on, labels, matrix, the job's if:); comment lines are ignored.
fork_guard='github.event.pull_request.head.repo.full_name == github.repository'
runner_findings=""
for workflow in .github/workflows/*.yml .github/workflows/*.yaml; do
    [[ -f "$workflow" ]] || continue
    found="$(awk -v guard="$fork_guard" -v file="$workflow" '
        function finish() {
            if (job != "" && selfhosted && !guarded)
                print file ":" jobline ": job " job " runs on a self-hosted runner without `" guard "` in its if:"
        }
        /^[[:space:]]*#/ { next }
        /pull_request_target/ { print file ":" NR ": pull_request_target is not allowed (it gives fork code secrets)" }
        /^jobs:/ { injobs = 1; next }
        injobs && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ {
            finish(); job = $1; sub(/:$/, "", job); jobline = NR; header = 1; selfhosted = 0; guarded = 0; next
        }
        injobs && /^[^[:space:]]/ { finish(); injobs = 0; job = "" }
        job != "" && /^    steps:/ { header = 0 }
        job != "" && header && /self-hosted/ { selfhosted = 1 }
        job != "" && header && index($0, guard) { guarded = 1 }
        END { finish() }
    ' "$workflow")"
    [[ -n "$found" ]] && runner_findings+="$found"$'\n'
done
if [[ -n "$runner_findings" ]]; then
    echo "Workflows that could run fork code on a self-hosted runner ($(printf '%s' "$runner_findings" | grep -c .)):"
    printf '%s' "$runner_findings"
    echo "See docs/workflow.md, \"Pull requests from forks\"."
fi

# The OpenTodoUITests target builds for iPhone and Mac (issue #224): every XCTestCase class in it
# sits inside a top-level `#if os(iOS)` or `#if os(macOS)` block, so the Mac bundle holds only
# Mac classes and a plain `xcodebuild test` on macOS never runs an iPhone test. Line-based: the
# last top-level `#if` before the class line must name one platform, with no `#endif` between.
ui_platform_findings=""
while IFS= read -r file; do
    found="$(awk -v file="$file" '
        /^#if / { cond = $0; open = 1; next }
        /^#(else|elseif)/ { cond = $0; next }
        /^#endif/ { open = 0; next }
        /^(@[A-Za-z]+ )*(final )?class [A-Za-z0-9_]+: XCTestCase/ {
            if (!open || (cond != "#if os(iOS)" && cond != "#if os(macOS)"))
                print file ":" NR ": " $0
        }
    ' "$file")"
    [[ -n "$found" ]] && ui_platform_findings+="$found"$'\n'
done < <(find Tests/OpenTodoUITests -name '*.swift' | sort)
if [[ -n "$ui_platform_findings" ]]; then
    echo "UI test classes without a platform guard ($(printf '%s' "$ui_platform_findings" | grep -c .)):"
    printf '%s' "$ui_platform_findings"
    echo "Put each in a top-level #if os(iOS) (iPhone) or #if os(macOS) (Mac) block. See docs/workflow.md, \"UI tests\"."
fi

# The accent (issues #296, #319): `Color.accentColor` and `.accentColor` are the asset catalog's
# AccentColor, not the accent the user chose, so the system blue came back through them. The app
# and the Watch use the chosen accent (`accentColorChoice`, `.appAccent()`, `.tint`). Code only:
# a whole word `accentColor` (not `accentColorChoice`), comment lines skipped.
accent_findings=""
while IFS= read -r file; do
    found="$(grep -nw 'accentColor' "$file" | grep -vE '^[0-9]+:[[:space:]]*//' || true)"
    [[ -n "$found" ]] && accent_findings+="$(printf '%s\n' "$found" | sed "s|^|$file:|")"$'\n'
done < <(grep -rlw --include='*.swift' 'accentColor' App Watch || true)
if [[ -n "$accent_findings" ]]; then
    echo "accentColor in App/ or Watch/ ($(printf '%s' "$accent_findings" | grep -c .)):"
    printf '%s' "$accent_findings"
    echo "Use the chosen accent: accentColorChoice.dynamicColor where a Color is needed, .tint where a shape style is enough (issue #296)."
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        printf '%s' "$accent_findings" | sed -E 's/^([^:]+):([0-9]+):.*$/::error file=\1,line=\2::accentColor is the asset catalog colour, not the chosen accent (issue #319)/'
    fi
fi

# App Intent texts with "Apple": App Store Connect refuses the build after the upload
# (ITMS-90626, TestFlight build 20261218.350), so they fail here (scripts/ci/intent_texts.py).
intent_status=0
python3 scripts/ci/intent_texts.py || intent_status=$?

# String Catalogs: every shipped language complete, placeholders and plural forms intact, no
# language that is only partly translated (scripts/ci/localization_coverage.py, issue #80).
localization_status=0
python3 scripts/ci/localization_coverage.py || localization_status=$?

# Shared components migrated to the design-system grid. Zero is deliberate adjacency,
# and hit targets or pixel corrections are metrics, not stack spacing or content insets.
design_components='Packages/OpenTodoKit/Sources/OpenTodoDesignSystem/Components'
spacing_findings="$(grep -nE '(spacing:[[:space:]]*|\.padding\(([.][[:alnum:]]+,[[:space:]]*)?)[1-9][0-9]*[[:space:]]*[,)]' \
    "$design_components"/{EmptyState,ErrorBanner,ListHeading,OnboardingView,StatusBannerSurface,SyncStatusBadge}.swift \
    App/Shared/When/ChoiceTileLabel.swift App/iOS/PhoneTabs.swift | grep -vE ':[0-9]+:[[:space:]]*//' || true)"
if [[ -n "$spacing_findings" ]]; then
    echo "Use a design-system Spacing token for these component gaps or insets:"
    printf '%s\n' "$spacing_findings"
fi

# Merge conflict markers left in a tracked file: a whole line that starts with seven `<`,
# `>` or `=` (the `=` line alone, as git writes it).
# `safe.directory`: in the Linux CI container the checkout belongs to another user, and
# without it git calls the workspace "not a git repository" (as for the package lock step
# in ci.yml). git grep exits with 1 when nothing matches; any other failure stops the
# script, so the check can never be skipped without notice.
conflict_status=0
conflict_findings="$(git -c safe.directory="$PWD" grep -nE '^(<{7} |>{7} |={7}$)' -- .)" || conflict_status=$?
if [[ "$conflict_status" -gt 1 ]]; then
    echo "The check for merge conflict markers could not run: git grep failed with status $conflict_status." >&2
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        echo "::error::scripts/ci/lint.sh: git grep failed with status $conflict_status, merge conflict markers were not checked"
    fi
    exit 2
fi
if [[ -n "$conflict_findings" ]]; then
    echo "Merge conflict markers ($(printf '%s\n' "$conflict_findings" | grep -c .)):"
    printf '%s\n' "$conflict_findings"
fi

if [[ -n "$launch_findings" ]]; then
    echo "UI test launches that bypass the shared launch helper ($(printf '%s' "$launch_findings" | grep -c .)):"
    printf '%s' "$launch_findings"
    cat <<'EOF'
Launch the app with XCUIApplication.launchWithFixtures(defaults:flags:resetsNavigation:keepsTransientUI:)
(Tests/OpenTodoUITests/AppLaunch.swift), or XCUIApplication.launchMac(...) on the Mac. Both always
pass --fixtures, so a UI test never runs against a live account (issue #139). Move extra
arguments into the helper's parameters: `-key value` pairs into `defaults:`, bare flags such as
`--sign-in-scenario=<name>` into `flags:`; a relaunch that must keep the Quick Add draft passes
`resetsNavigation: false`. See docs/workflow.md, "UI tests".
EOF
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        printf '%s' "$launch_findings" | sed -E 's/^([^:]+):([0-9]+):.*$/::error file=\1,line=\2::Launch the app with XCUIApplication.launchWithFixtures (Tests\/OpenTodoUITests\/AppLaunch.swift), which always passes --fixtures (issue #139)/'
    fi
fi

output="$(mktemp)"
trap 'rm -f "$output"' EXIT

status=0
swift format lint --strict --recursive --parallel "${paths[@]}" >"$output" 2>&1 || status=$?

# Diagnostics look like: path:line:column: error: [Category] message
diagnostic_pattern='^[^:]+:[0-9]+:[0-9]+: (error|warning): '
layout="$(grep -E "${diagnostic_pattern}\[(${layout_categories})\]" "$output" || true)"
blocking="$(grep -E "${diagnostic_pattern}" "$output" | grep -vE "\[(${layout_categories})\]" || true)"
other="$(grep -vE "${diagnostic_pattern}" "$output" || true)"

count() { if [[ -z "$1" ]]; then echo 0; else printf '%s\n' "$1" | wc -l | tr -d ' '; fi; }

if [[ -n "$layout" ]]; then
    echo "::group::Line-layout findings ($(count "$layout"), advisory)"
    printf '%s\n' "$layout"
    echo "::endgroup::"
fi

if [[ -n "$blocking" ]]; then
    echo "Rule findings ($(count "$blocking")):"
    printf '%s\n' "$blocking"
    if [[ "${GITHUB_ACTIONS:-}" == "true" ]]; then
        printf '%s\n' "$blocking" | sed -E 's/^([^:]+):([0-9]+):([0-9]+): (error|warning): (.*)$/::error file=\1,line=\2,col=\3::\5/'
    fi
fi

if [[ -n "$other" ]]; then
    echo "Other swift-format output:"
    printf '%s\n' "$other"
fi

# swift-format failed without printing a finding (bad config, unreadable file): fail.
if [[ $status -ne 0 && -z "$blocking" && -z "$layout" ]]; then
    echo "swift-format exited with status $status." >&2
    exit "$status"
fi

if [[ -n "$blocking" || -n "$launch_findings" || -n "$conflict_findings" || -n "$runner_findings" || -n "$ui_platform_findings" \
    || -n "$accent_findings" || -n "$spacing_findings" || $intent_status -ne 0 || $localization_status -ne 0 ]]; then
    exit 1
fi
if [[ -n "$layout" && "${LINT_LAYOUT:-advisory}" == "strict" ]]; then
    echo "LINT_LAYOUT=strict: line-layout findings fail the check." >&2
    exit 1
fi

echo "swift-format: $(count "$blocking") rule findings, $(count "$layout") advisory line-layout findings."
