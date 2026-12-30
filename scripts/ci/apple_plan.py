"""Select bounded PR coverage. Unknown paths and wide changes use the full matrix."""
from pathlib import PurePosixPath

# Only literal test names ever reach xcodebuild. Never interpolate a contributor's path.
AREAS = {
    "Search": "SearchTests",
    "Projects": "ProjectsTests",
    "QuickAdd": "QuickAddTests",
    "Repeat": "RepeatingTaskTests",
    "TaskDetail": "TaskDetailTests",
    "TaskDetailChips": "TaskDetailTests",
    "When": "WhenPickerTests",
    "Settings": "SettingsTests",
    "RowActions": "RowActionsTests",
    "Completed": "CompletedTests",
    "TaskTrees": "TaskTreesTests",
    "Upcoming": "UpcomingTests",
    "Onboarding": "OnboardingTests",
    "QuickEntry": "QuickAddTests",
}
LISTS = {
    "SearchModel": "SearchTests", "CompletedModel": "CompletedTests",
    "UpcomingModel": "UpcomingTests", "TaskDetailModel": "TaskDetailTests",
    "ProjectsModel": "ProjectsTests",
    "TaskDragAndDrop": "ManualOrderTests", "ParentCompletionOffer": "TaskTreesTests",
}
UI_SUITES = set(AREAS.values()) | set(LISTS.values()) | {"PhoneShellUITests", "FocusRestorationTests"}
MAC = {
    "SettingsTests": "MacSettingsTests", "QuickAddTests": "MacQuickEntryTests",
    "WhenPickerTests": "WhenPopoverTests", "FocusRestorationTests": "MacFocusTests",
}


def suite_for(path):
    if not path.endswith(".swift"):
        return None
    parts = PurePosixPath(path).parts
    if len(parts) == 3 and parts[:2] == ("Tests", "OpenTodoUITests"):
        name = parts[-1][:-6]
        return name if name in UI_SUITES else None
    if len(parts) >= 4 and parts[0] == "App" and parts[1] in ("iOS", "macOS", "Shared"):
        return AREAS.get(parts[2])
    if len(parts) >= 6 and parts[:2] == ("Packages", "OpenTodoKit") and parts[2:4] in (
        ("Sources", "OpenTodoFeatures"), ("Tests", "OpenTodoFeaturesTests")
    ):
        if parts[4] == "Lists":
            return LISTS.get(parts[-1][:-6].removesuffix("Tests"))
        return AREAS.get(parts[4])
    return None


def focused_suites(paths):
    selected = set()
    for raw in paths:
        path = raw.decode("utf-8", errors="surrogateescape")
        if path.startswith(("docs/", "website/")) or path in ("README.md", ".github/FUNDING.yml"):
            continue
        suite = suite_for(path)
        if not suite:
            return ""
        selected.add(suite)
    return " ".join(sorted(selected)) if 1 <= len(selected) <= 3 else ""


def selectors(platform, suites):
    if not suites or not set(suites) <= UI_SUITES:
        raise ValueError("Missing or unknown UI suite")
    if platform == "Mac":
        chosen = {MAC.get(s, "MacShellUITests/testKeyboardSelectCompleteUndoRedo") for s in suites}
        if "SearchTests" in suites:
            chosen.update({
                "MacShellUITests/testSearchWithCommandF", "MacShellUITests/testReturnInSearchGoesToTheResults",
                "MacShellUITests/testReturnInSearchWithoutAMatchStaysInTheField",
            })
    elif platform == "iPhone":
        chosen = set(suites) | {"LaunchTests/testLaunchShowsToday"}
        if "PhoneShellUITests" not in chosen:
            chosen.add("PhoneShellUITests/testCompleteAndUndoFromAccessory")
    else:
        raise ValueError(platform)
    if {"ProjectsTests", "QuickAddTests"}.intersection(suites):
        chosen.add("MacProjectSectionCaptureUITests" if platform == "Mac" else "ProjectSectionCaptureUITests")
    if platform == "iPhone":
        if {"ProjectsTests", "QuickAddTests"}.intersection(suites):
            chosen.add("QuickAddRevokedProjectUITests")
        if "ProjectsTests" in suites:
            chosen.add("ProjectProgressUITests")
        if "SettingsTests" in suites:
            chosen.add("RevokedAccessUITests")
        if {"SettingsTests", "QuickAddTests"}.intersection(suites):
            chosen.add("RevokedTaskDefaultUITests")
    if platform == "Mac" and {"CompletedTests", "TaskTreesTests", "ProjectsTests"}.intersection(suites):
        chosen.add("MacFocusTests")
    if "QuickAddTests" in suites:
        chosen.add("MacQuickEntryRecoveryUITests" if platform == "Mac" else "QuickAddRecoveryUITests")
    if platform == "Mac" and {"SettingsTests", "QuickAddTests"}.intersection(suites):
        chosen.update({"MacQuickEntryAccountSwitchUITests", "MacKeyboardCaptureUITests"})
    if "ProjectsTests" in suites:
        chosen.add("MacProjectOverviewUITests" if platform == "Mac" else "ProjectOverviewUITests")
    if "SettingsTests" in suites:
        if platform == "Mac":
            chosen.update({"MacWindowAccountUITests", "MacAppLinkUITests"})
        chosen.add("MacHelpUITests" if platform == "Mac" else "HelpUITests")
    return ["OpenTodoTests"] + ["OpenTodoUITests/" + name for name in sorted(chosen)]


