# Apple CI timing for Dayline 1.1 (#30)

The historical tables use the original timing categories. Compare total execution and queue times across reporting versions. Reclassify the source steps before comparing build and test subtotals with the [current report](ci/benchmark.md).

## Before the change

These are the last three complete seven-job private Apple matrices before the
scope change. Each ran controller `e6429de1fb7a`. Use attempt 1 even when a retry
later passed. The inputs are comparable integration builds on the same pool,
with different source revisions. A failed step can shorten a job, so keep the
failure rate beside the times. This series measures the private runners only.

| PR | Revision | Elapsed | Queue sum | Work sum | Build | Boot | Tests | Failed jobs | Artifact bytes |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 129 | 95362b99 | 4292 | 7615 | 11139 | 1545 | 15 | 9255 | 1/7 | 664 |
| 127 | ad3840c1 | 5781 | 8031 | 12166 | 2255 | 42 | 9436 | 1/7 | 427 |
| 127 | ffdb71cc | 6182 | 8114 | 12522 | 2167 | 26 | 9955 | 2/7 | 1023 |
| Median | | 5781 | 8031 | 12166 | 2167 | 26 | 9436 | 1/7 | 664 |

All durations are in seconds. Elapsed runs from creation of the first worker
job to completion of the last. Queue sums creation to start across workers.
Work sums start to finish, including setup and cleanup. Build, boot and tests
are subtotals by step using the categories in `scripts/ci/report_timings.py`.
The sums include parallel work. Artifact bytes are the diagnostic uploads
reported in the job logs before deletion, excluding caches. Four of 21 jobs
failed (19%), with at least one failure on each revision.

| Revision | Job | Run ID | Queue | Work | Build | Boot | Tests | Result |
|---|---|---:|---:|---:|---:|---:|---:|---|
| 95362b99 | ipad | 51236213404 | 2 | 807 | 48 | 0 | 721 | success |
| 95362b99 | mac | 51236217711 | 2 | 2680 | 199 | 0 | 2427 | success |
| 95362b99 | snapshots | 51236221664 | 2 | 2640 | 943 | 0 | 1610 | success |
| 95362b99 | navigation | 51236225693 | 2635 | 1644 | 100 | 4 | 1494 | success |
| 95362b99 | editing | 51236229833 | 805 | 1193 | 87 | 4 | 1069 | success |
| 95362b99 | drag | 51236233455 | 1997 | 176 | 84 | 3 | 56 | success |
| 95362b99 | remaining | 51236238192 | 2172 | 1999 | 84 | 4 | 1878 | failure |
| ad3840c1 | ipad | 51218384055 | 2 | 806 | 47 | 0 | 724 | success |
| ad3840c1 | mac | 51218388197 | 2 | 2295 | 292 | 0 | 1949 | success |
| ad3840c1 | snapshots | 51218392103 | 2 | 3136 | 1333 | 0 | 1695 | success |
| ad3840c1 | navigation | 51218396439 | 2133 | 1125 | 83 | 6 | 992 | success |
| ad3840c1 | editing | 51218400092 | 804 | 1326 | 77 | 3 | 1203 | failure |
| ad3840c1 | drag | 51218404457 | 2292 | 502 | 277 | 33 | 98 | success |
| ad3840c1 | remaining | 51218408461 | 2796 | 2976 | 146 | 0 | 2775 | success |
| ffdb71cc | ipad | 51196939435 | 1 | 822 | 47 | 0 | 738 | success |
| ffdb71cc | mac | 51196944524 | 2 | 3057 | 528 | 0 | 2444 | success |
| ffdb71cc | snapshots | 51196949209 | 2 | 3061 | 1190 | 0 | 1801 | success |
| ffdb71cc | navigation | 51196953974 | 2207 | 1122 | 82 | 6 | 989 | success |
| ffdb71cc | editing | 51196958458 | 819 | 1164 | 84 | 4 | 1033 | failure |
| ffdb71cc | drag | 51196962703 | 2026 | 180 | 80 | 4 | 56 | success |
| ffdb71cc | remaining | 51196967437 | 3057 | 3116 | 156 | 12 | 2894 | failure |

## Measurements after redistribution

The first full matrix on PR #130 used the same controller and three
workers on the same pool. The navigation log confirms all 26 transferred
tests passed there. The remaining job excluded those same suites. The
new workload also includes the timeline and other 1.1 changes.

