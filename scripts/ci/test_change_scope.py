import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

from change_scope import check_site_config, classify, focus_candidates, focus_map, plan


class ChangeScopeTests(unittest.TestCase):
    def test_changelog_and_localized_notes(self):
        files = [b"website/changelog.html", b"website/changelog.xml", b"TestFlight/WhatToTest.en-US.txt"]
        self.assertEqual(classify(files), (False, True))
        self.assertEqual(classify([b"TestFlight/known-limits.de-DE.txt"]), (False, True))

    def test_website_generator_and_hosting(self):
        site = [b"website/index.html", b"wrangler.jsonc", b"scripts/release/roadmap.py",
                b"scripts/release/test_roadmap.py"]
        self.assertEqual(classify(site), (False, False))
        self.assertEqual(classify(site + [b"website/changelog.html"]), (False, True))
        for path in (b"scripts/release/archive.sh", b"scripts/release/roadmap.py.old",
                     b".github/workflows/ci.yml", b"App/View.swift"):
            self.assertEqual(classify(site + [path]), (True, False))

    def test_nested_help_and_assets(self):
        self.assertEqual(classify([b"docs/help/de/index.md", b"docs/help/images/start.png"]), (False, False))

    def test_mixed_changes_and_moves_still_build(self):
        # --no-renames includes the deleted source path when code moves into docs.
        self.assertEqual(classify([b"App/View.swift", b"docs/View.swift"]), (True, False))
        self.assertEqual(classify([b"TestFlight/WhatToTest.en-US.txt", b"App/View.swift"]), (True, True))

    def test_unknown_paths_and_empty_diff_still_build(self):
        for paths in ([], [b"TestFlight/tool.swift"], [b"TestFlight/WhatToTest.en.txt.swift"], [b"docs-old/a"]):
            self.assertEqual(classify(paths), (True, False))


