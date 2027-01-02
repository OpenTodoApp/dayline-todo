# Implementation

Follow the [policy](policy.md).

Work on one assigned issue in a dedicated clean T3 worktree. Confirm eligibility and base, use agent/<number>-<slug>. Read CONTRIBUTING.md and relevant Swift skills. Reproduce first, add a focused regression test, make the smallest fix, run relevant tests and lint and inspect the diff. Follow the repository PR template including changelog, EN/DE and UI screenshots where applicable. Push only your topic branch and create or update one draft PR against main. Use Closes #N for complete fixes and Refs #N for partial work. Include remaining checks and a repair count. Do not retry CI, self-approve or mark ready. Report blockers and retain linked evidence. Clean up only your own disposable build outputs.

For a repair, use the assigned PR and verified head. Confirm the failure on the unchanged revision or provide a deterministic synthetic reproduction before editing. Show the same check failing before and passing after the fix. Keep a focused regression test or name the existing one that covers it. Check nearby uses of the same pattern. Never weaken assertions, skip coverage or hide timeouts with blind retries. If reproduction fails, return the evidence gap to the manager.

For a visible change, record the same flow before and after with a native UI test and invented data. Cover light, dark, largest text, localization and motion where they apply. Keep recordings and raw results private. In T3 identify them by revision, platform, test name and location. Only summaries and safe synthetic screenshots belong on GitHub.
