# UX concept: calm lists, one way to plan, capture from anywhere

Status: decided by the owner on 2026-12-07 (§7); findings from the rendered prototype in §8. It sharpens [design.md](design.md) (which stays the contract) after the owner's review of the current app: *"the UI needs a lot of work … we also do not have a settings menu, better icons … look at the Todoist apps … also the Things apps … think about the best UI workflow."* Section 6 lists exactly what it changes in design.md and in the open issues.

The prototype is the **OpenTodoDesignLab** app target (`DesignLab/`, iOS and macOS, static fixture data, no network). Every screen below names its `--screen=` launch argument; [Rendering the prototype](#rendering-the-prototype) says how to get screenshots.

**Only what the server has.** Every field used here exists in the pinned v1.15.0 schema ([server-contract.md](server-contract.md) §3, §6). Fields the client model does not have yet are marked **model: WP-27b**; behaviour that waits for an unbuilt or blocked package is marked with that package.

---

## 0. Where the current app falls short

| Area | Today (main, and the WP-13 Mac branch) | Effect |
|---|---|---|
| Navigation | Four tabs (Today · Inbox · Projects · Search), no Upcoming, Today as a star | No place to plan the week; the star reads as "favourites" |
| Task lists | Inset-grouped cards; every task row is a `NavigationLink` with a chevron | Tasks look like settings rows; the page is busy, not calm |
| Capture | No Quick Add in the shell yet (WP-12 open) | The first principle, "capture first", has no surface |
| Planning | Due date only, through a date picker in the detail | Rescheduling takes four or more taps; no This Evening, no Someday, no deadline |
| Projects | Folder icons, no colour, no counts on iPhone; neutral dots on the Mac | Every project looks the same |
| Settings | None; sign-out only inside the sign-in flow | Users can't see the server, sync state, or what leaves the device |
| Status | Undo toast and failure banner drawn with custom `glassEffect` in the content layer | Contradicts design.md's "glass only for controls" |
| Empty states | System view, no action on Today and Inbox | Dead ends |

## 1. What makes the references beautiful (patterns only)

Researched 2026-12-07. culturedcode.com and apps.apple.com do not resolve from the cloud session, so Things facts come from search-result summaries of those pages and from reviews; Todoist help pages likewise. We take **patterns**, never text, images, icons, colours or branding (Things and Todoist are trademarks of their owners). OpenTodo's branding is not taken either, but Dayline is part of the OpenTodo organisation: logic from OpenTodo's code may be adapted, with a comment at that code naming its origin (design.md, "Design direction"; owner decision of 2026-12-17).

| Pattern | Things 3 | Todoist | What we take |
|---|---|---|---|
| Restraint | Light background, generous type and white space, "unrivalled simplicity" (Apple Design Award for the Mac app 2009 and the iPhone app 2017) | Colourful projects on a calm list | Plain lists on the system background; colour only in small marks (dots, rings, flags) |
| One planning control | The **When** picker: Today, This Evening, a date, Someday; ⌘S on the Mac | Date chips in Quick Add, swipe to schedule | A **When** sheet/popover used by every scheduling path (§2.6) |
| Evening | **This Evening** group in Today | – | Server field `evening` → a This Evening group (model: WP-27b) |
| Capture anywhere | Magic Plus (drag to place), **Quick Entry** window on the Mac from a global key (⌃⌥⌘Space by default, changed in Settings; ⌃⌥Space switches input sources in macOS) | Quick Add with natural-language recognition; tap a highlighted word to keep it as text; global Quick Add on desktop | Bottom-accessory Add task (iPhone), Quick Entry panel from a Shortcuts-bound key (Mac), highlighted recognised words with × to keep as text |
| Structure inside a project | Headings, progress pies on projects, Areas | Sections, sub-projects, colour dots | Section headings with a hairline; a progress ring as the project glyph; sub-projects instead of Areas |
| Planning ahead | Upcoming list | Upcoming with a week picker; drag to another day | Upcoming with a week strip (owner decision) |
| Review | Logbook | Completed view | A **Completed** list under Projects |
| Priority | – (Things has none) | p1–p4 flags, typed as `p1` | P1/P2 tint on the circle (owner decision), `p1` in Quick Add |
| Checklists | Checklist inside a task | Sub-tasks | Server subtasks (`parent_id`) shown as a checklist in the detail |
| Motion | Custom scheduling and checkbox animations, interruptible | Satisfying completion | Circle fill + bounce + success haptic; rows leave after a beat; Reduce Motion cross-fades |

Award bar: the 2025 Apple Design Awards had no productivity category; the categories are Delight and Fun, Inclusivity, Innovation, Interaction, Social Impact, Visuals and Graphics. iA Writer and Mela were Interaction finalists: both win on calm type, few controls and system behaviour, the same bar as here.

Sources (accessed 2026-12-07): [Things features](https://culturedcode.com/things/features/), [Things: When and dates](https://culturedcode.com/things/support/articles/2803579/), [Things keyboard shortcuts](https://www.culturedcode.com/things/support/articles/2785159), [Things App Store story "Made in Germany"](https://apps.apple.com/de/story/id1574870963), [MacRumors: 2017 ADA winners](https://www.macrumors.com/2017/06/07/2017-apple-design-award-winners-announced/), [MacStories: Things 3 review](https://www.macstories.net/reviews/things-3-beauty-and-delight-in-a-task-manager/), [Todoist: Quick Add](https://www.todoist.com/help/articles/use-quick-add-in-todoist-va4Lhpzz), [Todoist: Upcoming](https://todoist.com/help/articles/plan-your-week-with-the-upcoming-view-OKOg1mR8), [Apple Design Awards 2025](https://developer.apple.com/design/awards/2025/), [OpenTodo v1.15.0: Today and Upcoming](https://raw.githubusercontent.com/OpenTodoApp/OpenTodo/v1.15.0/docs/today-and-upcoming.md).

## 2. The workflow

### 2.1 Five steps, mapped to surfaces

| Step | Question | iPhone | Mac | Watch | Server fields |
|---|---|---|---|---|---|
| **Capture** | "Don't lose it" | Add task accessory → Quick Add; Search's "Add '…' as task"; Shortcuts/Siri | ⌘N popover; **Quick Entry** panel from a global key; Shortcuts | "+" dictation | `title`; parse route for `due`, `priority`, `project_id`, `labels` |
| **Clarify** | "What is it, where does it go?" | Inbox: swipe → Schedule / Move; detail for notes and subtasks | Inbox + inspector, keyboard | – | `project_id`, `section_id`, `labels`, `description`, `parent_id` |
| **Plan** | "When?" | **When** sheet (Today · This Evening · Tomorrow · Weekend · Next Week · Someday · date); Upcoming week strip | When popover (⌘S); Upcoming | – | `due`, `evening`, `start` (`"someday"` or a date), `deadline` |
| **Do** | "What now?" | Today: Overdue, the day, This Evening; complete with the circle or a swipe | Today, Space to complete | Today, tap → Complete | `completed_at` |
| **Review** | "What got done, what's stuck?" | Completed list; Overdue → Reschedule all; project progress rings | Same | – | `completed_at`; counts |

### 2.2 The ten most frequent actions: taps and keys

Current = `main` plus the WP-13 Mac branch. "n/a" = not possible today. Typing is not counted.

| # | Action | iPhone now | iPhone proposed | Mac now | Mac proposed |
|---|---|---|---|---|---|
| 1 | Capture "Buy milk" to the Inbox | n/a (WP-12) | **1 tap** (accessory) + Return | n/a (WP-12) | **⌘N** + Return; from any app: **your global key** + Return |
| 2 | Capture with date, priority, project | n/a | **1 tap**: type `… tomorrow p1 #Home` (parsed while online) | n/a | ⌘N, same line |
| 3 | Complete a task | 1 tap | **1 tap** or full swipe right | Space | Space / ⌘↩ |
| 4 | Undo that | 1 tap (toast) | **1 tap** (accessory "Undo") | ⌘Z | ⌘Z |
| 5 | Reschedule to tomorrow | 4+ (open, date, pick, back) | **3**: swipe left → Schedule → Tomorrow (or long press → Schedule → Tomorrow) | 3+ (inspector date) | **⌘S, ↓, Return** or context menu |
| 6 | Plan for This Evening | n/a | **3**: swipe → Schedule → This Evening | n/a | ⌘S → This Evening |
| 7 | Move to a project | 3+ (open, project, pick) | **3**: swipe → Move → project; at capture `#Home` | 3 (inspector) | ⇧⌘M → type → Return |
| 8 | Set priority | n/a (WP-37) | **3**: long press → Priority → P1; at capture `p1` | n/a | **⌥⌘1 … ⌥⌘4** (Q7, decided) |
| 9 | Find a task | 1 + type | 1 + type (Search tab) | ⌘F | ⌘F |
| 10 | See the week ahead | n/a (no Upcoming tab) | **1** (Upcoming tab) | n/a | **⌘3** |
| + | Open Settings | n/a | **1** (account button) | n/a | **⌘,** |

## 3. Screens

### 3.1 Decisions that apply to every screen

| Decision | Why |
|---|---|
| **Task lists are plain lists** on the system background, no cards; inset-grouped only for navigation and forms (Projects, Settings, task properties) | Things' calm: a page of text, not a stack of cards |
| **No chevrons on task rows.** Tap opens the detail; the circle completes | A task is not a settings row; the circle stays the one visible control |
| Destinations: **Inbox `tray` · Today `sun.max` · Upcoming `calendar` · Projects `rectangle.stack` · Search** | Sun for the day and moon for the evening form a pair; star reads as "favourites" |
| An **account button** (the account's initial on Iris) at the top trailing edge of every root screen opens Settings; a sync problem badges it | Apple's own iOS 26 pattern (App Store, Music, Photos); reachable from every tab, unlike a gear inside Projects |
| One **When** control for every scheduling path (swipe, menu, detail, Quick Add chip, Mac ⌘S) | One thing to learn; Things' strongest idea |
| Headings say the state in words (Overdue, This Evening), title case, never all caps | design.md principle; calmer |

### 3.2 iPhone

**Today** — `--screen=iphone-today`

```
 9:41                                  ●●●
 Today                                 (S)      ← account button
 Wednesday, 11 March
 ─────────────────────────────────────────
 Overdue                        Reschedule      ← group action
 ◯ Renew passport                               ← P2: orange-tinted circle
   Overdue for 3 days · ● Home
 ◯ Submit expense report
   Overdue since yesterday · ⚑ Deadline today · ● Work
 Today
 ◯ Call the plumber about the dripping …
 ◯ Write stand-up notes      08:00 · ● Work › Meetings
 ☾ This Evening
 ◯ Call the parents          #Calls
 ◯ Pack the gym bag …        ● Health
 ╭───────────────────────────────────────╮
 │ + Add task                    Today   │      ← bottom accessory (glass)
 ╰───────────────────────────────────────╯
 [ Inbox | Today | Upcoming | Projects ] (⌕)   ← floating glass tab bar
```
- Rows leave out what the view says: only the time of timed tasks; overdue still in words.
- **This Evening** (model: WP-27b, `evening`) sits below the day; **deadline today** brings a task in (`deadline`, model: WP-27b).
- Overdue header: **Reschedule** (Move all to Today / Pick date…), one undoable command.
- Look at: the calm page, the circle tints, the subtitle date, the accessory naming its target.

**Inbox** — `--screen=iphone-inbox`: plain list, subtitle "4 to sort", rows without project. Swipe right completes; swipe left: **Schedule** (orange) · **Move** (indigo). Empty: "Inbox zero" with Add task (`--screen=iphone-empty` shows the empty Today; same art).

**Upcoming** — `--screen=iphone-upcoming`

```
 Upcoming                               (S)
 March 2026
  W   T   F   S   S   M   T                    ← week strip in .safeAreaBar(edge: .top)
 (11) 12  13  14  15  16  17                    selected = Iris disc; dot = has tasks
  •   •       •   •   •
 ─────────────────────────────────────────
 Tomorrow  12 Mar
 ◯ Prepare slides for the quarterly review   ✓ 1/3 · ⚑ Deadline in 3 days · ● Work
 ◯ Order a new kitchen tap                    #Errands · ● Home › Kitchen
 Friday  13 Mar
   Nothing planned
 Saturday  14 Mar
 ...
```
- The next seven days always show (free days say "Nothing planned"), later days only when they have tasks (upstream collapses later days the same way).
- A deadline-only task is listed on its deadline day (model: WP-27b). Drag to another day: later (WP-28 follow-up).

**Projects** — `--screen=iphone-projects`: inset-grouped. **Projects** (progress ring in the project's colour, name, open count; sub-projects indented, two levels), **Labels** (tag in the label's colour, count), **Completed** (the review list). Footer: "Projects, sections and labels come from your OpenTodo server." Managing (issue #320): "+" in the bar offers New Project… and New Label…; a project's or label's context menu and swipe actions edit, delete and move it (a project also gets New Sub-project…), and Edit drags projects and labels into order; a shared project offers only what the user's role allows. **Labels are managed here, where they are listed, not in Settings**: they are content like projects (the web app manages them in its sidebar too), and a change shows in the row it was made on.

**Project** — `--screen=iphone-project`: plain list; title = project name, subtitle "5 open · 2 done"; tasks without a section first, then **section headings** (title3 semibold, count, hairline). "…" menu: Show completed, Sort by (Manual · Date · Priority, client-side), then Edit…, New Section, Sections… (rename, delete, drag), New Sub-project… and Delete… as the user's role allows (issue #320); a section heading's context menu renames, moves and deletes it. Accessory reads "Add task · Work".

**Task detail** — `--screen=iphone-detail`

```
 ‹ Work                                   ⋯
 ┌───────────────────────────────────────┐
 │ ◯ Prepare slides for the quarterly    │ ← title (title3 semibold), circle = complete
 │   review                              │
 │   Three numbers that moved, and why.  │ ← notes right under the title (secondary)
 └───────────────────────────────────────┘
 SUBTASKS                              1/3
 │ ● Collect the numbers  (struck)       │ ← server subtasks (parent_id) as a checklist
 │ ◯ Draft the outline                   │
 │ + Add subtask                         │
 │ ▦ When             Tomorrow           │ ← opens the When sheet
 │ ⚑ Deadline         Sat 14 Mar         │ ← model: WP-27b
 │ ⚑ Priority         Priority 2  ⌄      │
 │ ▣ Project          ● Work             │
 │ # Labels           Quick              │
 │ ◔ Reminder         Not yet            │ ← WP-40 (blocked)
 Created 1 Mar · Synced
```
Push, not a sheet (rows are not cards). Edits save immediately (design.md). "⋯": the row menu plus Delete.

**When** — `--screen=iphone-when`: a medium-detent sheet. A grid of quick choices, each with its own symbol and the date it means: **Today** (`sun.max`), **This Evening** (`moon.stars`), **Tomorrow** (`sunrise`), **Weekend** (`sofa`), **Next Week** (`calendar.badge.clock`), **Someday** (`archivebox`); then a graphical calendar, an optional time, and **No Date**. Footer names the fields. Someday writes `start: "someday"` and takes the task out of Inbox and Today (server rule, model: WP-27b).

**Quick Add** — `--screen=iphone-quickadd`

```
 ╭───────────────────────────────────────╮
 │ Call the plumber [tomorrow at 9] [p1] │ ← recognised words highlighted (Iris)
 │ [#Home]                               │
 │ Notes                                 │
 │ (▦ Tomorrow, 9:00 ×) (⚑ Priority 1 ×) │ ← chips (wrap); × keeps the words as text
 │ (● Home ×) (# Labels) (≋ Ramble)      │ ← project chip only for a recognised #project; Ramble only when available (WP-52)
 │ (×) ● Home ⌃                      (↑) │ ← bottom row: cancel · target menu · send (glassProminent, circle)
 ╰───────────────────────────────────────╯
 [               keyboard              ]
```
- Grows from the accessory (`matchedTransitionSource` + `.navigationTransition(.zoom)`), content-height detent sitting on the keyboard, Return saves.
- The chips are Date and Priority (plus Ramble when available). A project chip appears only for a recognised `#project`; the project is otherwise picked in the target menu in the bottom row.
- The highlight is the parse route's answer (owner decision: server parsing while online). Offline the line is saved as typed and the chips are set by hand. Highlighting needs `TextEditor` with `AttributedString` (iOS 26).

**Search** — `--screen=iphone-search` (query "plan"): results as Tasks, then Projects, then **Add "plan" as task**. Empty query: **Go to** (top projects) and the privacy line "Search looks through titles and notes on this iPhone. Nothing you type is sent."

**Settings** — `--screen=iphone-settings`: a sheet from the account button, shaped like the system Settings app (symbol tiles, pushed pages, Done). Contents in §4.

### 3.3 Mac

**Main window** — `--screen=mac-main` (Today), `--screen=mac-project`, `--screen=mac-upcoming`

```
┌──────────────┬───────────────────────────────────────┬────────────────────┐
│ ⊡ Inbox    4 │ Today                     [+ New Task] [▥] [⌕ Search   ] │
│ ◎ Today    7 │ Wednesday, 11 March · 7 open          │ ◯ Submit expense   │
│ ▦ Upcoming   │ Overdue                               │   report           │
│              │ ◯ Renew passport  Overdue 3 days · …  │ When   Yesterday … │
│ PROJECTS     │ ▌◯ Submit expense report …  (selected)│ Deadline  Today    │
│ ◔ Home     4 │ ◯ Call the plumber …                  │ Priority  P1    ⌄  │
│   ○ Renov…   │ ☾ This Evening                        │ Project   ● Work   │
│ ◑ Work     7 │ ◯ Call the parents                    │ Labels             │
│ ○ Garden     │                                       │                    │
│ LABELS       │                                       │                    │
└──────────────┴───────────────────────────────────────┴────────────────────┘
  floating glass sidebar        list (inset)                inspector (⌥⌘I)
```
- Sidebar destinations carry **tinted symbols** (Inbox Iris, Today orange sun, Upcoming red calendar), like Mail and Reminders; projects show the progress ring.
- Toolbar: title + subtitle (date · open count), **New Task** (`.glassProminent`) → popover, fixed spacer, inspector toggle, search field.
- Managing (issue #320): a project's context menu in the sidebar (Edit…, New Sub-project…, Sections…, Move Up, Move Down, Archive…, Delete…; an archived project only Restore), File › New Project… and File › Labels… (a sheet with the labels, as the sidebar has no Labels section yet; once it has, its context menu does the same).
- Keyboard: ⌘N new task, ⌘1/⌘2/⌘3 Inbox/Today/Upcoming, Space complete, ⌘S When…, ⇧⌘M Move to Project…, ⌘F find, ⌘Z/⇧⌘Z, ⌥⌘I inspector, ⌘, Settings. Every command is in the menu bar (Task menu).

**Quick Entry** — `--screen=mac-quickentry`: a floating glass panel (560 pt) over whatever app is in front: `Window` scene with `.windowStyle(.plain)`, `.windowLevel(.floating)`, `.restorationBehavior(.disabled)`, content in `.glassEffect(.regular, in: .rect(cornerRadius: 24))`. Return saves, Esc closes, focus returns to the previous app. It opens with the app's own global keyboard shortcut (⌃⌥⌘Space by default, set in Settings › Shortcuts & Siri) and from the **New Task** App Shortcut (“Neue Aufgabe”; `OpenQuickAddIntent`, runs in the background on the Mac), which the user can also give a keyboard shortcut in the Shortcuts app (Shortcut Details › Add Keyboard Shortcut; docs/help/mac-quick-entry.md). Optional menu bar item (Q6).

**Settings window** — `--screen=mac-settings`: the system Settings scene (⌘,) with toolbar tabs **Account · Sync · Today · Quick Add · Shortcuts · Notifications · Privacy**, each a grouped form. Help and About live in the Help and app menus.

### 3.4 Watch (no DesignLab screen; WP-38)

```
 Today            10:09
 ─────────────────────
 Overdue
 ◯ Renew passport
 ◯ Submit expense report
 Today
 ◯ Call the plumber …
 ☾ This Evening
 ◯ Call the parents
 Updated 10:58 · 2 on iPhone
        (+)                 ← toolbar, system glass
```
Same circle tint and This Evening group as the iPhone (once modelled). Tap a task → large Complete. "+" dictates to the Inbox. The three sync stages stay in words.

## 4. Visual language

### 4.1 Type (system fonts, Dynamic Type everywhere)

| Element | Style | Weight / design |
|---|---|---|
| Screen title | navigation large title | system |
| Screen subtitle (date, counts) | `navigationSubtitle` | system |
| Group heading (Overdue, This Evening, day names) | `.headline` | semibold, title case |
| Section heading inside a project | `.title3` | semibold, plus a 1 pt hairline |
| Task title | `.body` | regular; full, wrapping, never truncated |
| Metadata line | `.subheadline` | secondary; overdue `.medium` + red |
| Detail title | `.title3` | semibold |
| Counts (badges, strip numbers) | `.body` / `.caption2` | `.monospacedDigit()`; strip numbers `.rounded` |
| Empty-state title | `.title2` | semibold, `.rounded` |
| Settings and forms | system list styles | system |

Rounded design only for numbers and empty states: a small, consistent personality without custom fonts.

### 4.2 Spacing

A 4-pt grid: 2 · 4 · 8 · 12 · 16 · 24 · 32 (`Spacing` in DesignLab). Rows use the system list insets with 4 pt vertical padding; circle → title 8 pt; metadata items 12 pt apart; empty states 32 pt padding. Nothing else is hand-tuned.

### 4.3 Colour

**Accent: Iris**, our own: a blue-violet between Things' blue and the system blue, far from Todoist's red and clear of the P1 red and P2 orange.

| Variant | Value | Text on white / on dark grouped (#1C1C1E) / on sheets (#2C2C2E) | White on it |
|---|---|---|---|
| Light | `#4A4BD8` | 6.4 : 1 | 6.4 : 1 |
| Dark | `#8587FB` | – / 5.6 : 1 / 4.6 : 1 | 3.1 : 1 (symbols only) |
| Light, Increase Contrast | `#3A3BC4` | 8.1 : 1 | 8.1 : 1 |
| Dark, Increase Contrast | `#8587FF` | – / 5.6 : 1 / 4.6 : 1 | 3.0 : 1 (symbols only) |

Owner decisions of 2026-12-08: dark with Increase Contrast is `#8587FF` (the earlier `#9294FF` had only 2.7 : 1 behind white symbols), and the dark variants reach 4.5 : 1 on sheets too, so Iris dark moved from `#7577FA` (3.8 : 1 on `#2C2C2E`) to `#8587FB`. In dark mode the two rules leave a narrow band (4.5 : 1 on `#2C2C2E` needs a relative luminance of at least 0.289, 3 : 1 behind white at most 0.300), so the standard and Increase Contrast dark variants are close. Labels on an accent fill in dark mode are black (`.onAccent`, issue #126), because white text reaches 4.5 : 1 on no dark accent that also reads at 4.5 : 1 as text.

On the Mac dark window background (`#323232`) no accent can reach 4.5 : 1 and keep 3 : 1 behind white symbols (the first needs a luminance of at least 0.319); the values above reach 4.2–4.3 : 1 there. So in dark mode the Mac has a text variant of each accent (`AccentColorChoice.macTextColor`, issue #413): the same hue, lightened to at least 4.6 : 1 on `#323232` (4.8 : 1 with Increase Contrast), Iris `#8F91FB` and `#9294FF`. Accent text, symbols and links use it (`.accentText`); the tint and the app's own accent fills (`.accentFill`) keep the values above, because white on the text variant has only 2.7–2.8 : 1 and the controls the system fills with the tint and draws white on (a switch, the selected day of a date picker) need 3 : 1. Mac rows and lists (`#1E1E1E`) reach 4.5 : 1 with either.

Used for: tab and toolbar tint, the Add task symbol, completion fill (priority 3/4), the selected day, recognised Quick Add words, links. Not for status.

**Iris is the default; the user can choose another accent in v1** (owner, 2026-12-07, Q3): a picker in Settings › Appearance (WP-42). Every offered accent has light, dark and Increase Contrast variants and passes the same checks as Iris: at least 4.5 : 1 as text on the light and dark backgrounds (sheets included), at least 3 : 1 as a fill behind white symbols, and never reads as a status colour (no red, orange or green accents). `AccentPaletteTests` checks them on Linux.

| Accent | Light | Dark | Light, Increase Contrast | Dark, Increase Contrast |
|---|---|---|---|---|
| Iris | `#4A4BD8` · 5.4 / 6.4 | `#8587FB` · 4.6 / 3.1 | `#3A3BC4` · 6.8 / 8.1 | `#8587FF` · 4.6 / 3.0 |
| Ocean | `#0A5BB8` · 5.6 / 6.6 | `#4195F5` · 4.5 / 3.1 | `#0950A2` · 6.6 / 7.8 | `#4397F5` · 4.6 / 3.0 |
| Teal | `#0D6872` · 5.5 / 6.5 | `#13A2B0` · 4.5 / 3.1 | `#0B5B64` · 6.6 / 7.8 | `#14A3B4` · 4.6 / 3.0 |
| Grape | `#8A1ED3` · 5.5 / 6.6 | `#BB74EB` · 4.5 / 3.1 | `#7A1BBA` · 6.6 / 7.8 | `#BC76EB` · 4.6 / 3.0 |
| Graphite | `#5D5D64` · 5.5 / 6.5 | `#92929C` · 4.5 / 3.1 | `#515158` · 6.7 / 7.9 | `#94949B` · 4.6 / 3.0 |

(lowest contrast as text on the mode's backgrounds / white on the accent; light: `#FFFFFF`, `#F2F2F7`, `#ECECEC`; dark: `#000000`, `#1C1C1E`, `#1E1E1E`, `#2C2C2E`)

**Secondary text reaches 4.5 : 1** (lead decision, 2026-12-07): project, labels and row metadata use a darker secondary token from OpenTodoDesignSystem (light, dark and Increase Contrast variants), not plain `.secondary`, which falls below 4.5 : 1 on some backgrounds. `.tertiary` is only for placeholders and decoration.

**Status colours** are system colours and always come with words: red = overdue and P1, orange = P2, deadline soon and sync problems, indigo = This Evening, green = Completed.

**Project and label colours are the user's data.** The server sends a string; projects' format is **unknown → server** (sections document `#rrggbb`).

| Server value | Shown as |
|---|---|
| `#rrggbb` or `#rgb` | that sRGB colour, in a dot (7 pt), a ring (16 pt) or a tag symbol; never as a background or text colour |
| anything else, or none | neutral (`.secondary`) dot |
| very light or very dark against the background (< 3 : 1) | the same colour with a hairline `.separator` stroke (WP-17) |

Project icons: the server's `project.icon` is "an icon name from the app's set, or null for the colour dot". That set is upstream's own catalogue; mapping its names to SF Symbols needs the list (**unknown → upstream**). v1 shows the progress ring; a later package can map known names.

### 4.4 Iconography (SF Symbols, our own choice)

| Where | Symbol | Rendering |
|---|---|---|
| Inbox | `tray` | monochrome in the tab bar; Iris in the Mac sidebar |
| Today | `sun.max` (`sun.max.fill` in the sidebar) | orange in the sidebar |
| This Evening | `moon.stars` | indigo |
| Upcoming | `calendar` | red in the sidebar |
| Projects | `rectangle.stack`; each project: progress ring (custom shape) | project colour |
| Labels | `tag` / `tag.fill` | label colour |
| Search | `magnifyingglass` | system (search role) |
| Completed | `checkmark.circle` | green |
| Someday | `archivebox` | brown |
| Deadline | `flag.checkered` | orange when due within a day |
| Priority | `flag` / `flag.fill` | red P1, orange P2 |
| Subtasks | `checklist` + "1/3" | secondary |
| Notes | `text.alignleft` | secondary |
| Add | `plus.circle.fill` (accessory), `plus` (toolbar) | hierarchical, Iris |
| Ramble | `waveform` + the word "Ramble" | secondary |
| Settings tiles | `server.rack`, `arrow.triangle.2.circlepath`, `sun.max.fill`, `plus`, `command`, `bell.badge.fill`, `applewatch`, `paintbrush.fill`, `hand.raised.fill`, `questionmark`, `info` | white on a coloured rounded square, as in the Settings app |

### 4.5 Completion

1. Tap: the circle becomes `checkmark.circle.fill` (Iris, or the priority colour) with `.symbolEffect(.bounce)`; **success haptic**.
2. The title strikes through and fades to secondary.
3. The filled circle stays for 350 ms before the row submits the completion. The accessory offers Undo once the change is saved, and Redo for a few seconds after an undo.
4. Reduce Motion: no bounce, a cross-fade instead of the slide. Every step also has text.

**Settings › Appearance › Feedback** controls app sounds and haptics independently on iPhone, iPad and Mac. Both start enabled. The completion tone defaults to Iris. Selecting Cork or Pearl previews the new tone. The Watch keeps its system feedback.

| Local action | Sound | Visual feedback |
|---|---|---|
| Complete one task or a selection | Selected tone once | Checkmark and strike-through |
| Complete the last open task in Today, including Overdue and This Evening | Feierabend | A sun opens around the checkmark in the chosen accent. Calendar events stay visible. |
| Complete the last open task of the displayed project | Feierabend | Stars around a folder. Today takes precedence if both lists finish together. |
| Reopen or undo completion | Zurück | Restore the row or open circle |
| Save in Quick Add or Quick Entry | Plus | The new row slides into place |
| Schedule for tomorrow | Morgen | Brief calendar flip |
| Empty the Inbox | No extra sound | The tray moves once |

Only a successful local action triggers a sound. Opening an empty list or receiving a sync update stays silent. The finale replaces the normal completion tone. Reduce Motion keeps the checkmark, sun and text and omits the moving rays and particles.

### 4.6 Empty states

One large SF Symbol (hierarchical, Iris) on a soft Iris disc (10 % opacity), a rounded title, one sentence, one prominent action. No illustrations, no third-party art, no mascots. Today: `sun.max` "Nothing planned for today"; Inbox: `tray` "Inbox zero"; Upcoming: `calendar` "Nothing planned for the next days"; Search: the system's search empty state.

### 4.7 App icon direction (feeds #69)

- **Idea:** a check stroke whose short arm rises like a sunrise over a horizon line: "done" and "today" in one mark. Original; no stacked check lists (Todoist), no white tick in a blue rounded square (Things), no "O" letterform.
- **Layers (Icon Composer):** background Iris gradient (`#4A4BD8` → a lighter violet); foreground the white check-and-horizon glyph as a glass layer with specular highlight; optional small sun disc as a separate layer so it can catch light.
- **Appearances:** default (Iris background, white glyph), dark (near-black background, Iris glyph), clear (glyph only, system glass), tinted (monochrome glyph). Watch: the same glyph, simplified.
- **Alternatives** (Settings › Appearance, only if #69 ships them): Graphite, Paper.

## 5. Settings

iPhone: a sheet from the account button; pages pushed, system Settings shape. Mac: Settings scene (⌘,) with toolbar tabs. Only settings that change behaviour; disabled rows say which package they wait for.

| Page | Contents | Real behaviour today | Depends on | Mac tab |
|---|---|---|---|---|
| **Account & Server** | Server address, connection mode (tunnel / Cloudflare Access / service token / WARP), server version, signed-in account, token scope; **Sign Out…** (lists unsent changes first, then wipes the local copy) | Sign-out with unsent-changes warning exists (WP-15) | WP-21 for account details | Account |
| **Sync** | Status, last sync, live updates (connected or not, issue #159), waiting changes, failed changes with Retry, **Sync Now**; **Copy Diagnostics** (versions, sync state, error codes; never tokens or task text) | Status exists (WP-23) | WP-30 for full sync | Sync |
| **Today & Upcoming** | Day starts at (read from `user_prefs.day_start`; edited in the web app), This Evening group on/off, Today count on the app icon; Week starts on (account), Show later days in full; **Complete subtasks with parent** (the account's `user_prefs.complete_subtasks`, synced, issue #148) | Badge: new; Weekend day; Complete subtasks with parent | Q7 in server-contract (day start over REST); This Evening: model WP-27b | Today |
| **Quick Add** | New tasks go to (the list you're in / Inbox), Recognise dates, priorities and #projects (on device by default, optional server recognition); Ramble (hidden until available) | WP-12 | WP-12, WP-52 | Quick Add |
| **Shortcuts & Siri** | The App Shortcuts (Add Task, New Task, Start Ramble when available); how to bind a global key on the Mac in the Shortcuts app; Open Shortcuts | WP-12 (intents pulled forward) | WP-50 | Shortcuts |
| **Notifications** | Reminders on/off (off by default), show task titles (on for a new install, TF-2b); local notifications of the synced reminders, as the official app; no default reminder time | Local notifications (issue #156) | – | Notifications |
| **Apple Watch** | Connection, last Today sent, Send Today Now; listed only with a paired Watch | Built (issue #149) | – | – (iPhone only) |
| **Appearance** | Accent colour (Iris default; every choice passes the contrast checks of §4.3), app icon (alternates), **Show Undo button** (on by default, per device, issue #135) | none | WP-42; #69 for icons | Appearance |
| **Privacy** | What leaves the device: Search (nothing), Quick Add text (local until saved unless server recognition is enabled), Ramble (provider named by the server, before the first recording), Diagnostics (only when copied); Remove Local Copy… | text only | WP-52 for Ramble | Privacy |
| **Help** | Getting started, keyboard shortcuts, connecting through Cloudflare, report a problem | – | – | Help menu |
| **About & Licences** | App and server version; GRDB.swift (MIT); "Dayline is a client for OpenTodo servers and part of the OpenTodo organisation on GitHub. Some of its logic is adapted from OpenTodo." | – | – | app menu |

Accent colour picker in v1, Iris by default (Q3, decided); no theme setting. No "Areas": the server has a project `flow_mode` value `"area"`, but its meaning for a client is **unknown → upstream**; sub-projects cover grouping.

## 6. Changes to design.md and to the issues

### 6.1 design.md (to apply; the owner decided §7 on 2026-12-07)

1. Tab symbols: Today `sun.max` (was star), Projects `rectangle.stack`; Upcoming `calendar`.
2. "Settings from a gear in the Projects toolbar" → **account button on every root screen** (lead default changed).
3. Task lists: **plain list** style; inset-grouped only for navigation and forms (was inset-grouped for all lists).
4. Task rows: **no disclosure chevron**; tap opens detail.
5. New: **When** control (quick choices + calendar + Someday + No Date) used by every scheduling path; Mac ⌘S.
6. Today gains **This Evening** and deadline-today; Upcoming lists deadline-only tasks (both need the WP-27b model fields).
7. Projects: progress ring glyph; **Completed** list (review).
8. Task detail: notes under the title, **subtasks as a checklist**, properties below; Deadline row.
9. Quick Add: recognised words highlighted in the line; target menu; send button `.glassProminent`.
10. Mac: **Quick Entry** panel; tinted sidebar symbols; ⌘S, ⇧⌘M; Settings scene tabs.
11. Visual language: Iris accent values (default) and the accent picker with its contrast rules, the 4.5 : 1 secondary text token, type scale, spacing grid, empty-state art direction, icon direction (this file §4).
12. New section: Settings IA (this file §5).

### 6.2 Issues to reword (add these to their scope)

Issue texts on GitHub were updated from this table on 2026-12-07. Findings F1–F5 are in §8.

| Issue | Add or change |
|---|---|
| #10 WP-12 Quick Add (closed, shipped) | Follow-ups go to the new issue **Quick Add: concept follow-ups** (#90, §6.3): highlight recognised words (`TextEditor` + `AttributedString`); chips with × "keep as text"; target menu; send button `.glassProminent` circle; **compact sheet that hugs the keyboard, chips never clipped** (F2, also in the shipped sheet). The Mac **Quick Entry window** is WP-43; the ⌘N popover stays. |
| #11 WP-13 Mac shell (closed; PR #55) | Follow-ups go to the new issue **Mac shell: concept follow-ups** (#91, §6.3): Upcoming in the sidebar; tinted destination symbols; progress ring; subtitle "date · n open"; ⌘S When…, ⇧⌘M Move to Project…, ⌥⌘1–⌥⌘4 priority (Q7); **selected rows use white/vibrant text, overdue included** (F3). |
| #60 WP-17 Task row | No chevron (row is not a `NavigationLink` label); deadline item (`flag.checkered`), subtask progress ("1/3"), notes hint; project as "Project › Section"; P1/P2 tint as a 14 % fill plus stroke colour; **metadata wraps or drops low-priority items, never truncates overdue or deadline text** (F1); **secondary text token at 4.5 : 1** for project, labels and metadata (lead decision, §4.3). |
| #61 WP-18 iPhone shell | Tab symbols as §3.1 (Today `sun.max`, Q2); **account button** on every root screen instead of the Projects gear (Q1); plain list style for task lists (Q4); accessory shows the capture target ("Add task · Work"); **accessory hidden or collapsed on pushed screens, never over content** (F4). |
| #62 WP-28 Upcoming | Next seven days always shown ("Nothing planned"), later days only with tasks; week strip: Iris disc for the selected day, dot for days with tasks, VoiceOver "n tasks". Deadline-only tasks after WP-27b. |
| #63 WP-29 Projects | Progress ring glyph (done ÷ all, own tasks), colour dot until D9 keeps completed tasks (Q8); section headings title3 semibold with hairline and count; **Completed** row (WP-44); labels with tag symbols in label colour. |
| #64 WP-35 Row actions | Trailing swipe **Schedule** opens the When sheet (WP-37b); context menu Schedule submenu = When quick choices, including This Evening and Someday (Q5). |
| #65 WP-36 Search | Empty query: "Go to" (projects) and the on-device privacy line. |
| #66 WP-37 Task detail | Document layout: title + notes first, subtasks as a checklist with "Add subtask", then When / Deadline / Priority / Project / Labels / Reminder rows; When row opens the When sheet (WP-37b); Deadline row (WP-27b). |
| #67 WP-19 Status surfaces | Empty states per §4.6 (symbol on Iris disc, rounded title, one action). |
| #68 WP-38 Watch | This Evening group (WP-27b, Q5); Today symbol `sun.max` (Q2). |
| #69 WP-39 App icon | Direction per §4.7. |

### 6.3 New issues (created on GitHub 2026-12-07: #85–#91)

**WP-27b (#85) · Model: evening, deadline and start (This Evening, deadlines, Someday)** — `lane:core`, `env:linux`, `size:M`, `contract-change`
- **Goal:** The client models the planning fields the server already has, so Today, Upcoming and the Inbox follow the server's rules. All three are in v1 (owner, Q5).
- **Scope:** `TaskItem.evening: Bool`, `deadline: CalendarDay?`, `start: StartValue?` (`.someday` / `.date`) with wire mapping (server-contract.md §3); `TodayBucketing` adds deadline-today, passed deadline → Overdue, started tasks, This Evening split; deferred and Someday tasks leave Inbox and Today unless a hard date has come; `UpcomingGrouping` lists deadline-only tasks on their deadline day; `OpenTaskCounts` follows; commands and inverses for the three fields; fixtures EN + DE.
- **Depends on:** #59 (WP-27) for shared fixtures.
- **Done when:** Linux tests for every rule in server-contract.md §6 "Today bucketing" that involves these fields; PR merged with CI green; contract change approved by the owner.

**WP-37b (#86) · When picker and scheduling actions** — `lane:design`, `env:mac`, `size:M`
- **Goal:** One planning control everywhere.
- **Scope:** iPhone When sheet (medium detent): Today, This Evening, Tomorrow, Weekend, Next Week, Someday, graphical calendar, optional time, No Date; Mac When popover on ⌘S with arrow-key navigation; used by the row swipe/menu (#64), the detail (#66), the Quick Add date chip and the Overdue "Reschedule" group action; every choice is one undoable command; VoiceOver names each choice with its date; EN + DE.
- **Depends on:** WP-27b (evening, start); #60 (WP-17).
- **Done when:** Rescheduling to tomorrow takes 3 taps on iPhone and ⌘S ↓ ↩ on the Mac; AX5 and VoiceOver checked; PR merged with CI green.

**WP-42 (#87) · Settings: iPhone sheet, Mac Settings window, accent colour** — `lane:design`, `env:mac`, `size:M`
- **Goal:** Users can see and change their account, sync, capture, appearance and privacy settings.
- **Scope:** Account button on every iPhone root screen (badged on sync problems, Q1) → Settings sheet; Mac `Settings` scene with tabs; pages and rows of §5 that work today (account and server info, sign-out with the unsent-changes warning, sync status and Sync Now, Copy Diagnostics without secrets, Quick Add defaults, Shortcuts help, privacy summary, About and licences); **accent colour picker** (Iris default, Q3): each accent ships light, dark and Increase Contrast variants and passes the §4.3 checks (≥ 4.5 : 1 as text, ≥ 3 : 1 behind white symbols, no status hues), with a unit test over the palette; rows for unbuilt packages hidden or disabled with their reason; EN + DE.
- **Depends on:** #16 (WP-21) for account details; #61 (WP-18) for the account button.
- **Done when:** Every row changes real behaviour or says why it can't yet; sign-out never drops unsent changes silently; every accent passes the contrast test in light, dark and Increase Contrast; PR merged with CI green.

**WP-43 (#88) · Mac Quick Entry window** — `lane:capture`, `env:mac`, `size:S`
- **Goal:** Capture from any app on the Mac.
- **Scope:** A floating panel (plain style, floating level, no restoration) with the Quick Add form on system glass; opened by the **New Task** App Shortcut (`OpenQuickAddIntent`; bindable to a global key in the Shortcuts app) and by File › Quick Entry; Return saves to the Inbox or the parsed project and closes; Esc closes; focus returns to the previous app; optional menu bar item, **off by default** (Q6); Help page on binding the key; the panel is a normal `NSPanel` that is listed in the window list with the app as owner and a title, so `screencapture -l` and UI tests can find it (F5); EN + DE.
- **Depends on:** #10 (WP-12) for the form and the intent.
- **Done when:** From another app, the bound key → type → Return creates the task without bringing the main window forward; the panel can be captured by window id; VoiceOver and keyboard only checked; PR merged with CI green.

**WP-44 (#89) · Completed list (review)** — `lane:design`, `env:mac`, `size:S`
- **Goal:** See what got done (Q8).
- **Scope:** "Completed" under Projects (iPhone) and in the Mac sidebar: completed tasks newest first, grouped by day, reopen with the circle (undoable); per-project "Show completed" toggle.
- **Depends on:** D9 / WP-30 keeping completed tasks in the local copy (**unknown** until the sync scope is decided); until then the list shows what the local copy has and says so.
- **Done when:** Works offline from the local copy; PR merged with CI green.

**Quick Add: concept follow-ups (#90)** — `lane:capture`, `env:mac`, `size:S`
- **Goal:** The shipped Quick Add (#10) matches the concept and fixes F2.
- **Scope:** Compact sheet that hugs the keyboard (content-height detent, no empty space above the text field); chips wrap, or the most important chips (date, priority, project, Ramble when available) stay visible, never clipped; recognised words highlighted in the line (`TextEditor` + `AttributedString`); × on a chip keeps the words as text; target menu; `.glassProminent` circular send button; EN + DE.
- **Depends on:** #10 (WP-12, shipped).
- **Done when:** At AX5 and on the smallest iPhone the sheet shows title, chips and target without clipping or blank space; VoiceOver checked; PR merged with CI green.

**Mac shell: concept follow-ups (#91)** — `lane:design`, `env:mac`, `size:S`
- **Goal:** The shipped Mac shell (#11, PR #55) matches the concept and fixes F3.
- **Scope:** Upcoming in the sidebar; tinted destination symbols; project progress ring (colour dot until D9); Today subtitle "date · n open"; Task menu ⌘S When… (WP-37b), ⇧⌘M Move to Project…, ⌥⌘1–⌥⌘4 priority (Q7); selected rows use white/vibrant text for title and metadata, overdue and priority included (F3); secondary text token (§4.3).
- **Depends on:** #11 (WP-13, shipped); #60 (WP-17) for the row; WP-37b for ⌘S.
- **Done when:** Every row state is readable on the selection fill in light, dark and Increase Contrast; menu commands listed in Help; PR merged with CI green.

## 7. Decisions (owner, 2026-12-07)

All eight questions were decided by the owner on 2026-12-07.

| # | Question | Decision |
|---|---|---|
| Q1 | Settings from an **account button on every root screen** (Apple's iOS 26 pattern) instead of a gear in Projects? | **Yes.** |
| Q2 | **Today = sun, This Evening = moon** instead of the star? | **Yes.** |
| Q3 | Accent **Iris** (`#4A4BD8` / `#7577FA`)? | **Iris is the default, and a user-chosen accent is in v1**: a picker in Settings (WP-42, #87); every accent passes the same contrast checks in light, dark and Increase Contrast (§4.3). |
| Q4 | **Plain lists** for tasks, inset-grouped only for navigation and forms? | **Yes.** |
| Q5 | **This Evening, deadlines and Someday in v1**? | **All three in v1**; WP-27b (#85) models them. |
| Q6 | Mac **Quick Entry** from a Shortcuts-bound key, plus an optional **menu bar item**? | **Yes**; the menu bar item is off by default. |
| Q7 | Mac priority keys ⌥⌘1–⌥⌘4 (⌘1–⌘4 switch views)? | **Yes.** |
| Q8 | **Project progress ring** and **Completed** list, though they need completed tasks in the local copy (D9)? | **Yes**; colour-dot fallback until D9. |

Lead decision (2026-12-07): secondary metadata text (project, labels, row metadata) reaches 4.5 : 1 with a darker secondary token in OpenTodoDesignSystem, not plain `.secondary` (§4.3).

## 8. Findings from the rendered prototype (lead, 2026-12-07)

| # | Screen | Finding | Goes to |
|---|---|---|---|
| F1 | `iphone-today` | Row metadata truncates ("Overdue si…", "Deadline t…"). Metadata must wrap or drop low-priority items (labels first, then notes and subtask hints); overdue and deadline text never truncates. | #60 |
| F2 | `iphone-quickadd` | The sheet is far too tall, with empty space above the text, and chips are clipped at the right. Use a compact sheet hugging the keyboard (content-height detent); chips wrap, or the most important chips stay visible. The shipped WP-12 sheet has the same problem. | #90 Quick Add: concept follow-ups |
| F3 | `mac-main` | Red overdue text on the Iris selection fill is unreadable. Selected rows use white/vibrant text. | #91 Mac shell: concept follow-ups |
| F4 | `iphone-detail` | The "Add task" bottom accessory overlaps the pushed detail's content. Hide or collapse the accessory on pushed screens. | #61 |
| F5 | `mac-quickentry` | The floating panel could not be captured (process owner name is "DesignLab", the window was not found at layer ≤ 3). The real panel must be a normal `NSPanel` that screenshots and UI tests can find. | #88 WP-43 |

## Rendering the prototype

- Xcode: scheme **OpenTodoDesignLab**, Edit Scheme › Run › Arguments: enable one `--screen=…` (and optionally `--dark`, `--ax5`, `--contrast`, `-AppleLanguages (de)`). iPhone screens on an iPhone simulator; Mac screens on "My Mac".
- Command line on a Mac: `scripts/ci/designlab-screenshots.sh` renders every screen (iPhone: EN light, DE light, EN dark, three at AX5; Mac: EN light, EN dark, DE light) into `build/designlab-screenshots/`.
- CI only builds the scheme (macOS job, for macOS and the iOS Simulator) so it never rots; screenshots are rendered on a Mac, not in CI, to keep Actions minutes down.
- iPhone screens also open by their short name (`--screen=inbox` = `iphone-inbox`).
- Everything in DesignLab is static and in memory: completing, scheduling and adding work, but nothing is saved or sent.

| `--screen=` | Shows |
|---|---|
| `iphone-today` | Today with Overdue, the day, This Evening; tab bar, accessory |
| `iphone-inbox` | Inbox |
| `iphone-upcoming` | Upcoming with the week strip |
| `iphone-projects` | Projects, Labels, Completed |
| `iphone-project` | The Work project with sections |
| `iphone-detail` | Task detail with notes, subtasks, properties |
| `iphone-when` | The When sheet over the detail |
| `iphone-quickadd` | Quick Add with a parsed line |
| `iphone-search` | Search for "plan" |
| `iphone-settings` | Settings sheet |
| `iphone-empty` | Empty Today |
| `mac-main` | Main window on Today with the inspector |
| `mac-project` | Main window on the Work project |
| `mac-upcoming` | Main window on Upcoming |
| `mac-settings` | Settings window |
| `mac-quickentry` | Quick Entry panel |
