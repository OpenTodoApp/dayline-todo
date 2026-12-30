# Quick Add recognition in 1.1

Refs [#42](https://github.com/OpenTodoApp/dayline-todo/issues/42). This covers what the device reads in Quick Add's line, in the app's 16 languages, and the parts of keyboard use that package tests can check. How the parsers work together is in [architecture.md](architecture.md#quick-add-recognition-and-settings).

Server recognition and Siri are not part of this pass. The Mac's Quick Entry panel uses the same model, so it reads lines the same way; its window was not tested. Task detail's date suggestion and the Watch's dictation share the rules for dates and times, so those changes reach them too.

## What is read

| Words | English | German |
| --- | --- | --- |
| Date | `today`, `tomorrow`, `Friday`, `in 3 days`, `Dec 24` | `heute`, `morgen`, `Freitag`, `in 3 Tagen`, `24.12.` |
| Deadline | `by Jan 21`, `deadline Friday` | `bis 21. Januar`, `Frist Freitag` |
| Time | `3pm`, `at 9`, `15:00`, `at noon` | `15 Uhr`, `um 9`, `15:00`, `mittags` |
| Repeat | `every Monday`, `every 2 weeks` | `jeden Montag`, `alle 2 Wochen` |
| Priority | `p1` to `p4` | `p1` to `p4` |
| Project | `#Home`, `#Home/Trips`, `#/Trips` | The same |
| Label | `@Phone` | The same |

Quick Add reads a deadline separately from the scheduled date. In `Send report tomorrow by Friday`, tomorrow schedules the task and Friday is its deadline. Tapping a recognised deadline opens the same picker as in task details. Choosing a day consumes the recognised deadline words, leaving the scheduled date alone. This includes the recognised day itself, so a later server answer cannot change it. If those words are the whole title they stay as plain text. Removing the deadline with × or No Deadline keeps `by Friday` in the title. The server can confirm or supply the deadline when server recognition is on.

Deadlines have no time field. The device keeps the time immediately after a deadline as title text, including a part of the day such as `morning at 9` or `früh um 9`. In `Report tomorrow at 9 by Friday at 5pm`, the schedule stays at 09:00 tomorrow and `at 5pm` stays in the title. An explicit schedule from the server still takes precedence. A repeat rule still takes its own end date.

## Other app languages

The device also reads common expressions in the selected app language. This includes Arabic, French, Hindi, Italian, Japanese, Korean, Dutch, Polish, Brazilian Portuguese, Russian, Spanish, Turkish, Simplified Chinese and Traditional Chinese. Each Quick Add help table shows examples in that language. English and German remain available for more complex rules. The vocabulary covers today, tomorrow, the day after tomorrow, named weekdays, dates with month names, offsets in days, clock times, date-only deadlines and simple daily, weekly, monthly or weekday rules. It does not try to translate arbitrary text or detect the language of each line.

Quoted words, web addresses, projects and labels keep their original spelling. The tests check the title left after removing the recognised words, including Japanese and Chinese lines without spaces. A deadline alone stays in the text on surfaces that suggest only a scheduled date, including Watch dictation, task details and Ramble. Ramble can still use the deadline to distinguish two actions. An explicit server interpretation of the same words takes precedence when server recognition is enabled.

## Fixed in this pass

| Before | Now |
| --- | --- |
| Words in “typographic”, „German“, «angle» or single quotes were read | They stay in the title, like words in straight quotes |
| `tom.o'brien@…`, `tom%sales@…`, `www.…/tomorrow`, `example.com/p1` and `message://tomorrow` were partly read | Mail addresses and links stay whole |
| `Today's menu`, `monday.com`, `jeden Morgen`, `am Morgen`, `guten Morgen` and `✅ Do laundry` set a date | They stay text |
| `Treffen um 12 am Montag` became midnight, `Kapitel 3 am Montag` 03:00 | `am` belongs to the German day. `10 am Monday` is still a morning |
| `halb 9 Uhr` became 9:00, `quarter to 3pm` 15:00 | The date is read, the time stays in the title |
| `❤️tomorrow` was not read | An emoji separates words like a space |
| `#Home Office` chose the project Home and left "Office" in the title | The longest name that fits is read, with its emoji and punctuation: `#🏡 Home Office`, `#R&D`, `@Q&A` |
| Some suggestions were not read back as the project they were offered for | Every suggestion names one project. A shared name gets a path: `Home/Trips`, or `/Trips` at the top level |
| A name shared with a view-only project was suggested without its path | It gets the path. The view-only project itself is not suggested |
| Names were suggested in quotes and while another workspace was shown | No suggestions there |
| `tomorrow morning at 8`, `morgen früh um 8`, `heute Abend um 19:00` stayed text, date included | The clock time counts, and the part of the day leaves the title with it. See [the rule](#part-of-the-day-and-clock-time) |
| `tomorrow morning at 9` left "morning" in the title | All its words are read |
| After × or a choice by hand, the same words stayed text even when deleted and typed again | Typed again, they are read |
| A choice by hand also held words that are only part of another word: `p1` because of `p10` | Only whole words are held |

A lone `#` or `@` no longer shows "no project" or "no label".

## Part of the day and clock time

The owner decided that a part of the day beside a clock time describes it when both agree. The exact clock time is used. The order does not matter, and other words can stand between them: `Morgen früh Zahnarzt um 8` is saved as "Zahnarzt", due tomorrow at 08:00. Quick Add, the date suggestion in task detail and the Watch's dictation share this rule.

| Part of the day | Alone | Agrees with |
| --- | --- | --- |
| `morning`, `morgens`, `früh` | 09:00 | 00:00 to 11:59 |
| `Vormittag`, `vormittags` | 10:00 | 06:00 to 11:59 |
| `Mittag`, `mittags` | 12:00 | 11:00 to 14:59 |
| `afternoon`, `Nachmittag`, `nachmittags` | 15:00 | 12:00 to 18:59 |
| `evening`, `Abend`, `abends` | 18:00 | 17:00 to 23:59 |
| `night`, `Nacht`, `nachts` | 21:00 | 18:00 to 05:59, after midnight only without a day or repeat rule |

`noon` and `midday` are clock times: 12:00.

These are still two times, so neither the date nor the time is read:

- The clock time is outside the part of the day: `tomorrow morning at 8pm`, `morgen früh um 20 Uhr`.
- "And" or "or" stands right before the second one: `morgens und um 11 Uhr`, `tomorrow morning or at 10`.
- Two clock times differ: `tomorrow morning at 8 or 9am`.

## Rules that did not change

- Contradictions stay text: `tomorrow or Friday`, `p1 p2`, `tomorrow morning at 8pm`.
- Words in quotes and links are not read, so a quoted time contradicts nothing.
- × on a chip and a choice by hand keep the words in the title while they stay in the line.
- Add and Return read the last text on the device first, without waiting for the pause in typing.
- A project the user may only view is not applied. Its words stay in the title, with a hint.
- With recognition on this device only, typing, suggestions, chips and saving send no parse request.

## Limits

Nothing is lost in these cases: the words stay in the title. The date can be set with the chip.

| Typed | Why |
| --- | --- |
| `tomorrow evening at 8`, `heute Abend um 8`, `tomorrow afternoon at 3` | `at 8` is 08:00 and `at 3` is 03:00 everywhere, so they contradict the evening and the afternoon. `8pm`, `20:00` and `20 Uhr` are read |
| `Friday night at 1am`, `morgen Nacht um 1 Uhr` | It can be that day or the next. `nachts um 2` without a day is read |
| `Friday, Dec 11`, `Freitag, 11. Dezember`, `Fr 11.12.` | Weekday and date count as two dates |
| `8.30 Uhr`, `halb 9`, `Viertel nach 8`, `quarter to 3` | Not read as times. The date beside them is, and so is a part of the day: `morgen früh um halb 9` is 09:00, with "um halb 9" in the title |
| `every morning`, `jeden Abend`, `jeden 2. Dienstag`, `jeden 1.`, `heute Morgen` | Not known |
| `today today`, `p1 p1` | The same option twice |
| Two top-level projects with the same name | Ambiguous. Choose one with the chip |
| A project or label whose name looks like a mail address or link | Not read after `#` or `@` |

Other behaviour to know:

- `on` and `am` before a date, and commas around it, stay in the title. `Call Anna on Friday` is saved as "Call Anna on". The German `bis` introduces a deadline or ends a repeat rule.
- `früh` is read only right after a day: `morgen um 8 Uhr früh` is tomorrow at 08:00, with "früh" in the title.
- Short weekdays are dates, as in Todoist: `Buy sun cream` is due on Sunday. × puts the word back.
- Suggestions end at a space inside a name. The whole name is still read when typed out.

The first row is the one worth a follow-up. Reading `heute Abend um 8` as 20:00 would guess the hour instead of using the exact time, so it needs a decision first.

## Tests

Run in `Packages/OpenTodoKit`:

```sh
swift test --filter 'QuickAdd|LocalDuePhrase|WatchDictation|TitleWhenSuggestion'
```

| Suite | Covers |
| --- | --- |
| `QuickAddLookalikeTests` (new) | Quotes, mail addresses, links, emoji, words that are no dates, German `am`, whole names, suggestions read back |
| `QuickAddTypedLineTests` (new) | Key by key: × and typing again, choices by hand, contradictions, the last key with Return, chosen suggestions, lost access |
| `LocalQuickAddParserTests`, `QuickAddGoldPhraseTests` | The phrases in Quick Add; a part of the day beside a clock time, also in a series |
| `QuickAddParserWiringTests` | No parse request while typing at every key, clearing, choosing by hand and saving |
| `QuickAddWorkspaceDraftTests` | No suggestions from another workspace |
| `QuickAddDestinationRetryTests`, `QuickAddRecognitionTests` | Projects that were archived, deleted or became view-only; deleted labels |
| `LocalDuePhraseTests` | The shared rules for dates and times, with the parts of the day that agree with a clock time and those that contradict it |
| `WatchDictationTests`, `TitleWhenSuggestionTests` | The same rule on the Watch and in task detail |

All names, addresses and projects in the tests are invented.

## Still to check on devices

- Smart punctuation and autocorrection of the real keyboards, English and German.
- Return, Tab, the arrow keys and Escape with suggestions open, on a hardware keyboard with iPad and on the Mac.
- VoiceOver: chips, × and suggestions.
- German and other input methods that mark text while typing.