| PR | Revision | Elapsed | Queue sum | Work sum | Build | Boot | Tests | Failed jobs | Artifact bytes |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 130 | d652dd8c | 5129 | 8326 | 11743 | 1644 | 25 | 9699 | 2/7 | 1291 |
| 130 | 0a111bd4 | 5350 | 6973 | 11088 | 1037 | 21 | 9684 | 1/7 | 889 |
| 130 | 4417e23f | 5580 | 7944 | 12110 | 1519 | 15 | 10270 | 1/7 | 651 |
| Median | | 5350 | 7944 | 11743 | 1519 | 21 | 9699 | 1/7 | 889 |

| Revision | Job | Run ID | Queue | Work | Build | Boot | Tests | Result |
|---|---|---:|---:|---:|---:|---:|---:|---|
| d652dd8c | ipad | 51308094721 | 2 | 822 | 51 | 0 | 735 | success |
| d652dd8c | mac | 51308099261 | 2 | 2339 | 135 | 0 | 2149 | failure |
| d652dd8c | snapshots | 51308104012 | 1 | 2739 | 1018 | 0 | 1616 | success |
| d652dd8c | navigation | 51308109320 | 821 | 1669 | 88 | 7 | 1534 | success |
| d652dd8c | editing | 51308114812 | 2675 | 1206 | 84 | 3 | 1077 | success |
| d652dd8c | drag | 51308119678 | 2488 | 185 | 86 | 3 | 56 | success |
| d652dd8c | remaining | 51308124725 | 2337 | 2783 | 182 | 12 | 2532 | failure |
| 0a111bd4 | ipad | 51333937054 | 51 | 813 | 50 | 0 | 730 | success |
| 0a111bd4 | mac | 51333943318 | 2194 | 2333 | 124 | 0 | 2145 | failure |
| 0a111bd4 | snapshots | 51333949507 | 2 | 2072 | 521 | 0 | 1501 | success |
| 0a111bd4 | navigation | 51333956235 | 810 | 2198 | 83 | 9 | 2045 | success |
| 0a111bd4 | editing | 51333963180 | 1035 | 1211 | 84 | 3 | 1082 | success |
| 0a111bd4 | drag | 51333969102 | 856 | 180 | 86 | 4 | 57 | success |
| 0a111bd4 | remaining | 51333974407 | 2025 | 2281 | 89 | 5 | 2124 | success |
| 4417e23f | ipad | 51363090052 | 3 | 827 | 50 | 0 | 737 | success |
| 4417e23f | mac | 51363098202 | 2 | 2852 | 268 | 0 | 2539 | success |
| 4417e23f | snapshots | 51363104827 | 2 | 2429 | 821 | 0 | 1568 | success |
| 4417e23f | navigation | 51363110023 | 2026 | 1659 | 84 | 7 | 1531 | success |
| 4417e23f | editing | 51363115890 | 822 | 1202 | 88 | 3 | 1076 | success |
| 4417e23f | drag | 51363123543 | 2420 | 251 | 122 | 5 | 77 | success |
| 4417e23f | remaining | 51363129857 | 2669 | 2890 | 86 | 0 | 2742 | failure |