class PlanTests(unittest.TestCase):
    path = b"Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/SearchModel.swift"

    def test_every_approved_path_exists_and_selects_its_suite(self):
        from apple_plan import UI_SUITES
        root = Path(__file__).resolve().parents[2]
        # The workflow checkout omits Packages. Git still indexes the whole tree.
        # Release checks also run in source archives without a Git directory.
        tracked = None
        if (root / ".git").exists():
            tracked = set(subprocess.check_output(
                ["git", "-c", f"safe.directory={root}", "ls-files", "-z"], cwd=root
            ).split(b"\0"))
        for extended in (False, True):
            for path, suite in focus_map(extended).items():
                with self.subTest(path=path, extended=extended):
                    if tracked is None:
                        self.assertTrue((root / path.decode()).is_file())
                    else:
                        self.assertTrue(path in tracked, f"Approved path is absent from Git: {path!r}")
                    self.assertIn(suite, UI_SUITES)
                    stats = b"1\t1\t" + path + b"\0"
                    self.assertEqual(plan("pull_request", [path], stats, extended=extended), ("Focused", False, "", suite))
                    self.assertEqual(plan("main_push", [path], stats, extended=extended)[0], "Full")

    def test_existing_small_feature_only(self):
        names = [self.path]
        stats = b"50\t50\t" + self.path + b"\0"
        self.assertEqual(plan("pull_request", names, stats), ("Focused", False, "", "SearchTests"))
        for changes in (b"", stats.replace(b"50", b"51", 1), b"-\t-\t" + self.path + b"\0"):
            self.assertEqual(plan("pull_request", names, changes)[0], "Full")
        for extra in (b"App/iOS/Search/Search.swift", b"docs/old.swift", b"Tests/__Snapshots__/a.png"):
            self.assertEqual(plan("pull_request", names + [extra], stats)[0], "Full")

    def test_combines_approved_suites_but_never_skips_sensitive_changes(self):
        root = b"Packages/OpenTodoKit/Sources/"
        paths = [self.path, root + b"OpenTodoFeatures/Repeat/RepeatChoices.swift"]
        def route(names):
            stats = b"".join(b"1\t1\t" + path + b"\0" for path in names)
            return plan("pull_request", names, stats)
        self.assertEqual(route(paths), ("Focused", False, "", "RepeatingTaskTests SearchTests"))
        for critical in (b"OpenTodoSync/SyncEngine.swift", b"OpenTodoPersistence/Store.swift",
                         b"OpenTodoFeatures/SignIn/AccountSession.swift", b"OpenTodoAPI/Auth.swift"):
            self.assertEqual(route(paths + [root + critical])[0], "Full")

    def test_small_ui_repairs_run_the_affected_suites(self):
        from apple_plan import selectors
        def route(*names):
            paths = [f"Tests/OpenTodoUITests/{name}.swift".encode() for name in names]
            stats = b"".join(b"2\t1\t" + path + b"\0" for path in paths)
            return plan("pull_request", paths, stats)
        selected = route("ManualOrderTests", "PhoneShellUITests", "SettingsTests")
        self.assertEqual(selected, ("Focused", False, "", "ManualOrderTests PhoneShellUITests SettingsTests"))
        self.assertIn("OpenTodoUITests/MacSettingsTests", selectors("Mac", selected[3].split()))
        for suite in selected[3].split():
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", selected[3].split()))
        for name in ("UIWait", "SignInFlowTests", "UnknownTests", "WideSidebarUITests"):
            self.assertEqual(route("SettingsTests", name)[0], "Full")
        self.assertEqual(route("SettingsTests", "TaskTreesTests", "ProjectsTests", "SearchTests")[0], "Full")
        self.assertEqual(plan("pull_request", [b"Tests/OpenTodoUITests/SettingsTests.swift"])[0], "Full")

    def test_public_features_require_existing_paths_and_exact_suites(self):
        from apple_plan import selectors
        for stem, suite in (("Lists/CompletedModel", "CompletedTests"), ("Lists/UpcomingModel", "UpcomingTests"),
                            ("Lists/TaskTree", "TaskTreesTests"), ("QuickAdd/QuickAddCompletion", "QuickAddTests"),
                            ("QuickAdd/QuickAddTyping", "QuickAddTests"), ("QuickAdd/QuickAddSearchNames", "QuickAddTests"),
                            ("Projects/ProjectsOverviewModel", "ProjectsTests"),
                            ("TaskDetail/SubtaskSteps", "TaskDetailTests"), ("TaskDetail/TaskDetailNotes", "TaskDetailTests")):
            path = f"Packages/OpenTodoKit/Sources/OpenTodoFeatures/{stem}.swift".encode()
            stats = b"1\t1\t" + path + b"\0"
            self.assertEqual(plan("pull_request", [path], stats)[0], "Full")
            self.assertEqual(plan("pull_request", [path], stats, extended=True), ("Focused", False, "", suite))
            self.assertIn("OpenTodoUITests/" + suite, selectors("iPhone", [suite]))
            for invalid in (b"", stats.replace(b"1", b"101", 1)):
                self.assertEqual(plan("pull_request", [path], invalid, extended=True)[0], "Full")
            for event in ("schedule", "main_push", "workflow_dispatch"):
                self.assertEqual(plan(event, [path], stats, extended=True)[0], "Full")

    def test_broader_mapping_is_report_only(self):
        name = b"App/iOS/Search/Search.swift"
        self.assertEqual(plan("pull_request", [name], b"1\t1\t" + name + b"\0")[0], "Full")
        self.assertEqual(plan("pull_request", [])[0], "Full")

    def test_companion_markdown_does_not_consume_the_feature_budget(self):
        docs = [b"README.md", b"docs/guide.md", b"docs/help/de/index.md"]
        paths = docs + [self.path]
        # Modified README plus added/deleted docs (absent from --diff-filter=M).
        stats = b"240\t20\tREADME.md\0" + b"50\t50\t" + self.path + b"\0"
        self.assertEqual(plan("pull_request", paths, stats), ("Focused", False, "", "SearchTests"))
        for invalid in (b"", stats.replace(b"50", b"51", 1)):
            self.assertEqual(plan("pull_request", paths, invalid)[0], "Full")
        for extra in (b"website/index.html", b"docs/a.png", b"App/View.swift", b"docs-old/a.md"):
            self.assertEqual(plan("pull_request", paths + [extra], stats)[0], "Full")

    def test_root_agent_guide_and_role_docs(self):
        docs = [b"AGENTS.md", b"docs/agents/manager.md"]
        for event in ("pull_request", "push", "main_push"):
            self.assertEqual(plan(event, docs[:1])[0], "Content")
            self.assertEqual(plan(event, docs)[0], "Content")
            self.assertEqual(plan(event, docs + [b"scripts/ci/change_scope.py"])[0], "CI")
        for path in (b"App/View.swift", b"App/AGENTS.md", b"AGENTS.md.old", b"unknown"):
            self.assertEqual(plan("pull_request", docs + [path])[0], "Full")
        self.assertEqual(plan("pull_request", docs + [self.path], b"1\t1\t" + self.path + b"\0")[0], "Full")

    def test_main_skips_only_content_and_preserves_release_checks(self):
        self.assertEqual(plan("main_push", [b"docs/guide.md", b"website/index.html"]),
                         ("Content", False, "", ""))
        notes = [b"website/changelog.html"]
        self.assertEqual(plan("main_push", notes), ("Content", True, "", ""))
        self.assertEqual(plan("main_push", notes + [self.path]), ("Full", True, "", ""))
        for paths in ([], [self.path], [b"unknown"]):
            self.assertEqual(plan("main_push", paths)[0], "Full")

    def test_ci_only_and_mixed(self):
        files = [b".github/workflows/ci.yml", b"scripts/ci/partition.py", b"scripts/ci/run-watch-snapshots.sh",
                 b".github/dependabot.yml", b"docs/workflow.md", b"CONTRIBUTING.md"]
        for event in ("pull_request", "main_push", "push"):
            self.assertEqual(plan(event, files)[0], "CI")
        for event in ("schedule", "workflow_dispatch"):
            self.assertEqual(plan(event, files)[0], "Full")
        for extra in (self.path, b"scripts/ci/x25519/main.swift", b"scripts/release/archive.sh",
                      b"App/New.swift", b"scripts/ci/unknown", b"Tests/Snapshots.swift"):
            self.assertEqual(plan("pull_request", files + [extra])[0], "Full")
            self.assertEqual(plan("main_push", files + [extra])[0], "Full")

    def test_four_files_for_one_suite(self):
        paths = sorted(f"Packages/OpenTodoKit/{root}/QuickAdd/{file}{suffix}.swift".encode()
                       for root, suffix in (("Sources/OpenTodoFeatures", ""), ("Tests/OpenTodoFeaturesTests", "Tests"))
                       for file in ("QuickAddRecognition", "QuickAddEditor"))
        stats = b"".join(b"1\t1\t" + path + b"\0" for path in paths)
        self.assertEqual(plan("pull_request", paths, stats)[3], "QuickAddTests")
        self.assertEqual(plan("pull_request", paths, stats.split(b"\0", 1)[1])[0], "Full")

    def test_diff_stats_only_need_mapped_sources(self):
        self.assertEqual(list(focus_candidates([self.path, b"docs/guide.md"])), [self.path])
        for path in (b"App/View.swift", b"Tests/__Snapshots__/screen.png", b".github/workflows/ci.yml"):
            self.assertFalse(focus_candidates([path, self.path], extended=True))

    def test_events(self):
        for event in ("schedule", "workflow_dispatch"):
            self.assertEqual(plan(event, [b"docs/a.md"])[0], "Full")
        self.assertEqual(plan("push", [self.path]), ("Quick", False, "OpenTodoFeatures", ""))
        self.assertEqual(plan("pull_request", [self.path], draft=True)[0], "Quick")
        self.assertEqual(plan("pull_request", [b"docs/roadmap.md"])[0], "Content")
        self.assertEqual(plan("pull_request", [b"website/changelog.html", b"scripts/release/roadmap.py"]),
                         ("Content", True, "", ""))

    def test_static_site_root_and_date(self):
        source = '// site\n{"name":"dayline","assets":{"directory":"./website"},"compatibility_date":"2026-12-01"}'
        check_site_config(source)
        for invalid in (source.replace("./website", "./"), source.replace("12-01", "13-01"), "{"):
            with self.assertRaises(ValueError):
                check_site_config(invalid)


