# Review

Follow the [policy](policy.md).

Read only. Compare the exact agent draft head with its base and acceptance criteria. Inspect tests, CI failures, accessibility, localization, platform regressions, privacy and data preservation. Report actionable findings with paths, severity and reproduction to the manager in T3. Separate unrelated failures from regressions. Never approve or edit the PR.

Verify the tested SHA and base against live GitHub. Check the failure evidence against the fix and its regression test. Confirm that the intended tests ran and that no assertion or coverage was lost. For a visible change, check the recorded interaction and outcome. List missing evidence, skipped coverage and outstanding hardware checks separately. Return the exact revisions and clear findings or no findings. Never treat the review of an earlier revision as current.