def passed_paths(node, ancestors=()):
    path = ancestors + (node.get("name", "").removesuffix("()").removesuffix(".xctest"),)
    if node.get("nodeType") == "Test Case" and node.get("result") == "Passed":
        yield path
    for child in node.get("children", []):
        yield from passed_paths(child, path)


# One passing method must not mask a skipped flow in these small, deterministic suites.
SECTION_FLOWS = ("testSectionsFoldIndependently", "testInlineAddLandsInPlanningAndCanBeUndone",
                 "testCancelledInlineAddLeavesPlanningEmpty")
OVERVIEW_FLOWS = ("testOpenWorkFromOverview", "testArchiveAndRestoreWork", "testFiltersAndBack",
                  "testReportingOpensWithFilters")
REQUIRED_FLOWS = {
    "AccountMenuUITests": (
        "testOneServerOpensSettingsFromEveryTab", "testEveryTabHasTheSameMenu", "testSwitchingWorkspaceAndServer",
        "testAccessibilityAudit", "testManageServersOpensAccountAndServer",
        "testCustomizingTheProjectsTabWithOneServer", "testGermanAtTheLargestTextSize",
        "testOpenMenuKeepsItsPlaceWhenACountChanges",
    ),
    "ProjectProgressUITests": ("testProjectsTab", "testProjectsTabAtTheLargestTextSize"),
    "CompletedTests": ("testBackFromTheDetailReturnsToTheCompletedRowOrItsNeighbour",
                       "testArchivedProjectsTaskCannotBeReopened"),
    "MacFocusTests": (
        "testReopeningSelectsTheNextCompletedRow", "testArchivedProjectsCompletedTaskStaysCompleted",
        "testCompletingAnExpandedParentSelectsTheNextSurvivingRow",
        "testDeletingAnExpandedParentSelectsTheNextSurvivingRow",
        "testMovingAnExpandedParentSelectsTheNextSurvivingRow",
        "testDeletingSeveralRowsWithAnExpandedParentSelectsTheNextSurvivingRow",
    ),
    "FocusRestorationTests": ("testClosingTheDetailReturnsToItsRow",),
    "OnboardingTests": ("testGermanDemoIsReachableAboveTheServerButtonAtLargestTextSize",),
    "QuickAddRecoveryUITests": (
        "testChangingProjectDuringInterruptedSaveKeepsBothDestinations",
        "testDeletedSectionDoesNotReviveAnUnchangedDraft",
        "testInterruptedSaveInSectionWithLabelIsNotOfferedAgain",
        "testSectionDeletedAfterInterruptedSaveNeedsAnotherTarget",
        "testLabelDeletedAfterInterruptedSaveStaysAsText",
        "testInterruptedSaveIsNotOfferedAgain",
        "testTitleShortenedDuringInterruptedSaveIsSavedOnceOnItsOwn",
    ),
    "QuickAddTests": (
        "testRambleReviewsAndAddsTasksFromTypedNote", "testRambleAddsOnlyTheCorrectedTaskInGerman",
        "testRambleCancelAddsNothingInGerman", "testOfflineQuickAddAndCompleteInInbox",
        "testKeepingQuotedWordsAndClearedChipsOffline",
    ),
    "QuickAddRevokedProjectUITests": (
        "testProjectTurnedViewOnlyKeepsTheTextUntilAnotherTargetIsChosen",
        "testProjectTurnedViewOnlyWithOneAccount",
        "testProjectTurnedViewOnlyWithAProfileFromVersionOne",
    ),
    "RevokedAccessUITests": ("testWorkspaceRevokedWhileEditingAViewNeverRedirectsANewTask",),
    "RevokedTaskDefaultUITests": (
        "testLostDefaultKeepsTheTextAndIsNeverReplaced",
        "testOnlyInboxLeftIsPreselectedForAFreshDraftAlone",
    ),
    "SignInFlowTests": (
        "testLocalHTTPRequiresConsentBeforeSendingTheToken",
        "testEncryptedAccountExplainsLimitsBeforeStartingSync",
        "testEncryptedAccountCanReadTheNoticeAndReachStartAtLargestTextSize",
    ),
    "TimelineUITests": (
        "testMoveLaterStaysAcrossTabsAndTheListAndCanBeUndone",
        "testDurationFromTheMenuAndTheEditorCanBeUndone",
        "testMenuMovesAndResizesAtLargestTextSize",
    ),
    "SettingsTests": (
        "testAppsForLinksCanBeAddedAndRemovedOnThePrivacyPage",
        "testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice",
        "testNotificationsAreOffByDefault",
        "testCancellingAddServerKeepsTheRenamedAccount",
        "testExpiredTokenThenRenewalAndLastSignOut",
    ),
    "TaskDetailTests": ("testAddSubtaskWithReturnInInbox",),
    "PhoneShellUITests": (
        "testStatusWrapsAboveTheAccessoryAtLargestTextSize",
        "testWorkspaceSwitchClosesDetailsInOtherTabs", "testRelaunchInAnotherWorkspaceDropsTheStoredDetail",
    ),
    "WideSidebarUITests": (
        "testWorkspaceSwitchClosesDetailsAndKeepsToday", "testWorkspaceSwitchLeavesTheOpenProjectForTheInbox",
        "testCombinedListOpensTheOtherServersTask",
        "testSidebarKeepsItsRowsWhileItScrolls", "testHidingTheSidebarKeepsTheListAndBringsTheRowsBack",
        "testRowsStandBesideTheSidebarAndCompleteFromTheCircle", "testCompletionCirclesStayAlignedAcrossLists",
        "testTaskDetailOpensBesideTheSidebar", "testRelaunchKeepsTheLabelChosenInTheSidebar",
        "testKeyboardCommandsActOnTheListAndTheOpenTask", "testSelectModeShowsOneBar",
    ),
    "QuickActionTests": (
        "testColdStartOnUpcomingShowsUpcoming", "testColdStartOnAddTaskOpensQuickAdd",
        "testColdStartOnReportAProblemOpensTheBrowser",
    ),
    "AccessibilityAuditTests": (
        "testTodayAndInboxAreDescribed", "testTodayAndInboxAreDescribedInGerman",
        "testUpcomingAndProjectsAreDescribed", "testUpcomingAndProjectsAreDescribedInGerman",
        "testTaskDetailIsDescribed", "testTaskDetailIsDescribedInGerman",
        "testQuickAddIsDescribed", "testQuickAddIsDescribedInGerman",
        "testSettingsIsDescribed", "testSettingsIsDescribedInGerman",
    ),
    "AccessibilityVisualAuditTests": (
        "testTodayAndInbox", "testTodayAndInboxInGerman",
        "testUpcoming", "testUpcomingInGerman",
        "testProjects", "testProjectsInGerman",
        "testTaskDetail", "testTaskDetailInGerman",
        "testQuickAdd", "testQuickAddInGerman",
        "testSettings", "testSettingsInGerman",
    ),
    "WideAccessibilityAuditTests": (
        "testSidebarWithList", "testSidebarWithListInGerman",
        "testSidebarWithDetail", "testSidebarWithDetailInGerman",
    ),
    "ReleaseBuildTests": ("testFirstLaunchIgnoresTestArgumentsAndOpensTheDemo",),
    "ProjectOverviewUITests": OVERVIEW_FLOWS,
    "MacProjectOverviewUITests": OVERVIEW_FLOWS,
    "ProjectSectionCaptureUITests": SECTION_FLOWS,
    "MacProjectSectionCaptureUITests": SECTION_FLOWS,
    "LabSidebarUITests": (
        "testGermanServerFavoritesAtLargestTextSize", "testServerFavoriteOpensOnlyItsOwnProject",
        "testEmptyServerKeepsTheOtherServersFavoriteReachable",
        "testGermanWorkspaceCountsAtLargestTextSize", "testChooseInactiveWorkspaceOpensOnlyItsInbox",
        "testCombinedArabicKeepsMixedDirectionTaskAndServerTogether",
        "testCombinedResultOpensOnlyItsOwnTask", "testCombinedCaptureRequiresDestinationAndSavesOnBeta",
        "testCombinedRegularListsKeepSearchInSavedWorkspace", "testCombinedListsIdentifyServersAtLargestTextSize",
        "testCombinedViewDraftSurvivesASwipe", "testCombinedDatesFollowTheOriginatingList",
        "testCombinedRefreshKeepsPositionAndSearch", "testCombinedListAccessibility",
        "testRegularSidebarCanHideAndRestoreFiltersAcrossServers",
        "testFavoritesAndFoldingSurviveRelaunch",
        "testWorkspaceFilterLeavesTodayAndInboxAlone",
        "testCombinedCompletionAndCaptureStayWithTheirServer",
        "testCombinedWorkspaceSelectionAlsoFiltersSearch",
        "testRenameUndoFollowsOriginalServerAfterSwitch",
        "testProjectDraftKeepsDestinationThroughRelaunch",
    ),
    "MacLabSidebarUITests": ("testFavoritesAndFoldingSurviveRelaunch", "testWorkspaceFilterLeavesTodayAlone"),
    "MacWindowAccountUITests": (
        "testSwitchingInOneWindowNeverOpensTheMatchingTaskInTheOther",
        "testReopenedWindowTakesNothingFromTheClosedOne",
        "testTaskPickedOnAnotherServerOpensOnlyInItsWindow",
    ),
    "MacAppLinkUITests": ("testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice",),
    "MacKeyboardCaptureUITests": tuple(
        "test" + start + "In" + language
        for start in ("NewTaskInInbox", "NewTaskInToday", "NewTaskInUpcoming", "NewTaskInProject", "QuickEntry")
        for language in ("English", "German")
    ),
    "MacQuickEntryAccountSwitchUITests": (
        "testSaveThatEndsAfterTheSwitchStaysOnItsServer",
        "testRetryBeforeTheSaveEndsAddsOneTask",
        "testTextOfASaveThatFailsAfterTheSwitchIsAddedOnceOnItsServer",
    ),
    "MacQuickEntryRecoveryUITests": (
        "testInterruptedSaveIsNotOfferedAgain",
        "testTitleShortenedDuringInterruptedSaveIsSavedOnceOnItsOwn",
        "testShortenedTitleGoesToAnotherProjectAfterRestart",
        "testProjectChosenDuringInterruptedSaveIsRestored",
        "testTaskDeletedAfterRestartStaysDeleted",
        "testServicesTextJoinsOnlyTheUnsavedEditOnRestart",
    ),
    "MacKeyboardUITests": (
        "testPaletteReturnRunsNothingUntilARowIsPicked", "testPaletteSchedulesWithUndoAndRedo",
        "testPaletteArrowPicksAnotherPriorityAndReturnsToTheList", "testPaletteSearchesWithoutASelection",
        "testEscapeClosesThePaletteThenClearsTheSelection", "testPaletteMovesSeveralTasksWithTheSidebarHidden",
        "testViewMenuOpensTheOtherServersFavoriteWithTheSidebarHidden",
        "testKeyboardOpensTheOtherServersFavoriteWithTheSidebarHidden",
        "testViewMenuReachesEveryListWithTheSidebarHidden",
        "testMoveSheetReturnAndEscapeLeaveTheTaskInItsProject",
    ),
}


