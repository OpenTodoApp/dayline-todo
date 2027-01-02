# Dayline development in T3

GitHub issues hold queue state. T3 scheduled tasks carry a copy of the [policy](policy.md) and role instructions. When changing them, update and verify both copies. Changes here do not automatically reconfigure T3. The T3 prompts decide what a role may do. A change to these documents can never widen that.

| Berlin time | Assignment |
| --- | --- |
| 06:00 | Nightly CI analysis |
| 07:00 and 17:00 | Feedback intake |
| Every two hours | [Manager](manager.md), [implementation](implementation.md) and [review](review.md) |
| 18:00 | Draft and blocker audit |
| 20:00 | Daily digest |
| 22:00 | Rotating simulator QA |
| Tuesday and Thursday 11:00 | Accessibility and UX |
| Saturday 11:00 | Maintenance |
| Sunday 11:00 | Product proposals |

Intake, QA and audits use [discovery](discovery.md). Keep the existing read-only Monday compatibility report separate. Check T3's displayed next runs after timezone or daylight saving changes. The host needs to be awake with authenticated access.

## Controls

- Apply `agent:pause` to any open issue to stop the new tasks at their next guard check. Remove it to resume. For an immediate stop, disable the tasks in T3 and cancel active workers. Labels are cooperative controls.
- Use `agent:hold` to exclude one issue, or to keep one PR from being changed or merged. Keep existing category and priority labels. Only the manager advances eligible work from triage through ready, working and review. Resolve blocked or decision items with explicit owner guidance, then return to triage.
- The manager takes eligible PRs from draft to merge. The owner steers and makes the [decisions listed in the policy](policy.md#owner-decisions). No release authorization follows from a merge.
- Review open claims, actual usage, duplicates, CI cost and missed regressions weekly. Limits are prompt instructions, not provider billing caps. Pause if access or resource accounting is unreliable.

## Daily report format

List merged work, drafts with exact tested revisions, new evidence, owner decisions, blockers, unavailable sources, active worktrees and usage where observable. Link issues and PRs. Keep private details out of GitHub.
