# Quick Add recognition in 1.1

Refs [#42](https://github.com/OpenTodoApp/dayline-todo/issues/42). This covers what the device reads in Quick Add's line, in English and German, and the parts of keyboard use that package tests can check. How the parsers work together is in [architecture.md](architecture.md#quick-add-recognition-and-settings).

Server recognition and Siri are not part of this pass. The Mac's Quick Entry panel uses the same model, so it reads lines the same way; its window was not tested. Task detail's date suggestion and the Watch's dictation share the rules for dates and times, so those changes reach them too.

## What is read

| Words | English | German |
| --- | --- | --- |
| Date | `today`, `tomorrow`, `Friday`, `in 3 days`, `Dec 24` | `heute`, `morgen`, `Freitag`, `in 3 Tagen`, `24.12.` |
| Time | `3pm`, `at 9`, `15:00`, `at noon` | `15 Uhr`, `um 9`, `15:00`, `mittags` |
| Repeat | `every Monday`, `every 2 weeks` | `jeden Montag`, `alle 2 Wochen` |
| Priority | `p1` to `p4` | `p1` to `p4` |
| Project | `#Home`, `#Home/Trips`, `#/Trips` | The same |
| Label | `@Phone` | The same |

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
| After × or a choice by hand, the same words stayed text even when deleted and typed again | Typed again, they are read |
| A choice by hand also held words that are only part of another word: `p1` because of `p10` | Only whole words are held |

A lone `#` or `@` no longer shows "no project" or "no label".

## Rules that did not change

- Contradictions stay text: `tomorrow or Friday`, `p1 p2`.
- × on a chip and a choice by hand keep the words in the title while they stay in the line.
- Add and Return read the last text on the device first, without waiting for the pause in typing.
- A project the user may only view is not applied. Its words stay in the title, with a hint.
- With recognition on this device only, typing, suggestions, chips and saving send no parse request.

## Limits

Nothing is lost in these cases: the words stay in the title. The date can be set with the chip.

| Typed | Why |
| --- | --- |
| `tomorrow morning at 8`, `morgen früh um 8`, `heute Abend um 19:00` | Part of the day and clock time count as two times, so neither the date nor the time is read |
| `Friday, Dec 11`, `Freitag, 11. Dezember`, `Fr 11.12.` | Weekday and date count as two dates |
| `8.30 Uhr`, `halb 9`, `Viertel nach 8`, `quarter to 3` | Not read as times. The date beside them is |
| `every morning`, `jeden Abend`, `jeden 2. Dienstag`, `jeden 1.`, `heute Morgen` | Not known |
| `today today`, `p1 p1` | The same option twice |
| Two top-level projects with the same name | Ambiguous. Choose one with the chip |
| A project or label whose name looks like a mail address or link | Not read after `#` or `@` |

Other behaviour to know:

- `on`, `am` and `bis` before a date, and commas around it, stay in the title: `Call Anna on Friday` is saved as "Call Anna on".
- Short weekdays are dates, as in Todoist: `Buy sun cream` is due on Sunday. × puts the word back.
- Suggestions end at a space inside a name. The whole name is still read when typed out.

The first row is the one worth a follow-up. Reading "morning" as a hint for the clock time would change the rule for contradictions, so it needs a decision first.

## Tests

Run in `Packages/OpenTodoKit`:

```sh
swift test --filter 'QuickAdd|LocalDuePhrase|WatchDictation'
```

| Suite | Covers |
| --- | --- |
| `QuickAddLookalikeTests` (new) | Quotes, mail addresses, links, emoji, words that are no dates, German `am`, whole names, suggestions read back |
| `QuickAddTypedLineTests` (new) | Key by key: × and typing again, choices by hand, contradictions, the last key with Return, chosen suggestions, lost access |
| `QuickAddParserWiringTests` | No parse request while typing at every key, clearing, choosing by hand and saving |
| `QuickAddWorkspaceDraftTests` | No suggestions from another workspace |
| `QuickAddDestinationRetryTests`, `QuickAddRecognitionTests` | Projects that were archived, deleted or became view-only; deleted labels |
| `LocalDuePhraseTests` | The shared rules for dates and times |

All names, addresses and projects in the tests are invented.

## Still to check on devices

- Smart punctuation and autocorrection of the real keyboards, English and German.
- Return, Tab, the arrow keys and Escape with suggestions open, on a hardware keyboard with iPad and on the Mac.
- VoiceOver: chips, × and suggestions.
- German and other input methods that mark text while typing.
