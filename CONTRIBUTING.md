# Contributing to Dayline

Start a branch from `main` and open a pull request against `main`. Fork the repository first if you do not have write access. Keep code, comments and pull requests in English and update both English and German interface strings. For questions, early ideas and shared workflows, join [GitHub Discussions](https://github.com/OpenTodoApp/dayline-todo/discussions). For proposed features and bug reports, see the [feedback tracker](https://github.com/OpenTodoApp/dayline-todo/issues).

Use invented data and placeholder addresses in tests and screenshots. Keep credentials, signing files and local configuration out of Git. Report vulnerabilities through [the private channel](SECURITY.md).

Explain the change and how you tested it. Add a `## Changelog` section with a short line starting with `New:`, `Improved:` or `Fixed:`. Use `none` for changes that users will not notice. For interface changes include screenshots in light and dark mode and at the largest text size.

## Fast feedback and full checks

Push to a topic branch or open a draft PR for the short cycle. GitHub builds the Swift package, runs tests and lints on Linux. An isolated change in Features, DesignSystem, WatchBridge or ExtensionBridge runs that target’s tests. Mixed or broader changes run the full Linux suite. An open PR handles its own pushes, and a newer commit cancels its predecessor.

Mark the PR ready for review to run the required checks for its current revision. Switch back to draft before another round of edits.

- Changes confined to `README.md`, `docs/`, `.github/FUNDING.yml`, `website/`, `wrangler.jsonc`, `scripts/release/roadmap.py` and `scripts/release/test_roadmap.py` use the short checks without building the app. The Roadmap page check still tests generator changes and edits to its input, `docs/roadmap.md`. Both sides of a rename count.
- A small edit to the features listed in [the CI planner](scripts/ci/change_scope.py) runs the full Linux suite and lint, Mac feature and app tests, and an iPhone launch test plus the relevant screen suite. The limit is six existing files, three suites and 100 lines added and deleted in total. Accompanying changes to `README.md` and Markdown files under `docs/` do not count toward either limit. The list includes search, project outlines, Quick Add parsing, repeat choices, task details, date selection, feedback links and row actions.
- Workflow and CI tooling changes alone run workflow lint, script tests and scope checks on Linux. Mixed changes retain app coverage.
- For small edits confined to existing [allowlisted UI test files](scripts/ci/snapshot_scope.py), the public workflow can omit unrelated compact iPhone groups. The scope summary names the groups. Shared helpers and mixed changes keep all three.
- All other code changes require the full test matrix. This includes changes to authentication, sync, storage, app views, the Watch app, localization and snapshots. A label cannot select a shorter run. The matrix also covers a 6.1-inch iPhone at the largest text size, an iPad mini and a Release build of the iPhone app.

A compiler warning fails every Apple build. Fix the warning instead of silencing it.

**Full CI** runs on every push to `main`, nightly at 01:37 UTC and on manual dispatch. Main skips duplicate app builds for content, CI tooling and verified merges of fully tested PRs. See [CI routing](docs/workflow.md#ci). For TestFlight, run **Actions → Release CI → Run workflow** on `main`. The latest Release CI run for the exact revision must pass before upload.

Public pull requests use GitHub-hosted Linux and macOS runners. A maintainer must approve workflows from outside contributors. The Mac job uses Xcode 27.2 and runs the simulator and desktop tests without release credentials. A maintainer reviews each change before merging. See the [Code of Conduct](CODE_OF_CONDUCT.md).
