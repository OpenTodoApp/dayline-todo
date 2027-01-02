# CI throughput for 1.1

Refs [#30](https://github.com/OpenTodoApp/dayline-todo/issues/30). This moves three UI test suites from the longest iPhone job of the full Apple matrix to the shortest one. No test, assertion, snapshot or Release check is removed, and no job or runner is added. [Three full private runs before and after the change](ci-benchmark-1.1.md#comparison-of-the-two-private-samples) show a shorter median wait. The [controlled comparison](#benchmark) stays open.

## Critical path

The three iPhone jobs build the same app and split its UI suites by [manifest](../scripts/ci/test_manifest.json). `remaining` also takes every suite nobody assigned, so it grew with 1.1. These are the jobs of the private matrix for #129 at `95362b99`, which has the same tree as `6c4d4004` on main. Times are in minutes, from the runner's step log.

| Job | Whole job | Main test step | Then |
| --- | ---: | ---: | --- |
| iPhone (remaining), run 51236238192, attempt 2 | 51.1 | 40.8 | Largest text on iPhone 17e, 7.5 |
| Mac and Watch, run 51236217711 | 44.5 | | |
| iOS builds and snapshots, run 51236221664 | 43.1 | | |
| iPhone (navigation), run 51236225693 | 27.2 | 17.0 | Wide iPhone, 7.9 |

The iPad, editing and drag jobs ran on another Mac and are missing here. `remaining` was the longest job in this sample. Its tests alone took 2,392 of the 2,448 seconds in the main step, so faster builds or simulator starts would hardly change it. Only the split does.

## Change

| Suite moved from `remaining` to `navigation` | Cases | Seconds |
| --- | ---: | ---: |
| `QuickAddRecoveryUITests` | 7 | 323 |
| `TaskTreesTests` | 7 | 164 |
| `SignInErrorTests` | 12 | 157 |

| Group, main test step | Cases before | Cases after | Test seconds before | Projected after |
| --- | ---: | ---: | ---: | ---: |
| `navigation` | 48 passed, 5 skipped | 74 passed, 5 skipped | 1,008 | 1,653 |
| `remaining` | 286 passed | 260 passed | 2,392 | 1,747 |

That projects about 40 minutes for `remaining` and 38 for `navigation`. The longest iPhone job gets about 11 minutes shorter. Total Apple minutes stay the same: this shortens the wait for a result and the retry of a failed `remaining` job, not the work.

Why these three:

- They have no largest-text case. `remaining` repeats those cases on the iPhone 17e, so after a test-only edit such a suite needs both groups. `LabSidebarUITests` and `TaskDetailTests` are longer but stay for this reason.
- Each test starts from clean fixture data. The recovery tests also reset a Quick Add draft they leave.
- `AccessibilityVisualAuditTests` stays too. A UI query after accessibility audits has hung on hosted iPad runs, so nothing new runs after them.

`editing` keeps its suites. Its last successful run on this Mac took 38.8 minutes on an earlier revision.

## Coverage and trust

- Each suite still runs in exactly one compact iPhone group. `remaining` still picks up new suites by itself. Replaying the 339 recorded cases through the old and new filters puts each case in exactly one group both times.
- A moved suite blocks `navigation` if it has no passing case. Each of the seven recovery flows is still required by name.
- Moving the suites requires no change to workflow YAML, `run-apple-tests.sh` or `change_scope.py`. The integrated branch also adds required flows for the new features in `apple_plan.py`. The private workflows pin the Apple job definitions, not the manifest, so they need no regeneration and the controller needs no update.
- A private batch from before this change can't lend its groups to a later one. The controller asks for a full run when the manifest differs.
- Each job still builds from a clean checkout and uses the same simulators.

## Focused scope audit

The rules in [`change_scope.py`](../scripts/ci/change_scope.py) needed no change. The new tests run the script on real commits in a temporary repository, with Git set to detect renames and copies.

| Change to approved files | Route |
| --- | --- |
| Small edit, alone or with Markdown under `docs/` added, edited, moved or deleted | Focused |
| Renamed, also into `docs/`, `scripts/ci/` or over another approved file | Full |
| Deleted, new, binary or replaced by a symlink, also next to a valid small edit | Full |
| Edited together with an app view, a CI script or an image under `docs/` | Full |
| Only `docs/`, including moves and deletions | Content |
| Only CI scripts with or without Markdown docs | CI |
| Empty diff | Full |
| Newer commits on main that the branch lacks | Not counted |

One gap had no check. Focused selects test classes by name. A second class added to an approved suite file would have stayed Focused without ever running. No such class exists today. A unit test in the required Linux job now fails until the class is selected for its platform. Another test names the suites whose largest-text cases run in a different group, so moving one needs a deliberate decision.

## Benchmark

The [three baseline runs](ci-benchmark-1.1.md) measure the private pool. The
integrated 1.1 branch also changes the app and adds UI tests. Its Apple jobs
measure the end-to-end release workload. Record the new cases separately
when comparing the split. For an isolated comparison on hosted runners,
use the following procedure with just the scheduling change.

1. Keep the branch at main plus this change. Run [Full CI](../.github/workflows/full-ci.yml) with **Run workflow** on main and on the branch, three times each, with both options off. Alternate between them. Start the next run on a ref only after the last one ended, because a new run on a branch cancels the one in progress.
2. From **CI timing report**, note queue, execution and test seconds of the three iPhone jobs. Use first attempts. List failed, cancelled and retried jobs separately with their cause.
3. Compare medians of the longest iPhone execution, the longest Apple execution, the sum of Apple execution and the time from start to result. Keep queue time apart. Don't mix hosted and private runs.
4. In the job summaries, compare `test-navigation` and `test-remaining` with the case table above. `test-wide` stays at 17 passed and 4 skipped, `test-largest-text` at 11 passed. If tests were added since, the sum of both groups must still match between the two refs.
5. Keep the change if the longest iPhone execution drops, the case sums match, and neither total execution nor first-attempt failures rise beyond the spread of the runs before.

Run the isolated branch at least once before merging a CI-only change, since
that route skips Apple jobs. Keep the two runner populations separate.

| Measured | Before | After |
| --- | --- | --- |
| Longest iPhone execution, median of three hosted runs | Pending | Pending |
| Longest Apple execution, median | Pending | Pending |
| Total Apple execution, median | Pending | Pending |
| First-attempt failures | Pending | Pending |

## Limits

- The seconds come from one private run per group on a busy Mac. Hosted runners may show a different balance.
- If Mac, snapshots or iPad is the longest job on hosted runners, the whole matrix gains less than the iPhone jobs do.
- At the time of this measurement, `navigation` ran the wide iPhone only after its compact suites passed. [Public CI](ci/benchmark.md) now uses the editing build and checks the wide layout independently of the compact result.
