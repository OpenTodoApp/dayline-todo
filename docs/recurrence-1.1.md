# Repeating tasks in 1.1

Refs [#10](https://github.com/OpenTodoApp/dayline-todo/issues/10). How Dayline completes, skips and undoes an occurrence when clocks change, dates differ or an answer is lost. The server's rules and their sources are in the [server contract](server-contract.md#repeating-tasks-complete-skip-reopen-and-reschedule-d9).

## How an occurrence is identified

Every completion and skip names the date the screen showed. The server plans the next date; Dayline never works one out. The operation ID stays on the device: the occurrence routes take no request key, so the date and the completion time are what identify a repeat on the server.

## Dates and clock changes

| Case | Result |
| --- | --- |
| Due time in the hour that is left out in spring | The first moment after the gap |
| Due time in the hour that comes twice in autumn | The first of the two |
| All-day occurrence on either day | Reminders count from 09:00 local time |
| Series moved to a free date, or an undo, onto such a day | The wall time and zone stay, relative reminders are set again |
| Device already on the next day, or still on the day before | The occurrence keeps the date shown |
| Rule that repeats after completion | The server counts from its own date, not the device's |

## When the answer is lost

The client repeats a timed-out request itself. The server refuses the repeat, and Dayline pulls and looks for what the first request wrote:

- the record of that date with this completion time
- the series completed at this time, for its last occurrence
- the series moved on by the server without a record, for a skip. With a rule that repeats after completion the new date can be earlier.

If the pull fails too, the action stays open for Retry. Retry pulls before it sends:

| What the pull shows | Retry |
| --- | --- |
| The first request was applied | Counts as done, with Undo. Nothing is sent |
| Due date and completion are unchanged | Sends the same date and completion time |
| Anything else, such as an undo or a completion on another device | Sends nothing. The list shows the current state |

A new tap on the same occurrence, and a redo, find the earlier result the same way. While one window completes or skips an occurrence, another window's tap on it is dropped.

## Undo

Undo restores the series' dates, and its completion if the action ended it. The record that the action created goes to the Trash.

| Changed on another device since | Undo |
| --- | --- |
| Next occurrence completed after a skip here | Goes back. The other completion stays, and the server steps over its date |
| The same completion already undone | Writes nothing |
| Series ended after a skip here | Refused, with a message |

## Split series

Dayline doesn't split a series. It acts on one piece at a time: the last occurrence of an earlier piece ends that piece only, and a repair never takes a date of the piece that follows.

A later piece can end up on a date that an earlier piece has already used, for example when two devices change them at the same time. After the next pull it moves to its own next free date. This also applies to the last date of an earlier piece, which ends without a record. The earlier piece stays as it is.

## Encrypted accounts

Refs [#81](https://github.com/OpenTodoApp/dayline-todo/issues/81). An unlocked encrypted account completes, skips, undoes and repairs its personal repeating tasks as described above. The differences come from what the server can't read. For tasks in shared projects Dayline [asks first](#shared-projects-of-an-encrypted-account).

**What is sent.** A completion or skip names the task ID, the date and the completion time, and reading dates for a repair names the task ID and two dates. Neither carries a title, note or other content. Undo and repair are ordinary changes that go through the encrypted transport.

**Which session.** These requests use the account's open session. Before each one Dayline reads the profile again and checks the user, the encryption setting, the key and its version. For a completion or skip it also checks the server version. A locked or closed session sends nothing. If the account is locked while a request is under way, the answer is thrown away, and Retry looks for the result first.

**Text of the record.** A ciphertext belongs to one task ID, so the server leaves title and notes out of the record it writes ([upstream, version 1.25.1](https://github.com/OpenTodoApp/OpenTodo/blob/v1.25.1/docs/e2ee.md)). After the pull Dayline copies both from the series and encrypts them for the record. Until that change is sent, other devices show the record without a title. A note document arrives as its plain text. A note that would be too large once encrypted is left out.

| Case | Result |
| --- | --- |
| Series in a shared project | Dayline asks before setting, changing or removing a rule, moving the whole series, or [completing, skipping or undoing an occurrence](#shared-projects-of-an-encrypted-account). Repair and changes that would also update separate open occurrences remain unavailable |
| Series with a location, an app link (`origin`), a requester, calendar extras or text in a custom field or appended note | Complete and Skip are refused. Upstream documents only title and notes as left out. If the server copied another ciphertext, no device could open it, and Dayline's sync would stop |
| Server older than 1.25.1, or of unknown version | Complete and Skip are refused with the version needed. Older servers were not checked |
| Undo of a series or record with relative or deadline reminders | Refused as a whole. The encrypted transport doesn't write reminders yet |
| Repair of a series with such reminders | Writes nothing and tries again after the next pull |
| Undo while the encrypted transport doesn't write `skipped` | The record goes to the Trash and stays listed there. Upstream's marker would hide it |
| Undo that has to restore or clear `skipped` on a record that existed before | Refused |

### Shared projects of an encrypted account

Shared projects are never encrypted, and an occurrence action changes the task for every member. Dayline therefore asks before each Complete, Skip and Undo, and again for a redo or a Retry that has to send. No answer covers a later action.

**What the question shows.** The project, the task's title and note, the date, the repeat rule and, for a rotation, that the server can assign the task to another member. The server plans the next date and the next assignee, so Dayline can't show either.

**What the answer covers.** One action on one date, for this account, project, owner and unlocked session. After the answer Dayline completes a sync, which brings the current members and the current task. It then compares them with what was shown, and once more right before the request leaves. If the task, its project, the owner or the session changed, nothing is sent. The request is the same as for a personal task and has no content.

**Text of the record.** Upstream documents that the server leaves title and notes out of the records it writes for encrypted accounts, but not whether that includes shared projects. The record decides: if it arrives with a title, Dayline leaves it alone. If it has none, Dayline adds the title and note that were shown, unencrypted like everything in the project. It does this only in the same unlocked session, for the record of its own action, and if the task still has that text.

| Case | Result |
| --- | --- |
| The question is declined or closed | Nothing is sent |
| Viewer, or a role that isn't known | Refused without a question |
| Rule that can't be shown, a task with an encrypted value, or a series on a date that already has a record | Refused without a question |
| Answer lost | Retry and a new tap look for the result first. If the first request was applied, they count as done without a question. Otherwise Dayline asks again |
| Undo | Asks, then writes the earlier dates back and moves the record to the Trash. Refused if the project or owner changed, or if it would restore an assignee who left the project |
| Watch, notifications and other places without a window | Refused, because nobody can be asked |
| Repair after a pull | Never done in a shared project |

## Known limitations

- **Watch compatibility.** The [current Watch and iPhone apps](watch-lists.md) check the occurrence date shown before completing a repeating task. A queued change from an older Watch, an older iPhone receiver or a row without a due date can still rely on the tap time alone. That check can miss a series that advanced shortly before delivery.
- Completing and skipping need a connection.
- In a shared project of an encrypted account, a blocked upload also blocks Complete and Skip, because the sync after the answer has to finish. The question may already have been answered then.
- If such an account is locked before the record arrives, the record stays without a title when the server left it out. Dayline remembers the approval only for that session.
- An unanswered action on iPhone, iPad and Mac is remembered until the app quits. After that, a repeat on the old date is still refused by the server, but Dayline can't tell that its own request was the reason, and offers no Undo.
- Retry also sends nothing if only the due time was changed since. Tap again to complete it.
- A skip by another client through the server's API looks the same as one's own lost skip and counts as done.
- Undo writes the earlier dates back even if someone changed them after the action.
- A series or piece with no free date left stays on its recorded date. So does one whose next free date is more than 1,464 days (four years) later, such as `every 5 years` or any series more than four years overdue.
- An earlier piece also stays if a later piece was moved to before the split and its dates come up in an earlier range than the earlier piece's own next date.
- A repair can replace a date that another device set while the repair was reading. It notices that change only if a pull brings it or the new date is in a range read afterwards.

### How far a repair looks ahead

The server answers at most 366 days per request. The first request starts one day after the recorded date, so all 366 days can contain a free date, including the next yearly occurrence across February 29. A yearly task due on February 29 moves to February 28 in common years, which is within the range too.

If that range lists no date to come, the repair reads the next 366 days, up to four ranges in total. `every 2 years` needs two, or four if its next date is recorded too. The dates always come from the server, which applies the end condition and leaves out recorded dates in every range.

| During the search | Repair |
| --- | --- |
| A free date of the series itself | Moves there and reads no further |
| Only dates of a later piece | Stops, this piece has ended |
| The series was edited here, or a range shows it on another date | Stops and writes nothing |
| A request fails or the repair is cancelled | Writes nothing. A later pull starts over |
| Four ranges without a free date | Writes nothing. Pulls don't ask again until the due date changes or the app restarts. Complete and Skip do |

## Verification

The regression tests simulate the documented routes. `LiveSeriesRepairTests` covers the ranges after the first one, with a failed request, an edit, a move on another device and a cancellation in between. The second range also passed on OpenTodo 1.25.1. Ranges three and four have scripted coverage. `LiveOccurrenceBoundaryTests` also moves a piece of a split series onto both clock changes, loses the answer to its completion, retries and undoes it. The [loopback test](../scripts/qa/multi_server_loopback.py) checks split weekly and biennial series and an annual series on two disposable OpenTodo 1.25.1 servers. It finishes the earlier piece through the server and checks that a pull repairs the later piece before anyone uses Complete. It drops a response after the server commits, checks the next date on a second replica, retries the original action, checks the request count and log, and syncs Undo. See the [results](1.1-verification.md#retry-after-a-series-split).

```sh
python3 scripts/qa/multi_server_loopback.py "$OPENTODO_1251" --recurrence
```

The same run sets server A to Pacific/Kiritimati and the phone repository to Pacific/Honolulu, exactly one calendar day apart. For a second series due in the future, Skip and Complete each move to two days after the server’s date. The test checks the date and Undo on a second replica. The server process and repository use explicit time zones and leave the Mac settings alone.

For encrypted accounts, `LiveEncryptedOccurrenceTests` covers completed and skipped occurrences, a skipped habit, the end of a series, undo and redo, lost answers, a lock before and during a request, repair, the Watch path and each refusal in the table above. `EncryptedAccountSessionTests` covers the checks of the session around a request. The simulated server leaves title and notes out as upstream documents. These tests have not been run yet, and no encrypted account on a real 1.25.1 server was used. Before release, check there which fields a record carries, that a record of an Inbox task has a `project_id` (without one Dayline can't tell that it is personal, so it refuses Undo and leaves the text out), and that a series with a location is safe to allow.

For shared projects, `LiveSharedOccurrenceApprovalTests` covers the question, a declined answer, changes to the task, owner, role and session while it is open, lost requests and lost answers, the record's text, undo and redo. `SharedDisclosurePromptTests` covers what the sheet gets. These tests haven't been run yet either. Before release, check on a real 1.25.1 server whether a record in a shared project arrives with its title and `project_id`. Without a `project_id` Dayline leaves the text out and refuses Undo.

The widget marks repeating series as unavailable for completion. The intake refuses an old widget command even if the series has advanced to another day. See `ExtensionIntakeTests` and the shared Today publisher tests. A paired Watch remains to be tested.