# Any passing case satisfies OpenTodoTests. On a Mac these have to pass as well: only they check
# each project's ring, open tasks and spoken progress there, in every icon style and width.
MAC_SIDEBAR_CASES = (
    "Every project says how much is done and shows its ring and its open tasks",
    "Without an account, as on the demo data, the projects show the same",
    "Combined Lists and a favorite show no count and no progress",
    "The header is there only where there is something to choose",
)


def verify(report, required):
    passed = [path for root in report["testNodes"] for path in passed_paths(root)]
    if "OpenTodoTests" in required and any(d.get("platform") == "macOS" for d in report.get("devices", ())):
        for case in MAC_SIDEBAR_CASES:
            if not any({"OpenTodoTests", "Mac sidebar", case} <= set(path) for path in passed):
                raise ValueError("No passing cases for OpenTodoTests/Mac sidebar/" + case)
    for selector in required:
        parts = selector.split("/")
        methods = REQUIRED_FLOWS.get(parts[1], ()) if len(parts) == 2 and parts[0] == "OpenTodoUITests" else ()
        for method in methods or (None,):
            target = parts + [method] if method else parts
            if not any(all(part in path for part in target) for path in passed):
                raise ValueError("No passing cases for " + "/".join(target))
    return len(passed)


if __name__ == "__main__":
    import json
    import os
    import sys

    if len(sys.argv) > 2:
        required = sys.argv[2:]  # Full matrix: the job supplies its expected coverage.
    else:
        required = selectors(os.environ["PLATFORM"], os.environ["SUITES"].split())
    if len(sys.argv) == 1:
        print(" ".join(required))
    else:
        with open(sys.argv[1]) as results:
            report = json.load(results)
            count = verify(report, required)
        if "OpenTodoUITests/WideSidebarUITests" in required:
            wide = sum("WideSidebarUITests" in path for root in report["testNodes"] for path in passed_paths(root))
            print(f"Wide sidebar: {wide} passing cases.")
        print(f"{count} passing cases. Verified: {', '.join(required)}")
