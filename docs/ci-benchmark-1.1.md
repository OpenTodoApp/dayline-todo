# Apple CI timing for Dayline 1.1 (#30)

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

Repeat with three full first attempts after the change. Record the controller,
workload, runner capacity and retries separately. Do not mix a targeted retry,
a reused status or a public hosted run into this series.
