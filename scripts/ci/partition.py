"""Generate Xcode filters and independently check the expected coverage of each shard."""
import json
from pathlib import Path


def load_groups():
    groups = json.loads(Path(__file__).with_name("test_manifest.json").read_text())
    names = [suite for suites in groups.values() for suite in suites]
    if len(set(names)) != len(names) or any(not name.isidentifier() for name in names):
        raise ValueError("Invalid or duplicate iPhone suite")
    return groups


DRAG = "OpenTodoUITests/ManualOrderTests/testDragReordersInboxWithoutSwipeAction"


ACCENT = "OpenTodoUITests/SettingsTests/testChangeAccentFromTheAccountButton"
ISOLATED = {"drag": DRAG, "accent": ACCENT}

# The full matrix runs these again on a device of their own, on the existing build
# (scripts/ci/run-apple-tests.sh creates it). `largest-text`: the largest text size on a
# 6.1-inch iPhone (audit AX5), the narrowest current one, where the Quick Add chips once
# overlapped. `small-ipad`: the regular-width suites (`wide`) on an iPad mini, like `ipad`,
# the wide shard's iPad Pro, without the flows in SMALL_IPAD_SKIPS.
LARGEST_TEXT = tuple("OpenTodoUITests/" + case for case in (
    "TimelineUITests/testMenuMovesAndResizesAtLargestTextSize",
    "LabSidebarUITests/testGermanServerFavoritesAtLargestTextSize",
    "LabSidebarUITests/testGermanWorkspaceCountsAtLargestTextSize",
    "LabSidebarUITests/testCombinedListsIdentifyServersAtLargestTextSize",
    "OnboardingTests/testGermanDemoIsReachableAboveTheServerButtonAtLargestTextSize",
    "SignInFlowTests/testEncryptedAccountCanReadTheNoticeAndReachStartAtLargestTextSize",
    "PhoneShellUITests/testStatusWrapsAboveTheAccessoryAtLargestTextSize",
    "QuickAddTests/testChipsVisibleAtLargestTextSize",
    "QuickAddTests/testLongTitleScrollsAtLargestTextSize",
    "QuickAddTests/testProjectHintKeepsControlsReachableAtLargestTextSize",
    "QuickAddTests/testProjectHintKeepsControlsReachableAtLargestTextSizeInGerman",
    "TaskDetailTests/testChipsAtLargestTextSizeHaveLabelsAndValues",
))

# Wide flows that only an iPad runs (the hardware keyboard's list and sidebar keys, the menu
# bar's commands); an iPhone at regular width skips them. Both iPad runs require them.
# PAD_SUITE runs only there. The compact `remaining` job also picks it up and skips it.
WIDE = "OpenTodoUITests/WideSidebarUITests/"
PAD_SUITE = "OpenTodoUITests/PadAppLinkUITests"
PAD_FLOWS = tuple(WIDE + method for method in (
    "testKeyboardReturnsToTheListAfterTheTitle", "testKeyboardOpensTheSidebarGroups",
    "testCommandIsDimmedUnderTheWhenSheet", "testEscapeInTheListClosesTheOpenTask",
)) + (PAD_SUITE + "/testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice",)
# Not required on any device: they need a window that turns from compact to regular width,
# so an iPad and an iPhone Duo (the wide run's last choice) skip them.
UNREQUIRED_WIDE = tuple(WIDE + method for method in (
    "testWhenSheetStaysOpenWhileTheLayoutChanges", "testNoteComparisonStaysOpenWhileTheLayoutChanges",
))
# iPad flows the iPad mini leaves out, each with its reason; the iPad Pro still runs them.
SMALL_IPAD_SKIPS = {
    WIDE + "testCommandIsDimmedUnderTheWhenSheet":
        "It checks the sidebar's Today row while a task's detail is open, and on an iPad mini in "
        "portrait the inspector takes the sidebar's place.",
}


def partition(group):
    if group in ISOLATED:
        return ["-only-testing:" + ISOLATED[group]], [ISOLATED[group]]
    if group == "largest-text":
        return ["-only-testing:" + case for case in LARGEST_TEXT], list(LARGEST_TEXT)
    if group == "ipad":
        filters, required = partition("wide")
        return filters + ["-only-testing:" + PAD_SUITE], required + list(PAD_FLOWS)
    if group in ("ipad-sidebar", "ipad-audits"):
        # Partition the full Pro selection, including any future wide suites.
        filters, required = partition("ipad")
        audit = "OpenTodoUITests/WideAccessibilityAuditTests"
        audits = group == "ipad-audits"
        return ([item for item in filters if (item == "-only-testing:" + audit) == audits],
                [item for item in required if (item == audit) == audits])
    if group == "small-ipad":
        filters, required = partition("ipad")
        skipped = ["-skip-testing:" + case for case in SMALL_IPAD_SKIPS]
        return filters + skipped, [case for case in required if case not in SMALL_IPAD_SKIPS]
    groups = load_groups()
    required = ["OpenTodoUITests/" + name for name in groups[group] if name != "PerformanceTests"]
    if group == "remaining":
        # The complement picks up new classes and app unit tests without a manifest edit.
        excluded = [suite for key, suites in groups.items() if key != group for suite in suites]
        return ["-skip-testing:OpenTodoUITests/" + name for name in excluded], ["OpenTodoTests", *required]
    filters = ["-only-testing:OpenTodoUITests/" + name for name in groups[group]]
    if group == "navigation":
        filters.extend("-skip-testing:" + method for method in ISOLATED.values())
    return filters, required


if __name__ == "__main__":
    import sys
    filters, required = partition(sys.argv[1])
    print(" ".join({"filters": filters, "required": required}[sys.argv[2]]))