The [Mac job](https://github.com/Olli0103/opentodo-apple/actions/runs/51308099261/attempts/1)
failed on the unfinished transaction check in the local StoreKit session.
The Watch steps did not run. The [remaining job](https://github.com/Olli0103/opentodo-apple/actions/runs/51308124725/attempts/1)
failed when the timeline menu stayed open after tapping Edit Time and Duration.
The editor check passed three times with that same test binary on a fresh
iPhone 18 Pro simulator running iOS 27.2. The separate largest-text
step ran all 12 tests successfully. The skipped Watch steps shorten the Mac
measurement.

On 0a111bd4, [navigation](https://github.com/Olli0103/opentodo-apple/actions/runs/51333956235/attempts/1)
again ran all three transferred suites. Both iPhone groups passed.
The [Mac job](https://github.com/Olli0103/opentodo-apple/actions/runs/51333943318/attempts/1)
ran the Watch checks and reached all 78 desktop UI tests. Three were skipped.
A system dialog covered the subtask disclosure in three tests. Another
application interrupted the repeated Option-Delete keystrokes in three
Quick Entry tests. The Mac job was created 823 seconds after the first job
in the batch. Elapsed time includes that delay, while queue time starts
at the creation of each job.

The [Mac-only follow-up](https://github.com/Olli0103/opentodo-apple/actions/runs/51353340348/attempts/1)
at `ce329e8b` reused all six other groups, so it is excluded from the
median. The previous six failures passed. Of 78 Mac UI tests, three
were skipped and six others failed in the same window movement helper.
Each tried a single drag at 100 points and reported an unchanged window
frame. The helper now has four more positions to try in clear space.

At `4417e23f` the [Mac job](https://github.com/Olli0103/opentodo-apple/actions/runs/51363098202/attempts/1)
passed with 75 desktop UI tests passing and three skipped. All 26
transferred cases passed in [navigation](https://github.com/Olli0103/opentodo-apple/actions/runs/51363110023/attempts/1).
The [remaining job](https://github.com/Olli0103/opentodo-apple/actions/runs/51363129857/attempts/1)
failed six consecutive launches. XCTest waited for accessibility to
load at `AppLaunch.swift` before any of the six could exercise the
feature. The affected cases covered a location reminder, all three
timeline flows and two Upcoming flows. The separate largest-text step
passed all 12 tests. On the [second attempt](https://github.com/Olli0103/opentodo-apple/actions/runs/51363129857/attempts/2)
at the same revision, all 66 regular tests and all 12 largest-text
tests passed. The seven private groups then passed together. Only
first attempts count toward the benchmark.

### Comparison of the two private samples

Median elapsed time fell from 96 min 21 s to 89 min 10 s, a saving of
7 min 11 s (7.5%). Median aggregate queue time fell by 87 s and worker
time by 423 s. Build time fell by 648 s while test time grew by 263 s.
The per-job failure rate stayed at 4 of 21. Median diagnostic uploads
rose from 664 to 889 bytes. Each median is calculated independently.

The median of the longest iPhone job in each matrix fell from 2,976
to 2,783 s, a saving of 3 min 13 s. This is less than the projected
11 min. The median of the longest worker across all seven jobs fell
from 3,116 to 2,783 s. These durations exclude queue time.

The samples cover different revisions. New tests, varying build times,
a skipped Watch step and simulator failures limit the comparison.
The samples show a shorter wait for the full matrix. They cannot tell
how much of that improvement came from redistribution alone. Keep the
[separate hosted comparison](#github-hosted-baseline) open.

## GitHub-hosted baseline

These are the last three scheduled Full CI runs on main before the change.
Each first attempt started nine Apple jobs. All times are in seconds.
Elapsed runs from creation of the first Apple job to the last completion.
Queue and work sum all nine jobs. The two longest columns measure execution
on the runner. Bytes sum the run's uploaded artifacts as reported by Actions.

| Revision | Run | Elapsed | Queue | Work | Longest Apple | Longest iPhone | Failed | Cancelled | Bytes |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 6c4d4004 | [51279486559](https://github.com/OpenTodoApp/dayline-todo/actions/runs/51279486559/attempts/1) | 10625 | 3348 | 32808 | 9264 | 7620 | 3 | 4 | 169198 |
| 1be2186b | [51004907269](https://github.com/OpenTodoApp/dayline-todo/actions/runs/51004907269/attempts/1) | 10551 | 13480 | 39146 | 9910 | 5835 | 2 | 3 | 589576 |
| 65eb69cb | [50754521223](https://github.com/OpenTodoApp/dayline-todo/actions/runs/50754521223/attempts/1) | 10601 | 17378 | 38401 | 10137 | 4633 | 2 | 2 | 681645 |
| Median | | 10601 | 13480 | 38401 | 9910 | 5835 | 2 | 3 | 589576 |

Seven of 27 jobs failed (26%) and nine were cancelled (33%). Execution
times include work until cancellation. On 6c4d4004 the remaining iPhone
group hit the 80-minute main step limit and the 20-minute largest-text
limit. German screen comparisons hit 90 minutes. The navigation group
timed out querying the UI in the privacy settings test. A redistribution
of phone tests cannot address the snapshot timeout alone.

Keep the next three scheduled runs together for the hosted comparison.
These nightly figures measure the whole release workload and leave the
isolated scheduling experiment in [the plan](ci-throughput-1.1.md#benchmark)
open.
