# How we work on Dayline

[Pick an issue](https://github.com/OpenTodoApp/dayline-todo/issues?q=is%3Aissue+is%3Aopen+label%3Aready) · [Plan for version 1](v1-plan.md) · [Public roadmap](roadmap.md) · [Contributing](../CONTRIBUTING.md)

Development happens in [OpenTodoApp/dayline-todo](https://github.com/OpenTodoApp/dayline-todo). Start from the current `main`. Use a fork if you cannot push a branch. Keep each pull request small enough for someone else to reproduce the problem and verify the fix.

## From a report to a merged fix

1. **Triage.** Search open and closed issues. Link duplicates and record the affected platform, expected behaviour and a short reproduction with fictional data. Use the [private reporting channel](../SECURITY.md) for security concerns. Keep tester identities, private screenshots and raw logs out of GitHub.
2. **Choose a task.** A maintainer applies `ready` when scope and acceptance criteria are clear. A priority label sets the order of work. It never grants permission to run a workflow or to merge. Check for an existing branch or draft first.
3. **Claim it.** Name the issue, files you expect to touch and the test you will add. Once claimed, replace `ready` with `in progress`. If work stops, record what remains and return the issue to the queue when someone else can pick it up.
4. **Open a draft.** Link the issue, describe the behaviour before and after the change, and include the changelog line required by [Contributing](../CONTRIBUTING.md). Use `Refs` for partial work. A closing keyword is appropriate only when the change meets every acceptance criterion.
5. **Request review.** Review the diff, update English and German strings together, and include relevant test results. For visual changes, compare light, dark and large-text examples. Explain any changed reference images. Keep a separate commit for intentional image updates.
6. **Finish.** A maintainer checks the final revision and merges after required checks pass. The scheduled [manager](agents/manager.md) can do this within its [policy](agents/policy.md). Remove `in progress`. Leave `needs device` open with the remaining steps until someone records the hardware result.

## Working in parallel

Use the [Dayline Roadmap project](https://github.com/orgs/OpenTodoApp/projects/5) to coordinate work. The [public roadmap](https://dayline-todo.app/roadmap) is available without project access.

Start with two independent changes and a separate reviewer. Each contributor or coding agent gets one issue, one branch and one area to edit. The [v1 plan](v1-plan.md#parallel-work) identifies boundaries. A third change can proceed when it shares no files or assumptions with those already under review.

For example, the Mac project list and German Quick Add recognition in [issue 23](https://github.com/OpenTodoApp/dayline-todo/issues/23) can progress separately. Coordinate text entry and caret changes if they use the same editor. One person integrates shared localisation catalogues, project files and snapshot references. Agree on schema changes before editing callers.

Start each agent with the public repository, base commit, acceptance criteria, allowed paths and a stopping point. Keep release credentials out of the session. A reviewer should read the actual diff and check how the change handles interrupted sync, account switches, permission changes and accessibility where applicable. Automated findings are advisory. If Codex review is enabled, start with one review when the PR opens and request another only for a material change.

## CI

Quick CI handles branches and PRs. The workflow retains its internal name `CI` for the runner retry workflow. The two existing protected results include every applicable test. Small approved changes combine their selected suites. Wider or sensitive changes require Full before merge.

Apple failures keep a test summary and available fixture PNGs from failed iPhone tests and snapshot comparisons for five days. On a failed GitHub-hosted Mac job the summary counts fresh Dayline crash reports, the AppKit exception for excessive constraint passes and reports with a window constraint frame. A frame alone does not identify the cause. Crash reports, desktop recordings, raw result bundles and signing logs stay out of artifacts. The retry workflow covers unassigned same-repository PR jobs once. Test failures require investigation.

| Change | Expected GitHub checks |
| --- | --- |
| Only `docs/`, `README.md`, `.github/FUNDING.yml`, `website/`, `wrangler.jsonc` or the two roadmap scripts (`scripts/release/roadmap.py` and `scripts/release/test_roadmap.py`) | Scope, roadmap and changelog checks. The Linux and Apple result jobs confirm that no app build was needed. |
| Topic branch or draft with code | Early Linux feedback. The push job stops before checkout when an open PR to main has the same head commit. A failed lookup or a different commit keeps the branch checks. |
| Review-ready changes to approved features or mapped UI test suites in up to six existing files, at most three suites and 100 lines added and deleted combined (excluding `README.md` and `.md` files under `docs/`) | Full Linux tests and lint, Mac feature tests, app unit tests on both platforms and targeted UI tests on two Apple runners. |
| Workflow YAML, Dependabot config or top-level Python and shell scripts, the test manifest or Xcode Cloud usage tooling in `scripts/ci`, optionally with Markdown docs | Linux checks workflow syntax, shell scripts, CI planner, partition, result verification and tooling tests. It checks out the localization tools, catalogs and Swift sources needed by the tests without building the app. |
| Other review-ready code, including sign-in, sync, storage and reference images | Linux, Apple builds, unit and UI tests including the 6.1-inch iPhone, iPad mini and Release runs. Public PRs select snapshots by changed area. |

The [CI workflow](../.github/workflows/ci.yml) decides from the diff, including both sides of renames. GitHub-hosted runners handle public contributions. Maintainers review external changes before authorising a run. Keep credentials and signing jobs out of PR workflows.

The [scope planner](../scripts/ci/change_scope.py) chooses Content, CI, Quick, Focused, Full, Verified merge or Verified nightly. For a full PR run, the **Change scope** summary also reports [candidate suites](../scripts/ci/apple_plan.py) for broader routing when available. They do not reduce coverage. A change to `docs/roadmap.md` still checks the generated page. Other docs-only changes skip that comparison. Static hosting changes validate the website directory, site name and compatibility date. The [PR test script](../scripts/ci/pr-apple.sh) checks the selected targets, suites and smoke tests against the Xcode result tree. A missing or entirely skipped selection fails the job. The [full matrix](ci/benchmark.md) runs Mac and Watch, separate iOS design-system, app snapshot and Release jobs, three compact iPhone jobs and separate public jobs for iPad and largest text. Both plans reuse an ad-hoc signed Mac build for the app unit and UI tests.

The Linux and public largest-text jobs omit reference PNGs from their checkouts. All snapshot jobs retain their references.

Quick CI builds all SwiftPM tests. For changes limited to approved modules or package tests and optional Markdown documentation, [the filter](../scripts/ci/quick_tests.py) includes the changed targets and their transitive test consumers from SwiftPM. Unknown dependencies, mixed app changes or an empty Linux selection run all tests. Review-ready PRs with code keep the complete Linux suite.

Public Focused also covers small edits to the Upcoming, Completed and task tree models, project overview, Quick Add completion, typing and search names, subtask steps and task detail notes. The same file, line and suite limits apply. Private PRs retain the installed controller’s narrower mapping so the requested suite list matches the owner’s verification.

For public PRs on the Full route, [snapshot selection](../scripts/ci/snapshot_scope.py) reads both sides of the diff. The **Change scope** summary lists the selected jobs and methods. Mac-only and domain changes keep the simulator builds and Release launch check together and omit image comparisons. Mapped iOS and shared views run their screen tests in English and German against the same build. Unmapped app views or screen references run both entire language suites. Watch and design-system tests follow their own sources and references. Shared design changes, fixtures, unknown inputs and an empty diff retain the entire matrix. Missing or failing selected tests block the PR.

The same planner narrows the compact iPhone matrix only for small public PRs confined to its allowlist of existing UI test files. At most three files and 100 added and deleted lines qualify. File operations, declaration changes, shared helpers, mixed paths and unrecognized diffs retain all three groups. App units and the remaining suites always run. Editing owns the wide iPhone, including the sidebar cases in `ProjectProgressUITests`. The selection keeps Mac and Watch, both iPads, largest text, simulator builds and Release UI. Check the iPhone groups in the scope summary.

Private Full, fresh nightly and manual runs keep all groups and comparisons. A public PR with reduced snapshots or compact groups cannot provide a full merge or release result. The subsequent push to main runs the complete matrix for such an app change.

Full runs check the following on fresh simulators. A verified merge relies on these from the PR's Full run. Quick and Focused runs keep their selection. [`run-apple-tests.sh`](../scripts/ci/run-apple-tests.sh) creates each simulator on iOS 27.2 and deletes it afterwards:

- **Largest text** (`largest-text`) runs every AX5 case in [the partition](../scripts/ci/partition.py) on a fresh 6.1-inch iPhone 17e. Public Full uses the UI-only `OpenTodoReleaseUI` scheme with an explicit Debug configuration in an independent job. Private Full reuses the build after the remaining suites.
- **iPad Pro 13 and iPad mini** (`ipad`, `small-ipad`) run the regular-width suites. Public Full builds the UI target once and runs the devices in sequence. On the hosted Pro the sidebar and keyboard tests run first, then the accessibility audits run in a separate XCTest process on the same simulator. Each group must pass its own coverage check. The mini and dedicated private runner keep one test session per device. Both iPads must pass, even if the wide iPhone already passed. Flows the iPad mini can't show are listed in `SMALL_IPAD_SKIPS` in [partition.py](../scripts/ci/partition.py), each with its reason.
- **Release** (`release`) runs alongside simulator builds on public PRs with reduced snapshots, in a separate job on complete public runs and after app snapshots in private Full. The `OpenTodoReleaseUI` scheme builds the iPhone app and its UI tests in Release. It leaves out unit tests because they import the app `@testable`. `ReleaseBuildTests` checks that a first launch with the UI tests' arguments still shows onboarding and that the demo data opens Today, Quick Add and Settings.

Every Apple target that ships builds with warnings as errors (`SWIFT_TREAT_WARNINGS_AS_ERRORS` in `project.yml`), in Debug and Release: the app, the widgets, the share extension, the Watch app and its complication. In Full runs, the package tests on macOS fail on a warning in the package's own targets (`swift test -Xswiftc -warnings-as-errors`); the dependencies keep theirs suppressed. Linux builds without the flag for now. One of its warnings is Linux-only (the `Sendable` conformance of `ResponseProtocol` in `URLSessionResponseLimitTests.swift`) and has to be fixed and checked on Linux first. Fix a warning instead of silencing it.

When a check fails, find the first failed step and compare it with a passing run. Reproduce assertion failures and add a regression test. If the evidence points to a runner or simulator interruption, retry only the failed jobs once and keep the original run linked. Investigate repeated failures. Check the executed test count. A failed Mac unit test can skip the Watch steps while the Mac UI tests still run. Check each step before attributing the failure to the Watch.

On iPhone and iPad, UI-only groups can use a single matching simulator `.xctestrun` written after the job started its build. A missing, old or ambiguous plan falls back to the project and scheme. Navigation (including performance tests), remaining tests (including app units) and Release always use their schemes. Each group still verifies the executed tests in its result bundle.

Compact iPhone jobs boot the simulator before building so the keyboard can initialize before the first Quick Add accessibility audit. Release UI boots its simulator after the build. The public editing job runs Inbox drag and accent persistence as separate Xcode invocations on its existing build. It also checks the wide sidebar on a regular-width iPhone, even after a compact test failure if the build succeeded. Private Full keeps the wide iPhone on navigation. The separate iPad job checks the wide sidebar, keyboard and menu flows on both tablets with the documented width exceptions.

During public Watch tests, iPhone UI groups and iOS snapshot comparisons, look for `Runner +` lines in Actions and in the failure summary when available. They record logical CPU count, one-minute load average, disk space, free and compressed memory, swap use and cumulative swap-outs in MiB. Compare changes between samples on the same runner. Low free memory alone does not establish memory pressure. Each app snapshot group logs when Xcode exits and when the result passes the coverage check. Public app snapshots share an 88-minute budget across simulator startup, discovery, comparisons and result checks (103 minutes for repeated comparisons). This reserves two minutes of the step for stopping processes and shutting down the simulator. Simulator startup has a 10-minute limit, discovery has a 20-minute limit, each group has 60 minutes and reading each result has 10 minutes. A timeout fails the job. Later groups still run if time remains and any unstarted groups are reported. Optional summary reads retain their 30-second limit.

On failure, diagnostics collection and upload each have a five-minute limit. Upload requires successful collection so that an interrupted export cannot publish partially filtered attachments.

For a merged fork PR, main can reuse a successful public Full run only when the source and destination repositories, source branch, commit, base, merged tree and required jobs match. Changes under `.github` or `scripts/ci`, missing evidence and Focused results require fresh Full coverage for app changes. Forks cannot use private statuses.

### Internal Apple matrix

For ready PRs authored and pushed by Olli0103 from this repository, Apple jobs default to private execution. Include current main. Review the exact revision and explicitly run `dayline-test pr NUMBER apple` in its checkout after pushing. The owner or the scheduled [manager](agents/manager.md) does this. No GitHub event starts a private Mac. The optional `Dayline-CI: private` trailer remains valid. Use `Dayline-CI: public` to opt into public Apple jobs. Forks, other authors, bots, branch builds, main, scheduled and release runs cannot select private execution. Content and CI-only changes need no dispatch. After editing Apple job definitions, review and regenerate the private workflows before the next dispatch.

Linux, scope, roadmap and changelog checks stay public. The private controller keeps every snapshot suite in Full runs. Focused starts one Mac and one iPhone job. Its combined result is bound to the exact suites, PR head and base. Full requires the owner’s combined matrix result and the latest successful status for each of seven groups. They cover Mac and Watch, iOS builds and snapshots, iPad, navigation, editing, drag and remaining tests. The protected macOS result waits up to 292 minutes for the matching owner-published status and checks the live PR and base revision. Missing, stale, failed and incomplete results block merging. Single tests and snapshot-only runs cannot satisfy this route. On timeout, resume the private report and rerun only the protected macOS result once the exact head has a complete pass.

The private controller requests the iPad group first and builds the UI tests once for both tablets. The Pro and mini run sequentially on fresh simulators. Both must pass for `apple-ipad` to succeed. The wide iPhone stays in navigation. Use `dayline-test retry BATCH ipad` to repeat only a failed tablet group. An unchanged group may carry a verified result from an earlier revision. The combined result must always name the current head. Older batches that ran tablets inside the phone groups can finish on the workflow that started them. Their six results cannot satisfy a new seven-group check.

### Private confirmation of an isolated failure

For a reviewed same-repository PR by Olli0103, the owner can dispatch a private single-method run against the full PR head SHA with the public PR number. This publishes a separate Dayline Private status. Leave the PR number blank for private-only results. Public PRs never dispatch work on the Mac.

If the sole failing step is Require isolated drag or Require isolated accent, use the corresponding selector from `scripts/ci/partition.py` without the OpenTodoUITests/ prefix. After the private status appears, rerun only the macOS (Xcode 27) aggregate job. It verifies the current PR head includes the unchanged base, every other iPhone group passed, and the newest matching status was published by the owner after the failure. The original failed job stays visible. Changes to the head or base, incomplete builds, multiple failures and missing evidence block acceptance. Full and Release runs always require the original jobs to pass.

For same-repository pull requests, [Retry unassigned Apple jobs](../.github/workflows/retry-apple-runner.yml) checks the first failed CI attempt. It requires GitHub’s hosted-runner acquisition error, no assigned runner and no executed steps. It can retry one affected job or a batch when every failed suite qualifies. Mixed failures with multiple unassigned jobs need manual review. Check the attempt number before a manual retry. A failed assertion, simulator timeout or manual cancellation alone never triggers a retry.

Use `waitForPresence` for positive checks of controls that can already be present after launch or a tap. It checks immediately and uses the remaining timeout for delayed elements. Keep explicit waits for disappearance, stability and geometry.

For iPhone UI checks that compare several rows, use `waitForScreen` to read one accessibility snapshot per attempt. When checking that an element disappeared, require a marker for the expected screen in the same snapshot. Failed reads do not count as absence. The shared wait reports elapsed time and attempt count alongside the screenshot and element tree.

## Updating the roadmap

Edit [roadmap.md](roadmap.md) first. Use **Now**, **Next** and **Later** for user-facing plans. Put issue dependencies and test evidence in the [v1 plan](v1-plan.md) or the tracker. Record the upstream version and feature in a source comment on each comparison item.

```sh
python3 scripts/release/roadmap.py
python3 scripts/release/roadmap.py --check
python3 -m unittest discover -s scripts/release -p 'test_roadmap.py'
```

Commit the Markdown and [generated page](../website/roadmap.html) together. The Roadmap check compares the generated HTML byte for byte and checks site navigation. After merge, check the deployed commit in Cloudflare and verify [the live roadmap](https://dayline-todo.app/roadmap). If deployment is pending, report the repository update and the live site separately.

## Accessibility audits

XCUITest's accessibility audit runs on the fixture data in English and German.

| Test class | Where | Checks | An issue |
|---|---|---|---|
| `AccessibilityAuditTests` | iPhone screens | Descriptions | Fails the test |
| `AccessibilityVisualAuditTests` | iPhone screens | Contrast, hit regions, Dynamic Type, clipped text (German: the two text checks) | Fails the test on Settings (English and German) and the English Inbox, is reported on the others |
| `WideAccessibilityAuditTests` | Regular width: large iPhone in landscape, iPad | All of the above | Is reported |
| `MacAccessibilityAuditTests` | Mac window | Descriptions, contrast, hit regions | Is reported |
| `ReleaseBuildTests` | Today with the demo data, Release build | Descriptions | Fails the test |

A reported issue is written to the log and attached to the result, and the test passes. These checks also judge what the system draws, such as the tab bar and glass. Screens move from `.reported` to `.required` one at a time, once only accepted issues are left. There is no global switch.

An issue that is no defect of the app is accepted through the audit's issue handler, with its reason (`AcceptedAuditIssue` in `Tests/OpenTodoUITests/AccessibilityAudit.swift`). An accepted issue names one audit type and where its element is, never a whole type. An issue without an element is never accepted. Accepted issues go to the log and the result, so they stay visible. Two are accepted on every screen:

- contrast of an element that reaches past the window's edge, where the audit measures it under the scroll edge effect;
- Dynamic Type in the bottom accessory and the Upcoming week strip. Like the tab bar, they stop growing at the largest standard size and use the large content viewer.

Open findings on the reported screens (December 2026):

- the contrast of secondary text on glass and in the iPad sidebar;
- text that doesn't fully follow Dynamic Type in the task detail (Subtasks, Comments, Delete) and in the Projects list's rows;
- the shell's hidden ⌘N and ⌘Z buttons, which the audit measures although they are hidden from accessibility;
- the German "Aufgabe hinzufügen" in the accessory, which may be clipped.

Mac findings still have to be sorted. To let reported issues fail:

```bash
TEST_RUNNER_OPENTODO_ACCESSIBILITY_AUDIT=strict scripts/ci/xcodebuild.sh test -scheme OpenTodo -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:OpenTodoUITests/AccessibilityVisualAuditTests
```

## Performance

The performance tests measure, and on a machine with baselines they hold the app to them. They are skipped unless the test runner's environment has `OPENTODO_PERFORMANCE=1`, because a number taken on a busy machine says nothing and each test launches the app several times. They run on the app's fictional `large` data set with 2,750 tasks: 250 in the Inbox and in each of ten projects.

| What | Test | Metric |
|---|---|---|
| Launch to the first list | `PerformanceTests/testLaunchToToday`, `MacPerformanceTests/testLaunchToToday` | `XCTApplicationLaunchMetric` and the app's `LaunchToFirstList` signpost |
| Scrolling Today, the Inbox and a project with 250 tasks | `PerformanceTests/testScrollToday`, `testScrollInbox`, `testScrollProject` | Scroll deceleration signposts. A device reports hitches; a Simulator reports durations only. |
| Quick Add from the tap until text can be typed | `PerformanceTests/testOpenQuickAdd` | The app's `QuickAddToEditor` signpost |
| The Mac while idle | `MacPerformanceTests/testIdleWithWindow` | `XCTCPUMetric` over 30 s |

On an iPhone Simulator, with a destination of your own:

```bash
TEST_RUNNER_OPENTODO_PERFORMANCE=1 scripts/ci/xcodebuild.sh test -scheme OpenTodo -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:OpenTodoUITests/PerformanceTests
```

On the Mac, after `scripts/ci/mac-ui-tests.sh build`. The run takes over the keyboard and the mouse.

```bash
TEST_RUNNER_OPENTODO_PERFORMANCE=1 ONLY_TESTING=OpenTodoUITests/MacPerformanceTests scripts/ci/mac-ui-tests.sh test
```

For the transition from Inbox to Upcoming, select `OpenTodoUITests/MacPerformanceTests/testOpenLargeUpcoming`. It loads 1,000 mixed tasks and records elapsed time and app memory over three switches. The clock includes sending the keyboard shortcut and locating a day heading and a task through accessibility. Use Instruments on a Release build to investigate main-thread stalls separately.

These runs use a Debug build, because fixture data is compiled out of Release builds. They compare one revision with another on the same machine. They are not the app's speed on a device.

**Budgets** are Xcode's baselines in `OpenTodo.xcodeproj/xcshareddata/xcbaselines`, one set per Mac and Simulator. A metric that is slower than its baseline by more than its allowance fails the test, and so does a run whose measurements spread more than allowed (20 % for the launch, 30 % for Quick Add, 10 % for scrolling): run it again on a quieter machine. A faster run passes. On a Mac or Simulator without baselines the tests only measure. The first baselines are for an M1 Max Mac with the iPhone 17 Simulator, recorded while the machine was busy with other builds:

| Metric | Baseline | Allowed regression |
|---|---|---|
| Launch to the first list (`LaunchToFirstList`) | 2.09 s | 25 % |
| Launch to the first responsive frame (`XCTApplicationLaunchMetric`) | 5.40 s | 25 % |
| Quick Add to its editor (`QuickAddToEditor`) | 0.075 s | 50 % |
| Scrolling Today, the Inbox or a project (duration) | 2.58 s | 10 % |

Record them again on a quiet machine, and for another Mac or Simulator: run the tests in Xcode, open the run in the Report navigator, choose Set Baseline for each metric (Edit sets the allowance), and commit the changed files. The Mac's performance tests have no baselines yet.

**Release builds on a device** are measured with Instruments and your own account or a local set of fictional tasks. The app's signposts are in the subsystem `OpenTodo`, category `Performance` (`App/Shared/LaunchSignpost.swift`, `App/Shared/QuickAdd/QuickAddSignpost.swift`):

- `LaunchToFirstList`, with `LaunchAccounts`, `LaunchConnect` and its parts inside it, and the event `LaunchFirstWindow`. Inside `LaunchAccounts`, OpenTodoKit's `AccountsRegistry`, `AccountsBackupExclusion`, `AccountsCredentials` and `AccountsCleanup` separate the account list, the backup flag, the Keychain and the clean-up. `OpenDatabase` is the database opening on its background queue (docs/performance-launch-undo.md). Use the App Launch template for a cold launch, after a restart of the device, and for what happens before the app's own code runs. For a warm launch, terminate the app and open it again.
- `QuickAddToEditor`, from asking for Quick Add until its title field has the keyboard focus. In Instruments, include only intervals whose end message is `outcome=focused`. Exclude `outcome=dismissed` when Quick Add closed before reporting focus. This can happen on the Mac even when the popover accepted input. Automated signpost metrics still count both outcomes by name, so verify focus separately.
- Scrolling hitches: the Animation Hitches template, in Today, the Inbox and a project with 250 tasks.
- Idle wake-ups on the Mac: Instruments, for example the System Trace template, with the window open and nothing happening. Sync work is started by `SyncScheduler` and `LiveUpdates`. Compare a run with the network off to tell it apart from UI updates.

Budgets for devices follow the first measurements on real hardware. A report names the hardware class, the OS version, the build configuration, the size of the data set, the number of runs and the summary timings. Share the summary and keep raw traces private, because a trace can hold task titles.

## Release decisions

[Full CI](../.github/workflows/full-ci.yml) runs after pushes to `main`, nightly at 01:37 UTC and on request. Each main run keeps its own workflow group. A newer PR commit can still cancel the previous run on that PR. Public Apple tests share [five job queues](ci/benchmark.md) across runs. Content and CI-only pushes skip app builds. For other pushes, [merge verification](../scripts/ci/merge_coverage.py) checks the merged PR, previous main, head ancestry, equal Git trees and a successful PR workflow with full public jobs or a verified owner matrix. Focused runs, reduced public snapshot selections, incomplete results and API failures require Full. Empty diffs and unavailable push bases require Full. A [Verified nightly](../scripts/ci/nightly.py) can reuse only the immediately preceding scheduled run on the identical main commit, less than 36 hours old. Both runs must be on their first attempt. The earlier run must have passed every required Linux and public Apple job and the final check. Skipped jobs, failures, retries or missing evidence force Full, so two nights cannot be skipped in a row. Manual Full CI runs always require Full. [Release CI](../.github/workflows/release-ci.yml) runs manually on `main`. It verifies complete owner PR coverage for the squash merge or runs the complete matrix, then checks unsigned Release archives before the separate signing process. Nightly reuse never satisfies the release check. Record the commit, run, outstanding device checks and known limits in the release checklist.

Only a maintainer-approved revision goes to the separate signing process. Keep signing configuration, keys, signed packages and diagnostic logs private. Check the processed iPhone and Mac builds in App Store Connect. Decide separately on internal distribution, an external beta, App Review submission and public release. See the [release notes guide](release.md) and [1.1 release checklist](1.1-checklist.md).
