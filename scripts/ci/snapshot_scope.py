"""Plan compact iPhone and visual checks for public PRs. Use only literal job names and test selectors."""
import json
import os
import re
import subprocess

DESIGN = {"name": "iOS design-system snapshots", "design": True}
RELEASE = {"name": "iOS Release UI", "release": True}
FULL = [DESIGN, {"name": "iOS builds and snapshots", "region": "en_US", "builds": True},
        {"name": "iOS snapshots (de_DE)", "region": "de_DE"}, RELEASE]
BUILDS = {"name": "iOS builds and Release UI", "builds": True, "release": True}
SELECTED = "iOS selected snapshots"

# Xcode's exact Swift Testing identifiers. The result check requires every selected
# method and every recorded argument to pass. Unmapped app views use the whole suite.
SCREENS = {
    "QuickAdd": "quickAddSheet(_:) quickAddSheetEmpty(_:) quickAddOnDuo(_:_:) settingsQuickAdd(_:) rambleConfirmation(_:)",
    "Search": "searchOnDuo(_:_:) searchSkippedOccurrence(_:)",
    "When": "whenPicker(_:) whenPickerEnd(_:) whenPickerChangedTime(_:) deadlineSheet(_:)",
    "Projects": ("projects(_:) projectsWithArchivedProject(_:) projectsRightToLeft(_:) projectsInWorkspace(_:) "
                 "projectsShared(_:) projectsWithOwnPicture(_:) projectsOnDuo(_:_:) projectOnDuo(_:_:) "
                 "regularWidthProjectProgress(_:) regularWidthServers(_:_:) todayWithServers(_:) "
                 "projectsWithServers(_:) switchNotice(_:) "
                 "regularWidthProject(_:_:) projectEditor(_:) projectEditorOnDuo(_:) projectEditorLightSwatches(_:) "
                 "sectionsEditor(_:) sharedProject(_:) sharedProjectWithPictures(_:) viewerProject(_:)"),
    "Settings": ("settings(_:) settingsQuickAdd(_:) settingsTodayUpcoming(_:) settingsCalendarEvents(_:) "
                 "settingsCalendarAccessOff(_:) settingsCalendars(_:) teamNotificationSettings(_:) "
                 "settingsWithOwnPicture(_:) settingsWithInitial(_:) settingsOnDuo(_:_:) appearanceSettingsOnDuo(_:_:)"),
    "TaskDetail": ("taskDetail(_:) taskDetailOnDuo(_:_:) taskDetailNoteDocument(_:) taskDetailFormattedNotes(_:) "
                   "taskDetailEncrypted(_:) taskDetailWhenSuggestion(_:) taskDetailRefused(_:) taskDetailWithLocation(_:) "
                   "taskDetailComments(_:) taskDetailAssignee(_:) addToNote(_:) deadlineSheet(_:)"),
    "Upcoming": "upcoming(_:) upcomingWithCalendarEvents(_:) upcomingOnDuo(_:_:) settingsTodayUpcoming(_:)",
    "SignIn": "localHTTPWarning(_:) signInAfterSignOut(_:) browserLoginReloadHint(_:) signInAgain(_:) signInOnDuo(_:_:)",
    "Completed": "completed(_:)",
    "Trash": "trash(_:)",
    "Where": "whereEditor(_:) locationReminders(_:) locationReminderForm(_:) locationReminderSaveOnDuo(_:)",
}
KIT = "Packages/OpenTodoKit/"


def selection(event, paths, private=False):
    if event != "pull_request" or private or not paths:
        return FULL, True
    design = watch = all_screens = False
    methods = set()
    for path in paths:
        if path.startswith(("Watch/", "Extensions/Watch", "Tests/OpenTodoWatchSnapshotTests/",
                            "Tests/__Snapshots__/Watch", KIT + "Sources/OpenTodoWatchBridge/")):
            watch = True
        elif path.startswith(KIT + "Sources/OpenTodoDesignSystem/"):
            design = all_screens = watch = True
        elif path.startswith(KIT + "Tests/OpenTodoDesignSystemTests/"):
            design = True
        elif path.startswith(("App/iOS/", "App/Shared/")):
            area = path.split("/")[2]
            if area in SCREENS:
                methods.update(SCREENS[area].split())
            else:
                all_screens = True
        elif path.startswith(("Tests/OpenTodoSnapshotTests/", "Tests/__Snapshots__/ScreenSnapshotTests/",
                              "Extensions/Widgets/", "Extensions/Shared/")):
            all_screens = True
        elif path.startswith(("App/macOS/", "Tests/OpenTodoTests/", "Tests/OpenTodoUITests/",
                              "Tests/OpenTodoWatchTests/", KIT + "Tests/", "docs/", "website/",
                              "scripts/", ".github/", "DesignLab/", "TestFlight/", "Spikes/")):
            continue
        elif path.startswith(KIT + "Sources/") and not path.startswith(KIT + "Sources/OpenTodoFixtures/"):
            # Domain logic is covered by package, unit and interaction tests.
            continue
        elif path.endswith(".md") or path in (".gitignore", ".swift-format", "wrangler.jsonc"):
            continue
        else:
            # Fixtures, project/target configuration and unknown shared resources.
            return FULL, True

    if all_screens and design and watch:
        return FULL, True
    # Keep shortened runs distinguishable from full coverage on an identical merge.
    jobs = [BUILDS]
    if design:
        jobs.append(DESIGN)
    if all_screens:
        jobs.extend([{"name": "iOS snapshots (en_US)", "region": "en_US"},
                     {"name": "iOS snapshots (de_DE)", "region": "de_DE"}])
    elif methods:
        jobs.append({"name": SELECTED, "region": "both", "methods": " ".join(sorted(methods))})
    return jobs, watch