class GitDiffTests(unittest.TestCase):
    """Run the script on real commits: renames, deletions and additions as Git reports them."""
    MODEL = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/SearchModel.swift"
    UPCOMING = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Lists/UpcomingModel.swift"
    REPEAT = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Repeat/RepeatChoices.swift"
    NEW = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/When/WhenPlanner.swift"
    SUITE = "Tests/OpenTodoUITests/SearchTests.swift"
    OTHER = "Tests/OpenTodoUITests/ProjectsTests.swift"
    VIEW = "App/iOS/Search/SearchScreen.swift"
    GUIDE = "docs/guide.md"
    SCRIPT = "scripts/ci/partition.py"
    FOCUSED = ("Focused", "SearchTests")

    @classmethod
    def setUpClass(cls):
        directory = tempfile.TemporaryDirectory()
        cls.addClassCleanup(directory.cleanup)
        cls.root = Path(directory.name)
        # No signing, hooks or repository from the environment that runs the tests.
        cls.env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        cls.env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1")
        cls.git("init", "-q")
        # The script must see both sides of a move whatever Git is configured to detect.
        cls.git("config", "diff.renames", "copies")
        for path in (cls.MODEL, cls.UPCOMING, cls.REPEAT, cls.SUITE, cls.OTHER, cls.VIEW, cls.GUIDE, cls.SCRIPT, "docs/b.png"):
            cls.write(path, "".join(f"{path} {i}\n" for i in range(40)))
        cls.base = cls.commit()

    @classmethod
    def git(cls, *args):
        return subprocess.check_output(["git", "-C", str(cls.root), "-c", "user.name=CI", "-c", "user.email=ci@invalid",
                                        *args], env=cls.env, text=True).strip()

    @classmethod
    def write(cls, path, text):
        file = cls.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text)

    @classmethod
    def commit(cls):
        cls.git("add", "-A")
        cls.git("commit", "-q", "--allow-empty", "-m", "change")
        return cls.git("rev-parse", "HEAD")

    def edit(self, *paths):
        for path in paths:
            self.write(path, (self.root / path).read_text() + "one more line\n")

    def move(self, source, target):
        (self.root / target).parent.mkdir(parents=True, exist_ok=True)
        (self.root / source).replace(self.root / target)

    def route(self, *changes, base=None, owner=False):
        """The route and Focused suites for `changes` committed on top of the base."""
        self.git("checkout", "-q", "-f", "--detach", self.base)
        self.git("clean", "-fdq")
        for change in changes:
            change()
        head = self.commit()
        output = self.root / ".git/output"
        output.write_text("")
        from private_result import OWNER, REPO
        user = dict(id=OWNER if owner else 1)
        repo = dict(full_name=REPO)
        event = self.root / ".git/event.json"
        event.write_text(json.dumps(dict(repository=repo, sender=user, pull_request=dict(
            user=user, draft=False, base=dict(ref="main", sha=base or self.base), head=dict(sha=head, repo=repo)))))
        env = dict(self.env, GITHUB_EVENT_NAME="pull_request", GITHUB_EVENT_PATH=str(event), BASE=base or self.base, HEAD=head, DRAFT="false",
                   MAIN_PUSH="false", GITHUB_OUTPUT=str(output), GITHUB_STEP_SUMMARY=os.devnull)
        subprocess.run([sys.executable, "-B", str(Path(__file__).resolve().with_name("change_scope.py"))],
                       cwd=self.root, env=env, check=True, capture_output=True)
        values = dict(line.split("=", 1) for line in output.read_text().splitlines())
        self.assertEqual(values["full"], str(values["route"] == "Full").lower())
        self.assertEqual(values["code"], str(values["route"] in ("Full", "Focused")).lower())
        return values["route"], values["focus"]

    def test_expanded_scope_on_public_runners_keeps_owner_controller_compatible(self):
        def edit():
            self.edit(self.UPCOMING)
        self.assertEqual(self.route(edit), ("Focused", "UpcomingTests"))
        self.assertEqual(self.route(edit, owner=True), ("Full", ""))
        self.assertEqual(self.route(lambda: self.edit(self.MODEL), owner=True), self.FOCUSED)
        self.assertEqual(self.route(edit, lambda: self.edit(self.SCRIPT)), ("Full", ""))

    def test_small_edits_with_or_without_docs_stay_focused(self):
        self.assertEqual(self.route(lambda: self.edit(self.MODEL)), self.FOCUSED)
        self.assertEqual(self.route(lambda: self.edit(self.MODEL, self.SUITE)), self.FOCUSED)
        for docs in (lambda: self.edit(self.GUIDE), lambda: self.write("docs/new.md", "new"),
                     lambda: (self.root / self.GUIDE).unlink(), lambda: self.move(self.GUIDE, "docs/moved.md")):
            self.assertEqual(self.route(lambda: self.edit(self.MODEL), docs), self.FOCUSED)

    def test_renames_run_everything_even_into_docs_or_scripts(self):
        for source in (self.MODEL, self.SUITE):
            for target in (source.replace("Search", "Find"), "docs/moved.md", "scripts/ci/moved.py", self.OTHER):
                with self.subTest(source=source, target=target):
                    self.assertEqual(self.route(lambda: self.move(source, target)), ("Full", ""))
        for source in (self.GUIDE, self.SCRIPT):
            self.assertEqual(self.route(lambda: self.move(source, self.NEW)), ("Full", ""))

    def test_deleted_added_and_replaced_files_run_everything(self):
        def link():
            (self.root / self.MODEL).unlink()
            (self.root / self.MODEL).symlink_to("RepeatChoices.swift")
        for change in (lambda: (self.root / self.MODEL).unlink(), lambda: (self.root / self.SUITE).unlink(),
                       lambda: self.write(self.NEW, "new"), lambda: self.write(self.SUITE[:-6] + "New.swift", "new"),
                       lambda: (self.root / self.MODEL).write_bytes(b"\0binary"), link):
            self.assertEqual(self.route(change), ("Full", ""))
            self.assertEqual(self.route(change, lambda: self.edit(self.REPEAT)), ("Full", ""))

    def test_mixed_changes_run_everything(self):
        for path in (self.VIEW, self.SCRIPT, "docs/b.png"):
            with self.subTest(path=path):
                self.assertEqual(self.route(lambda: self.edit(self.MODEL, path)), ("Full", ""))

    def test_docs_and_ci_only_changes_build_nothing(self):
        for change in (lambda: self.edit(self.GUIDE), lambda: (self.root / self.GUIDE).unlink(),
                       lambda: self.move(self.GUIDE, "docs/moved.md")):
            self.assertEqual(self.route(change), ("Content", ""))
            self.assertEqual(self.route(change, lambda: self.edit(self.SCRIPT)), ("CI", ""))
        self.assertEqual(self.route(lambda: (self.root / self.SCRIPT).unlink()), ("CI", ""))
        self.assertEqual(self.route(), ("Full", ""))

    def test_newer_commits_on_main_do_not_count(self):
        self.route(lambda: self.edit(self.VIEW))
        main = self.git("rev-parse", "HEAD")
        self.assertEqual(self.route(lambda: self.edit(self.MODEL), base=main), self.FOCUSED)


if __name__ == "__main__":
    unittest.main()
