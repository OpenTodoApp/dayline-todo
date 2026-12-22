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

## Known limitations

- **Watch compatibility.** The [current Watch and iPhone apps](watch-lists.md) check the occurrence date shown before completing a repeating task. A queued change from an older Watch, an older iPhone receiver or a row without a due date can still rely on the tap time alone. That check can miss a series that advanced shortly before delivery.
- Completing and skipping need a connection.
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

The widget marks repeating series as unavailable for completion. The intake refuses an old widget command even if the series has advanced to another day. See `ExtensionIntakeTests` and the shared Today publisher tests. A paired Watch remains to be tested.
