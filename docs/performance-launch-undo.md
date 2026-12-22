# Launch path and undo memory (audit R8)

Measurement log for two parts of the audit's R8 card:

1. **Launch.** How long the launch's account work takes, step by step: the account list (registry), the Keychain, the clean-up of what earlier sessions left behind, opening the account's database and reading the first list.
2. **Undo memory.** What a long session keeps in memory for undo after many edits of large notes, with undo and redo in two windows.

The original runs used the R8 branch based on `d28b55b7`. The integrated branch includes R7 as well. Use `3f228249` for the launch harness, `9047079f` for the undo baseline and `8e522ce9` for the shared-storage comparison.

The measurements run in the package, on synthetic files and with a fake Keychain. They say what the code does and what it costs on this host. They make no claim about other devices. The native checks that remain are listed under [Handoff](#handoff).

## What changed

### Launch: intervals, no work moved

- `AccountManager` now times its launch steps as signpost intervals in the app's subsystem and category (`OpenTodo`, `Performance`). The intervals are `AccountsRegistry`, `AccountsBackupExclusion`, `AccountsCredentials` and `AccountsCleanup`. `AccountsCredentials` also covers the account client's own Keychain read (`authProvider`). `LiveAccounts.openInBackground` adds `OpenDatabase`. The app's own intervals (`LaunchToFirstList`, `LaunchAccounts`, `LaunchConnect` and their parts) are unchanged. The new ones fall inside `LaunchAccounts` and `LaunchToFirstList`, so a trace shows them as their parts. Code: `Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/AccountLaunchSteps.swift`.
- A package-only `AccountManager` initializer takes `launchSteps:`, a recorder that the tests use to read each step's duration. The public initializer is unchanged for the app. It forwards to that initializer with signposts only.
- No work was moved or deferred. The measurements give no reason to move anything (see [Findings](#findings-launch)).

### Undo memory: one copy of each note per edit

- `LiveRepository` keeps the notes that the newest logged command wrote to each task (`loggedNotes`). Before an `update` goes into the history (`log`), its old notes take that string's storage when both hold the same UTF-8 bytes (`keepingLoggedNotes(_:)`, `hasSameBytes(_:_:)`). This removes the duplicate payload for consecutive edits of the same text. Text that is only canonically equal (NFC and NFD, `==` but different bytes) keeps its own bytes, so undo still writes back exactly what each edit replaced.
- Nothing is removed from the history, and no limit is set. `isPerformed` (duplicate detection, also after sync), `runningCommands` and the undo depth are as before.
- `loggedNotes` holds the history's own strings, one per task whose notes were edited. It keeps nothing alive that the history does not keep anyway.

## How to measure

```sh
# Launch
DAYLINE_LAUNCH_MEASURE=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter "LaunchPathMeasurementTests/cleanLaunch"
DAYLINE_LAUNCH_MEASURE=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter "LaunchPathMeasurementTests/launchWithLeftovers"
DAYLINE_LAUNCH_MEASURE=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter "LaunchPathMeasurementTests/launchWithoutAccount"

# Undo memory
DAYLINE_UNDO_MEMORY=1 swift test --package-path Packages/OpenTodoKit -j 2 \
  --filter "UndoRetentionMeasurementTests"
```

- Without the variables, the same tests run as small checks in the normal suites. They check the launch steps, the Keychain calls and the first list, and the undo stacks, the stored notes and the repeats.
- Run one test function at a time. Run nothing else on the host while measuring: no build, test, simulator or Xcode. Check with `uptime` and `pgrep -fl "swift-build|swift-test|xcodebuild|simctl"` before and after each run.
- Debug build, which is the default of `swift test`. No Release numbers were taken.
- The lines to read start with `PERF launch` or `PERF undo`.

## Host

Apple M1 Max, 64 GB, macOS 27.3 (26C62), Swift 6.4.2, GRDB 7.12.1, Debug, `-j 2`. All runs used one build cache. The load average and the absence of other builds were checked before and after every run. The load average is given with each result below.

## Part 1: Launch

### Workload

`LaunchPathMeasurementTests` writes one stored account once into a template folder, the way the app keeps it:

- The account list (`FileAccountRegistry`).
- The account's SQLite database in `Accounts/<ID>/`, holding the audit's large account: 1,000 open tasks due within three days of today, 3 subtasks each, and 35,000 completed tasks. Every tenth task has a 4 KB note. All text is synthetic.
- The credentials of an Access-login account (the OpenTodo token and the `cf-access-token`) in `CountingCredentialStore`. This is an in-memory fake that counts its calls. The device's Keychain is never used.

The database is closed, and every launch gets an APFS copy of the template, as a new process would find the files. Each launch measures:

| Step | What it covers |
|---|---|
| `manager registry` | reading the account list (`AccountsRegistry`) |
| `manager backupExclusion` | keeping the account data out of backups (`AccountsBackupExclusion`) |
| `manager credentials` | the check of the stored account's credentials (`AccountsCredentials`) |
| `manager cleanup` | discarding legacy accounts, retrying cut-short sign-outs, removing orphaned credentials and data folders (`AccountsCleanup`) |
| `manager total` | the whole `AccountManager` initializer, synchronous, as `AppAccounts.make()` runs it on the main actor |
| `client credentials` | `client(for:)`: the client's own read of the credentials |
| `open database` | `LiveAccounts.openInBackground`: opening and migrating the database on its own queue (`OpenDatabase`) |
| `first Today list` | from subscribing to `todayRows()` until the first value arrives |

Scenarios, 30 launches each:

- **clean launch**: a stored account with nothing left over.
- **launch with 3 left-over accounts**: before each launch, 3 data folders of accounts that are not on the list. Each folder holds a 4 MB database, a 1 MB WAL, a 32 KB SHM and 300 cached avatars of 4 KB, and the account's two credentials are in the Keychain. This is what an interrupted sign-out or a late write after it leaves behind.
- **first launch without an account**: an empty folder.

p50 and p95 are nearest-rank over the 30 launches of one run.

### Results

Clean launch, 2 runs. Run 1: load average 5.4 → 4.9. Run 2: load average 2.6 → 2.7. Both on the working tree of `e2adea2e`. After these runs only test lines were rewrapped, with no change in behaviour.

| Step | Run 1 p50 / p95 | Run 2 p50 / p95 |
|---|---|---|
| manager registry | 0.256 / 0.538 ms | 0.277 / 1.694 ms |
| manager backupExclusion | 0.047 / 0.103 ms | 0.046 / 0.133 ms |
| manager credentials (fake) | 0.018 / 0.051 ms | 0.017 / 0.036 ms |
| manager cleanup | 0.102 / 0.171 ms | 0.100 / 0.179 ms |
| **manager total** | **0.521 / 0.877 ms** | **0.564 / 2.008 ms** |
| client credentials (fake) | 0.042 / 0.075 ms | 0.042 / 0.071 ms |
| open database | 6.075 / 6.831 ms | 5.612 / 7.216 ms |
| first Today list (572 tasks) | 16.934 / 18.482 ms | 18.702 / 24.116 ms |

Launch with 3 left-over accounts, 1 run, load average 4.7 → 4.8:

| Step | p50 / p95 |
|---|---|
| manager registry | 0.376 / 1.336 ms |
| manager backupExclusion | 0.052 / 0.063 ms |
| manager credentials (fake) | 0.020 / 0.022 ms |
| manager cleanup | **56.941 / 59.619 ms** |
| **manager total** | **57.448 / 60.148 ms** |
| client credentials (fake) | 0.085 / 0.104 ms |
| open database | 6.308 / 7.123 ms |
| first Today list (572 tasks) | 15.443 / 16.305 ms |

First launch without an account, 1 run, load average 4.8 → 4.7: manager total 0.047 / 0.117 ms. Each step stays under 0.03 ms at p95.

The fake credential store recorded the following calls per launch. A system Keychain call may have different costs and internal behaviour.

| Scenario | Reads | Lists | Deletes | Writes |
|---|---|---|---|---|
| clean launch | 4 | 1 | 0 | 0 |
| launch with 3 left-over accounts | 4 | 1 | 6 | 0 |
| first launch without an account | 0 | 1 | 0 | 0 |

In every left-over launch, the left-over folders and credentials were gone before the account opened. Every first list held only the stored account's tasks.

### Findings (launch)

- **The account steps were a small part of this synthetic launch.** On a clean launch, the `AccountManager` initializer takes about 0.5 ms here (p95 up to 2 ms). Opening the database (about 6 ms, off the main thread) and the first Today list (about 17–19 ms) take most of the time. Opening the database is already off the main thread (`openInBackground`), and the database work was R6's subject.
- **The clean-up is cheap unless there is something to clean.** With 3 left-over accounts of about 6 MB each, it takes about 57 ms. That time is spent synchronously in `AppAccounts.make()` on the main actor before the first window. It happens only after an interrupted sign-out or a late write, and only once: the next launch finds nothing. **It was not moved.** The clean-up deletes the credentials and data of accounts that are signed out, and it finishes sign-outs that were cut short. Deferring it would leave those credentials and files in place while the new session runs. It would also race a sign-in that creates its folder at the same moment. That trade is a security decision, and the measurement does not justify it.
- **The Keychain is read twice for the same account.** `checkCurrentAccount()` reads the account's two credentials, and `client(for:)` reads them again through `AccountAuth`. That is 4 reads where 2 would do. With the fake this costs 0.04 ms. On a device the cost of a Keychain read is unknown here. **Not changed:** removing the second read would mean handing the read credentials from the check to `AccountAuth`, which changes how `AccountAuth` gets its token. That change is only worth its risk if a native trace shows that `AccountsCredentials` matters.
- **Nothing of a previous account shows.** The first list comes from the account that the registry names. In the left-over scenario, it never contained another account's tasks, and the other accounts' files were gone before the database opened.

## Part 2: Undo memory

### Workload

`UndoRetentionMeasurementTests` uses one `LiveRepository` on a SQLite file store (`LiveRepository.openStore`) and the fake server. It has two windows, each with its own `UndoCoordinator`, and each window keeps an undo stack. Like the app's stacks (`UndoToast`, `NativeUndoRegistrar`), a window's stack holds command IDs, not commands.

- 20 tasks, 10 per window, each with a 48 KB note (49,152 UTF-8 bytes). The limit for one encoded JSON value is 65,536 bytes including quotes and escapes.
- **Edits, offline:** the windows take turns, 500 note edits each, 1,000 in total. The old value is the stored task, read again, as the detail view reads it. The new value is a new synthetic text. The edits go through the window's `UndoCoordinator`, as `TaskDetailModel.commitNotes()` does once per commit of the notes field.
- **Sync:** the outbox is flushed.
- **Undo and redo:** each window undoes its newest 100 steps and then redoes 50. The test checks the stored notes after each block, and the server's notes after the next sync.
- **Repeats:** every edit, including the undone ones, is delivered again with its own copy of the notes. Nothing may be written or sent again.

After each phase, the test records:

- **text:** the UTF-8 bytes of all titles, notes and comments that the history (`log`, including carried commands) holds, summed over its entries.
- **distinct text:** the same, but a string whose storage several entries share counts once. This estimates the distinct UTF-8 payload on this host. It excludes allocator overhead and depends on Swift's string representation.
- **footprint:** the test process's physical footprint (`proc_pid_rusage`, `ri_phys_footprint`, the figure Xcode's memory gauge shows), above its value at the start. It is this host's, in a Debug test process.

### Results

Same test (`d87def8f`), same workload. Before: the repository of `d87def8f`, 2 runs, load average 4.2 → 3.6. After: `73c0c73e`, 2 runs, load average 3.5 → 3.5. Ranges are over the runs. The text figures were identical in every run.

| Phase | History entries | Text | Distinct text, before | Distinct text, after |
|---|---|---|---|---|
| after 1,000 edits, offline | 1,000 | 98,304,000 B | 98,304,000 B | **50,135,040 B** |
| after sync | 1,000 | 98,304,000 B | 98,304,000 B | **50,135,040 B** |
| after undo and redo | 1,300 | 127,795,200 B | 98,304,000 B | **50,135,040 B** |
| after repeating every edit | 1,300 | 127,795,200 B | 98,304,000 B | **50,135,040 B** |

| Phase | Footprint, before | Footprint, after |
|---|---|---|
| after 1,000 edits, offline | +140.3 – +142.2 MB | **+77.4 – +80.4 MB** |
| after sync | +317.9 – +320.3 MB | +254.1 – +256.8 MB |
| after undo and redo, offline | +318.6 – +320.6 MB | +254.1 – +257.0 MB |
| after undo and redo, synced | +330.1 – +332.1 MB | +265.6 – +268.5 MB |
| after repeating every edit | +330.1 – +332.1 MB | +265.6 – +268.5 MB |
| after the repository was released | +330.1 – +332.1 MB | +265.6 – +268.5 MB |

| | Before | After |
|---|---|---|
| note edit through the window's coordinator, p50 / p95 | 2.520–2.604 / 9.637–10.201 ms | 2.520–2.843 / 9.757–10.766 ms |

An earlier version of the test kept whole commands on the window stacks (`a88618be`, 2 runs). It gave the same text figures as "before" and footprints of +142.1 / +142.5 MB after the edits. The app's stacks never held commands. The test was changed in `d87def8f` so that only the repository holds the texts.

### Findings (undo memory)

- **Growth confirmed.** The history grows linearly with note edits and keeps every entry until the repository closes, which is the end of the account session. Before the change, each edit kept two copies of a note: the new text, and the old text that the editor had read freshly from the store. Undo and redo entries add nothing distinct, because an inverse reuses the original command's strings. 1,000 edits of 48 KB notes kept 98.3 MB of text.
- **After the change, each edit keeps one copy:** the new text, plus one copy of each task's first old text. Here that is (1,000 + 20) × 49,152 = 50,135,040 bytes, 49 % less. The footprint after the offline edits falls by about 62 MB (44 %). It stays about 64 MB lower through every later phase. The edit's time shows no measurable change. The difference is inside the spread between runs, and comparing the bytes costs one `memcmp` of the note.
- **Repeats and undo are unaffected.** In both states and both windows: every repeat after sync returned without writing or sending; undo and redo restored the exact notes offline and after sync; and the server ended with the same notes as the store.
- **The footprint after sync is mostly the test's fake server.** The history's text does not change in that phase, while the footprint rises by about 177 MB in both states. The fake server keeps every sync call it received, with each op's value (`FakeServer.syncCalls`). The footprint also does not fall after the repository is released, because the allocator keeps its pages. Read the footprint as a high-water mark for this process. The distinct text is the exact figure.
- **No limit was set.** The window's native undo stack has no `levelsOfUndo`, so the undo that the app offers in each window goes back without a bound for the account session. The repository's history is also what `isPerformed` checks for duplicates, also after sync. Dropping entries would therefore either take away undo that a window still offers, or let a repeated command run again. A bound would first need the windows to limit their own stacks (an owner and UX decision). Then the repository would have to keep the IDs of the commands it drops as receipts for duplicate detection, without their payloads. Without that bound, splitting payloads from receipts saves nothing, so it was not done.

## Tests

- `LaunchPathMeasurementTests`: the launch steps in order, the Keychain calls, the first list, and left-over accounts removed before the account opens.
- `UndoRetentionMeasurementTests`: two windows, offline, after sync, undo, redo and repeats.
- `LoggedNotesTests`:
  - Byte comparison, including NFC against NFD and a bridged `NSString`.
  - One copy of a note across edits, with undo and redo writing the exact bytes offline and after sync. Repeats after sync send nothing.
  - Canonically equal notes keep their own bytes for undo.
  - An undo whose write fails stays possible, and its retry, the further undos and a redo write the exact bytes.
  - Each test runs on both store kinds.
- Mutation checks while writing the change: without the shared storage, the SQLite case of the sharing test fails. With `==` in place of the byte comparison, the NFC/NFD test fails.

## Caveats

- Debug build only, on one host. The Keychain is a fake: its times say nothing about a device. Its call counts do carry over.
- The footprint includes everything in the test process: the fake server, the GRDB pool and the allocator's retained pages. Compare footprints only between runs of the same test.
- The launch figures are for one account with the audit's large data set. A launch with several accounts (`allowsMultipleAccounts`) was not measured.
- Two runs per state. The p95 of the first Today list varies by about 6 ms between runs of the same code.

## Limits

- The history still grows with every note edit, by one copy of the new note, for the account session. A user who commits a 10 KB note 1,000 times in one session keeps about 10 MB of note text. Before this change it was about 20 MB.
- Sharing works when an edit's old notes are byte for byte the text that the task's newest logged command wrote. Notes that another device changed in between, or old notes that came from somewhere other than the store, keep their own copy, as before.
- Only notes are shared. Titles are small, and comments are not edited in place.

## Handoff

Use the following checks on a native build to complement the package measurements.

- **Keychain cost:** record the `AccountsCredentials` intervals in an Instruments trace of a Release launch on an iPhone and a Mac. If they matter, read the credentials once and hand them to `AccountAuth`.
- **Launch split:** in the same trace, record `LaunchToFirstList` and `LaunchAccounts` with the new `AccountsRegistry`, `AccountsBackupExclusion`, `AccountsCleanup` and `OpenDatabase` intervals. Also run `LaunchTests` (unchanged).
- **Long Mac session:** use the Allocations instrument on a Mac with two windows and repeated commits of a large note. This confirms the one copy per edit with the editor's real strings, which may be bridged `NSString`s.
- **Undo depth:** the owner decides whether the native undo stacks get a bound. That decision comes before any bound on the history.

## Memory while opening a list with long notes

On 22 December 2026 the Assigned to Me test opened a fresh SQLite account with 1,000 synthetic tasks, each with a 64 KiB ASCII note. Each run measured the change in the Mac test process's physical footprint from just before subscription until it held the first list. The measurements exclude seeding and opening the database.

| Read | UTF-8 bytes of notes in the result | Footprint change in MiB, three separate processes | Median |
| --- | ---: | --- | ---: |
| Full tasks | 65,536,000 | 78.5, 78.5, 77.5 | 78.5 |
| List rows | 1,001,000 | 4.0, 4.0, 3.9 | 4.0 |

The ordinary Assigned to Me, label and planned lists load at most 1,001 SQLite characters per plaintext note and omit the location. Detail and undo still use the full task. The live combined Assigned to Me list keeps its full read so the account check can detect encrypted notes. Inactive servers already check the entire account separately.

From the repository root, run each mode in its own process. The test asserts the byte counts. The footprint depends on the allocator, build and host and has no pass threshold. It measures the first result of one list, not peak memory or long-term use.

```sh
swift test --package-path Packages/OpenTodoKit --filter LiveRowPayloadTests
for mode in full rows rows full full rows; do
    DAYLINE_LIST_MEMORY="$mode" swift test --package-path Packages/OpenTodoKit --skip-build --filter LiveRowPayloadTests.assignedPayload
done
```