# Only existing, reviewed suite files. The tablet and AX5 jobs remain
# mandatory. Public editing runs the wide phone, including extensions of
# WideSidebarUITests in ProjectProgressUITests. Remaining runs app units.
PHONE_GROUPS = ["navigation", "editing", "remaining"]
PHONE_FILES = {
    "QuickAddRecoveryUITests": "navigation",
    "RevokedTaskDefaultUITests": "editing",
    "WideSidebarUITests": "editing",
    "ProjectProgressUITests": "editing",
    "PadAppLinkUITests": "remaining",
    "TimelineUITests": "remaining",
    "AccountMenuUITests": "remaining",
    "QuickActionTests": "remaining",
}


def phone_groups(paths, revision):
    owners = {f"Tests/OpenTodoUITests/{suite}.swift": group for suite, group in PHONE_FILES.items()}
    if not 1 <= len(paths) <= 3 or not all(path in owners for path in paths):
        return PHONE_GROUPS
    # Accept only small, indented changes. File operations, binary patches,
    # changes to declarations and unfamiliar patch lines keep every group.
    patch = subprocess.check_output(["git", "diff", "--no-renames", "--no-color", "--no-ext-diff",
                                     "--no-textconv", "--unified=0", revision, "--", *paths])
    changed = 0
    for line in patch.splitlines():
        if line.startswith((b"diff --git ", b"index ", b"--- a/", b"+++ b/", b"@@ ")):
            continue
        if line[:1] not in (b"+", b"-") or (line[1:].strip() and not line[1:].startswith(b"        ")):
            return PHONE_GROUPS
        if re.search(rb"\b(class|actor|struct|protocol|enum|extension|func|import|typealias)\b|#(if|else|endif)", line):
            return PHONE_GROUPS
        changed += 1
    if not 1 <= changed <= 100:
        return PHONE_GROUPS
    selected = {"remaining", *(owners[path] for path in paths)}
    return [group for group in PHONE_GROUPS if group in selected]


def scheduled_visuals(jobs, phones):
    """Use idle phone queues first for a combined build, keeping visual jobs separate."""
    used = set(phones)
    if any(job.get("region") == "en_US" for job in jobs):
        used.add("mac")
    if any(job.get("region") in ("de_DE", "both") for job in jobs):
        used.add("navigation")
    combined = next((lane for lane in ("navigation", "editing", "mac") if lane not in used), "editing")
    scheduled = []
    for job in jobs:
        if job.get("design"):
            lane = "ipad"
        elif job.get("region"):
            lane = "mac" if job["region"] == "en_US" else "navigation"
        elif job.get("builds"):
            lane = combined
        else:
            lane = "editing"  # Standalone Release UI.
        scheduled.append(dict(job, lane=lane))
    return scheduled


def main():
    event = os.environ["GITHUB_EVENT_NAME"]
    private = os.environ.get("PRIVATE") == "true"
    paths = []
    phones = PHONE_GROUPS
    if event == "pull_request" and not private:
        revision = os.environ["BASE"] + "..." + os.environ["HEAD"]
        raw = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", revision, "--"])
        paths = [os.fsdecode(p) for p in raw.split(b"\0") if p]
        phones = phone_groups(paths, revision)
    jobs, watch = selection(event, paths, private)
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print("phone_groups=" + json.dumps(phones), file=out)
        print("visuals=" + json.dumps({"include": scheduled_visuals(jobs, phones)}), file=out)
        print("watch_snapshots=" + str(watch).lower(), file=out)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
        print("\n### iPhone groups and visual checks\n", file=summary)
        print("- iPhone groups:", ", ".join(phones), file=summary)
        for job in jobs:
            print("-", job["name"], job.get("methods", ""), file=summary)
        print("- Watch snapshots", "enabled" if watch else "omitted", file=summary)


if __name__ == "__main__":
    main()
