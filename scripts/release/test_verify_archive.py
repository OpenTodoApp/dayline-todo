#!/usr/bin/env python3
"""Tests for verify_archive.py on hand-made archive folders (no Xcode needed).

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import contextlib
import io
import json
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import verify_archive  # noqa: E402

GROUPS = verify_archive.APP_GROUPS

BUNDLE_ID = "org.sample.todo"
BUILD = "20261208.905"
IOS_GROUP = "group.org.sample.todo"
# The Watch's own App Group (audit G-20): the iPhone's plus .watch.
WATCH_GROUP = f"{IOS_GROUP}.watch"
MAC_GROUP = "ABCDE12345.org.sample.todo"
# The Mac app's own Keychain access group in Release (App/OpenTodo-Mac.entitlements).
MAC_KEYCHAIN = {"keychain-access-groups": ["ABCDE12345.org.sample.todo"]}
# Time Sensitive Notifications, which every signed Release app has and no extension (issue #44).
TIME_SENSITIVE = {verify_archive.TIME_SENSITIVE: True}
# The microphone, for Ramble (issue #11): the signed Mac app may use it, no extension.
AUDIO_INPUT = {verify_archive.AUDIO_INPUT: True}
PRIVACY = {
    "NSPrivacyTracking": False,
    "NSPrivacyTrackingDomains": [],
    "NSPrivacyCollectedDataTypes": [],
    "NSPrivacyAccessedAPITypes": [{
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
        "NSPrivacyAccessedAPITypeReasons": ["CA92.1"],
    }],
}
APP_PRIVACY = {
    **PRIVACY,
    "NSPrivacyAccessedAPITypes": [*PRIVACY["NSPrivacyAccessedAPITypes"], {
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
        "NSPrivacyAccessedAPITypeReasons": ["C617.1"],
    }],
}


def write_plist(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("wb") as file:
        plistlib.dump(value, file)


def app_info(**overrides) -> dict:
    info = {
        "UIDeviceFamily": [1, 2],
        "CFBundleName": "Dayline",
        "CFBundleDisplayName": "Dayline",
        "CFBundleExecutable": "Dayline",
        "CFBundleIdentifier": BUNDLE_ID,
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": BUILD,
        "OpenTodoDefaultServerURL": "",
        "OpenTodoKeychainAccessGroup": "",
        "NSLocalNetworkUsageDescription": "Sync tasks with your local server.",
        "NSMicrophoneUsageDescription": "Records a note while you speak.",
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
        "OpenTodoAppGroup": IOS_GROUP,
    }
    info.update(overrides)
    return info


def mac_info(**overrides) -> dict:
    return app_info(**{"OpenTodoAppGroup": MAC_GROUP, **overrides})


def widgets_info(app: dict, **overrides) -> dict:
    """The widget extension's Info.plist matching the app's."""
    info = {
        "UIDeviceFamily": [1, 2],
        "CFBundleDisplayName": "Dayline",
        "CFBundleIdentifier": f"{app['CFBundleIdentifier']}.widgets",
        "CFBundleShortVersionString": app["CFBundleShortVersionString"],
        "CFBundleVersion": BUILD,
        "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        "OpenTodoAppGroup": app.get("OpenTodoAppGroup", ""),
    }
    info.update(overrides)
    return info


def share_info(app: dict, **overrides) -> dict:
    """The Share extension's Info.plist matching the app's."""
    info = {
        "UIDeviceFamily": [1, 2],
        "CFBundleDisplayName": "Dayline",
        "CFBundleIdentifier": f"{app['CFBundleIdentifier']}.share",
        "CFBundleShortVersionString": app["CFBundleShortVersionString"],
        "CFBundleVersion": BUILD,
        "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"},
        "OpenTodoAppGroup": app.get("OpenTodoAppGroup", ""),
    }
    info.update(overrides)
    return info


def complication_info(watch: dict, **overrides) -> dict:
    """The Watch complication's Info.plist matching the Watch app's, with its App Group."""
    info = {
        "CFBundleDisplayName": "Dayline",
        "CFBundleIdentifier": f"{watch['CFBundleIdentifier']}.widgets",
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": BUILD,
        "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        "OpenTodoAppGroup": watch.get("OpenTodoAppGroup", ""),
    }
    info.update(overrides)
    return info


def watch_info(**overrides) -> dict:
    info = {
        "CFBundleDisplayName": "Dayline",
        "CFBundleIdentifier": f"{BUNDLE_ID}.watchkitapp",
        "CFBundleShortVersionString": "0.1.0",
        "CFBundleVersion": BUILD,
        "WKCompanionAppBundleIdentifier": BUNDLE_ID,
        "OpenTodoAppGroup": WATCH_GROUP,
    }
    info.update(overrides)
    return info


class VerifyArchiveTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.root = Path(self._temp.name)
        self.archive = self.root / "OpenTodo.xcarchive"

    def tearDown(self) -> None:
        self._temp.cleanup()

    @property
    def app(self) -> Path:
        return self.archive / "Products" / "Applications" / "Dayline.app"

    def make_ios(
        self, info: dict | None = None, watch: dict | None = None, watch_privacy: bool = True,
        widgets: dict | None = None, with_widgets: bool = True, widgets_privacy: bool = True,
        share: dict | None = None, with_share: bool = True, share_privacy: bool = True,
        complication: dict | None = None, with_complication: bool = True, complication_privacy: bool = True,
    ) -> None:
        info = info or app_info()
        watch = watch or watch_info()
        write_plist(self.app / "Info.plist", info)
        write_plist(self.app / "PrivacyInfo.xcprivacy", APP_PRIVACY)
        (self.app / "Dayline").write_bytes(b"\x00binary\x00")
        watch_app = self.app / "Watch" / "OpenTodoWatch.app"
        write_plist(watch_app / "Info.plist", watch)
        if watch_privacy:
            write_plist(watch_app / "PrivacyInfo.xcprivacy", PRIVACY)
        if with_complication:
            extension = watch_app / "PlugIns" / "OpenTodoWatchComplication.appex"
            write_plist(extension / "Info.plist", complication or complication_info(watch))
            if complication_privacy:
                write_plist(extension / "PrivacyInfo.xcprivacy", PRIVACY)
        for name, present, extension_info, privacy in (
            ("OpenTodoWidgets.appex", with_widgets, widgets or widgets_info(info), widgets_privacy),
            ("OpenTodoShare.appex", with_share, share or share_info(info), share_privacy),
        ):
            if not present:
                continue
            extension = self.app / "PlugIns" / name
            write_plist(extension / "Info.plist", extension_info)
            if privacy:
                write_plist(extension / "PrivacyInfo.xcprivacy", PRIVACY)

    def make_mac(
        self, info: dict | None = None, widgets: dict | None = None, with_widgets: bool = True,
        widgets_privacy: bool = True, share: dict | None = None, with_share: bool = True,
        share_privacy: bool = True,
    ) -> None:
        info = info or mac_info()
        contents = self.app / "Contents"
        write_plist(contents / "Info.plist", info)
        write_plist(contents / "Resources" / "PrivacyInfo.xcprivacy", APP_PRIVACY)
        (contents / "MacOS").mkdir(parents=True)
        (contents / "MacOS" / "Dayline").write_bytes(b"\x00binary\x00")
        for name, present, extension_info, privacy in (
            ("OpenTodoWidgets.appex", with_widgets, widgets or widgets_info(info), widgets_privacy),
            ("OpenTodoShare.appex", with_share, share or share_info(info), share_privacy),
        ):
            if not present:
                continue
            extension = contents / "PlugIns" / name / "Contents"
            write_plist(extension / "Info.plist", extension_info)
            if privacy:
                write_plist(extension / "Resources" / "PrivacyInfo.xcprivacy", PRIVACY)

    def entitlements(self, name: str, value: dict) -> Path:
        path = self.root / f"{name}.entitlements.plist"
        write_plist(path, value)
        return path

    def run_verify(self, platform: str, **kwargs) -> tuple[int, str]:
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            failures = verify_archive.verify(self.archive, platform, BUILD, **kwargs)
        return failures, output.getvalue()

    # A clean archive

    def test_clean_ios_archive_passes(self) -> None:
        self.make_ios()
        failures, output = self.run_verify(
            "ios",
            app_entitlements=self.entitlements(
                "app", {"application-identifier": "X.y", GROUPS: [IOS_GROUP], **TIME_SENSITIVE}),
            watch_entitlements=self.entitlements("watch", {GROUPS: [WATCH_GROUP]}),
            widgets_entitlements=self.entitlements("widgets", {GROUPS: [IOS_GROUP]}),
            share_entitlements=self.entitlements("share", {GROUPS: [IOS_GROUP]}),
            complication_entitlements=self.entitlements("complication", {GROUPS: [WATCH_GROUP]}))
        self.assertEqual(failures, 0, output)
        self.assertNotIn("FAIL", output)
        self.assertIn("ok    ios: OpenTodoWidgets.appex embedded in the app", output)
        self.assertIn("ok    ios: OpenTodoShare.appex embedded in the app", output)
        self.assertIn("ok    ios: OpenTodoWatchComplication.appex embedded in the Watch app", output)
        self.assertIn("ok    ios: Share extension has no push entitlement", output)
        self.assertIn("ok    ios: app has Time Sensitive Notifications", output)
        for extension in ("widget extension", "Share extension", "Watch complication"):
            self.assertIn(f"ok    ios: {extension} has no Time Sensitive Notifications", output)
        self.assertNotIn("Watch app has Time Sensitive", output, "the Watch app is not asked")
        self.assertIn("ok    ios: Watch complication has no Keychain access group", output)
        self.assertIn("ok    ios: microphone purpose set", output)
        self.assertNotIn("ios: app may use the microphone", output, "iOS has no entitlement for it")
        for extension in ("widget extension", "Share extension", "Watch complication"):
            self.assertIn(f"ok    ios: {extension} has no microphone purpose", output)
            self.assertIn(f"ok    ios: {extension} has no microphone entitlement", output)
        self.assertIn("ok    ios: Watch app has the Watch's App Group (OpenTodoAppGroup)", output)
        self.assertIn("ok    ios: Watch app entitlements contain the App Group", output)
        self.assertIn("ok    ios: Watch complication uses the Watch app's App Group", output)
        self.assertIn("ok    ios: Watch complication entitlements contain the App Group", output)

    def test_ios_requires_both_device_families_in_app_and_extensions(self) -> None:
        for target in ("info", "widgets", "share"):
            for families in ([1], [2], None):
                with self.subTest(target=target, families=families):
                    app = app_info()
                    plist = {"info": app, "widgets": widgets_info(app), "share": share_info(app)}[target]
                    if families is None:
                        del plist["UIDeviceFamily"]
                    else:
                        plist["UIDeviceFamily"] = families
                    self.make_ios(**{target: plist})
                    failures, output = self.run_verify("ios")
                    self.assertEqual(failures, 1, output)
                    self.assertIn("UIDeviceFamily", output)

    def test_clean_mac_archive_passes(self) -> None:
        self.make_mac()
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            "com.apple.application-identifier": "X.y", GROUPS: [MAC_GROUP], **MAC_KEYCHAIN, **TIME_SENSITIVE,
            **AUDIO_INPUT,
        }
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements("app", mac),
            widgets_entitlements=self.entitlements(
                "widgets", {"com.apple.security.app-sandbox": True, GROUPS: [MAC_GROUP]}),
            share_entitlements=self.entitlements(
                "share", {"com.apple.security.app-sandbox": True, GROUPS: [MAC_GROUP]}))
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    macos: app declares a Keychain access group (data protection keychain)", output)
        self.assertIn("ok    macos: app has Time Sensitive Notifications", output)
        for extension in ("widget extension", "Share extension"):
            self.assertIn(f"ok    macos: {extension} has no Time Sensitive Notifications", output)
            self.assertIn(f"ok    macos: {extension} has no microphone purpose", output)
            self.assertIn(f"ok    macos: {extension} has no microphone entitlement", output)
        self.assertIn("ok    macos: microphone purpose set", output)
        self.assertIn("ok    macos: app may use the microphone", output)
        self.assertIn("ok    macos: OpenTodoWidgets.appex embedded in the app", output)
        self.assertIn("ok    macos: Share extension makes no outgoing connections", output)
        self.assertNotIn("Watch complication", output, "the Mac app has no Watch app")

    def test_release_app_plist_matches_the_local_transport_policy(self) -> None:
        root = Path(__file__).resolve().parents[2]
        info = verify_archive.load_plist(root / "Config/OpenTodo-Info.plist")
        self.make_ios(app_info(
            NSAppTransportSecurity=info["NSAppTransportSecurity"],
            NSLocalNetworkUsageDescription=info["NSLocalNetworkUsageDescription"],
        ))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)

    def test_extra_ats_keys_fail_for_the_app(self) -> None:
        for key, value in {
            "NSAllowsArbitraryLoads": True,
            "NSAllowsArbitraryLoadsInWebContent": True,
            "NSAllowsArbitraryLoadsForMedia": True,
            "NSExceptionDomains": {"10.0.0.0/8": {"NSExceptionAllowsInsecureHTTPLoads": True}},
        }.items():
            with self.subTest(key=key):
                info = app_info()
                info["NSAppTransportSecurity"][key] = value
                self.make_ios(info)
                failures, output = self.run_verify("ios")
                self.assertEqual(failures, 1, output)
                self.assertIn("FAIL  ios: ATS sets only NSAllowsLocalNetworking", output)

    def test_missing_local_network_settings_fail_for_the_app(self) -> None:
        self.make_mac(app_info(NSAppTransportSecurity={}, NSLocalNetworkUsageDescription=" "))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  macos: ATS sets only NSAllowsLocalNetworking", output)
        self.assertIn("FAIL  macos: local network purpose set", output)

    def test_local_network_settings_fail_for_the_watch(self) -> None:
        self.make_ios(watch=watch_info(
            NSAppTransportSecurity={"NSAllowsLocalNetworking": True},
            NSLocalNetworkUsageDescription="Sync tasks with your local server.",
        ))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: Watch app uses default ATS", output)
        self.assertIn("FAIL  ios: Watch app has no local network purpose", output)

    # Server address

    def test_server_url_in_info_plist_fails(self) -> None:
        self.make_mac(mac_info(OpenTodoDefaultServerURL="https://todo.sample.test"))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 1)
        self.assertIn("FAIL  macos: no default server URL", output)
        self.assertNotIn("todo.sample.test", output, "the host must never be printed")

    def test_whitespace_server_url_passes(self) -> None:
        self.make_ios(app_info(OpenTodoDefaultServerURL="  "))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)

    def test_debug_host_anywhere_in_the_app_fails_without_printing_it(self) -> None:
        self.make_ios()
        (self.app / "Dayline").write_bytes(b"\x00prefix TODO.DebugHost.TEST/api\x00")
        failures, output = self.run_verify("ios", forbidden_text="https://todo.debughost.test/")
        self.assertEqual(failures, 1)
        self.assertIn("found in 1 file(s)", output)
        self.assertNotIn("debughost", output.lower())

    def test_forbidden_text_without_scheme_is_a_host(self) -> None:
        self.assertEqual(verify_archive.forbidden_needles("todo.sample.test/x"), [b"todo.sample.test"])
        self.assertEqual(verify_archive.forbidden_needles("  "), [])
        self.assertEqual(verify_archive.forbidden_needles("https://Todo.Sample.test:8443"), [b"todo.sample.test"])

    # Labs, names, privacy manifests

    def test_labs_code_strings_and_help_fail(self) -> None:
        for name, data in (
            ("OpenTodo", b"\x00LabsAccessGate\x00"), ("OpenTodo", b"labs-multi-server-toggle"),
            ("de.lproj/MultiServer.strings", b""), ("en.lproj/Labs.strings", b""), ("Guide/en/labs.md", b""),
        ):
            with self.subTest(name=name, data=data):
                self.make_ios()
                path = self.app / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
                failures, output = self.run_verify("ios")
                self.assertEqual(failures, 1, output)
                self.assertIn("FAIL  ios: Labs is not in the app", output)
                self.assertIn(name, output)
                path.unlink()

    def test_retired_labs_credentials_service_is_not_labs(self) -> None:
        # Release builds remove what Labs left in the Keychain once (RetiredLabsCredentials,
        # audit I-10), so they carry that service's name on purpose.
        self.make_ios()
        (self.app / "Dayline").write_bytes(b"\x00Dayline Labs multi-server credentials\x00")
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    ios: Labs is not in the app", output)

    def test_test_doubles_and_test_launch_hooks_fail(self) -> None:
        # Fake sign-in and the UI tests' launch arguments belong to Debug builds (audit I-14).
        for platform, binary in (("ios", "Dayline"), ("macos", "Contents/MacOS/Dayline")):
            self.archive = self.root / f"{platform}.xcarchive"
            self.make_ios() if platform == "ios" else self.make_mac()
            for data in (
                b"\x0017FakeSignInService\x00", b"--sign-in-scenario=", b"\x00--show-sign-in\x00",
                b"--ramble-available", b"--fixture-database-retry", b"OpenTodoResetSettings",
                b"OpenTodoResetQuickAddDraft", b"OpenTodoResetWorkCompleted", b"OpenTodoResetHomeCompleted",
                b"OpenTodoResetNavigation", b"OpenTodoQuickAction", b"--quick-actions-fixture-count",
            ):
                with self.subTest(platform=platform, data=data):
                    (self.app / binary).write_bytes(b"\x00binary\x00" + data)
                    failures, output = self.run_verify(platform)
                    self.assertEqual(failures, 1, output)
                    self.assertIn(f"FAIL  {platform}: test code is not in the app", output)
                    self.assertIn(f"found in {binary} (Debug builds only", output)
            (self.app / binary).write_bytes(b"\x00binary\x00")
            failures, output = self.run_verify(platform)
            self.assertEqual(failures, 0, output)
            self.assertIn(f"ok    {platform}: test code is not in the app", output)

    def test_the_removed_ramble_placeholder_fails_but_ramble_itself_passes(self) -> None:
        # Debug builds had a placeholder (WP-52, U7) until Ramble shipped (issue #11): its view must
        # not come back. Ramble's own code and texts are no sign of it.
        for platform, binary, resources in (
            ("ios", "Dayline", ""), ("macos", "Contents/MacOS/Dayline", "Contents/Resources/"),
        ):
            self.archive = self.root / f"{platform}.xcarchive"
            self.make_ios() if platform == "ios" else self.make_mac()
            for data in (b"\x00RamblePlaceholderView\x00", b"\x00ramble-placeholder\x00"):
                with self.subTest(platform=platform, data=data):
                    (self.app / binary).write_bytes(b"\x00binary\x00" + data)
                    failures, output = self.run_verify(platform)
                    self.assertEqual(failures, 1, output)
                    self.assertIn(f"FAIL  {platform}: the Ramble placeholder is not in the app", output)
                    self.assertIn(f"found in {binary} (Ramble replaced it, issue #11)", output)
            (self.app / binary).write_bytes(b"\x00RamblePresenter\x00RambleSheet\x00ramble-add-task\x00")
            for table, texts in (
                ("Ramble", ("Ramble", "Start Recording", "Find Tasks")),
                ("QuickAdd", ("Ramble",)),
                ("Settings", ("Ramble",)),
                ("Mac", ("New Task with Ramble…",)),
            ):
                path = self.app / f"{resources}en.lproj" / f"{table}.strings"
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(plistlib.dumps({text: text for text in texts}))
            failures, output = self.run_verify(platform)
            self.assertEqual(failures, 0, output)
            self.assertIn(f"ok    {platform}: the Ramble placeholder is not in the app", output)

    def test_everything_installed_is_named_dayline(self) -> None:
        app, watch = app_info(), watch_info()
        old = {"CFBundleDisplayName": "OpenTodo"}
        self.make_ios(
            app_info(**old), watch_info(**old), widgets=widgets_info(app, **old), share=share_info(app, **old),
            complication=complication_info(watch, **old))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 5, output)
        self.assertIn("FAIL  ios: Watch complication is named Dayline", output)

    def test_targets_that_link_the_design_system_declare_user_defaults(self) -> None:
        self.make_ios()
        empty = {**PRIVACY, "NSPrivacyAccessedAPITypes": []}
        for folder in ("", "Watch/OpenTodoWatch.app", "PlugIns/OpenTodoWidgets.appex", "PlugIns/OpenTodoShare.appex"):
            write_plist(self.app / folder / "PrivacyInfo.xcprivacy", empty)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 4, output)
        self.assertIn("FAIL  ios: widget extension privacy manifest declares UserDefaults (CA92.1)", output)

    def test_privacy_manifests_in_the_repository_declare_user_defaults(self) -> None:
        root = Path(__file__).resolve().parents[2]
        for name in ("App/Shared", "Watch", "Extensions/Widgets"):
            manifest = verify_archive.load_plist(root / name / "PrivacyInfo.xcprivacy")
            self.assertEqual(manifest, APP_PRIVACY if name == "App/Shared" else PRIVACY, name)

    def test_app_declares_database_file_metadata_access(self) -> None:
        self.make_ios()
        write_plist(self.app / "PrivacyInfo.xcprivacy", PRIVACY)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: app privacy manifest declares FileTimestamp (C617.1)", output)

    # Build number, bundle IDs, versions

    def test_wrong_build_number_fails(self) -> None:
        self.make_ios(app_info(CFBundleVersion="1"), watch_info(CFBundleVersion="1"))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 2, output)

    def test_placeholder_bundle_id_fails(self) -> None:
        info = mac_info()
        self.make_mac(mac_info(CFBundleIdentifier="com.example.opentodo"), widgets=widgets_info(info))
        failures, output = self.run_verify("macos")
        # The widget extension's ID no longer matches either.
        self.assertEqual(failures, 2, output)
        self.assertIn("bundle ID is not the placeholder", output)

    def test_watch_bundle_id_and_companion_must_match_the_app(self) -> None:
        self.make_ios(watch=watch_info(CFBundleIdentifier="org.other.watchkitapp", WKCompanionAppBundleIdentifier="x"))
        failures, _ = self.run_verify("ios")
        self.assertEqual(failures, 2)

    # Expected bundle ID (issue #180: archives signed as an outdated ID passed every check)

    def test_bundle_ids_are_hidden_with_no_expected_id(self) -> None:
        self.make_ios()
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)
        self.assertNotIn(BUNDLE_ID, output)

    def test_expected_bundle_id_passes_on_ios_and_mac(self) -> None:
        self.make_ios()
        failures, output = self.run_verify("ios", expected_bundle_id=BUNDLE_ID)
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    ios: app bundle ID matches the expected ID", output)
        self.assertIn("ok    ios: Watch bundle ID matches the expected ID", output)

        self.archive = self.root / "Mac.xcarchive"
        self.make_mac()
        failures, output = self.run_verify("macos", expected_bundle_id=BUNDLE_ID)
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    macos: app bundle ID matches the expected ID", output)

    def test_archive_with_another_bundle_id_fails_without_exposing_signing_values(self) -> None:
        old = "test.sentinel.archived"
        team = "SYNTEAM002"
        self.make_ios(
            app_info(CFBundleIdentifier=old, OpenTodoKeychainAccessGroup=f"{team}.{old}"),
            watch_info(CFBundleIdentifier=f"{old}.watchkitapp", WKCompanionAppBundleIdentifier=old))
        failures, output = self.run_verify(
            "ios", expected_bundle_id=BUNDLE_ID,
            app_entitlements=self.entitlements(
                "sentinel", {"keychain-access-groups": [f"{team}.{old}"], GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: app bundle ID matches the expected ID", output)
        self.assertIn("FAIL  ios: Watch bundle ID matches the expected ID", output)
        for sentinel in (BUNDLE_ID, old, team):
            self.assertNotIn(sentinel, output)
        # Without an expected ID the same archive passes: only the placeholder is caught.
        failures, _ = self.run_verify("ios")
        self.assertEqual(failures, 0)

    def test_mac_archive_with_another_bundle_id_fails(self) -> None:
        self.make_mac(app_info(CFBundleIdentifier="org.sample.oldtodo"))
        failures, output = self.run_verify("macos", expected_bundle_id=BUNDLE_ID)
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  macos: app bundle ID matches the expected ID", output)
        self.assertNotIn("org.sample.oldtodo", output)

    def test_watch_with_another_bundle_id_fails_against_the_expected_id(self) -> None:
        self.make_ios(watch=watch_info(CFBundleIdentifier=f"{BUNDLE_ID}.watch"))
        failures, output = self.run_verify("ios", expected_bundle_id=BUNDLE_ID)
        # Not the app's plus .watchkitapp, and not the expected Watch ID.
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: Watch bundle ID matches the expected ID", output)
        self.assertNotIn(BUNDLE_ID, output)
        self.assertIn("ok    ios: app bundle ID matches the expected ID", output)

    def test_expected_bundle_id_must_be_an_app_bundle_id(self) -> None:
        problem = verify_archive.expected_bundle_id_problem
        self.assertIsNone(problem("com.example.opentodo"))
        self.assertIsNone(problem("com.example-name.open-todo2"))
        self.assertIn("without .watchkitapp", problem("com.example.opentodo.watchkitapp"))
        for bad in ("opentodo", "com.example.", "com example.opentodo", ".com.example", ""):
            self.assertIsNotNone(problem(bad), bad)

    def test_watch_version_must_match_the_app(self) -> None:
        self.make_ios(watch=watch_info(CFBundleShortVersionString="0.2.0"))
        failures, _ = self.run_verify("ios")
        self.assertEqual(failures, 1)

    def test_missing_watch_app_fails(self) -> None:
        self.make_mac()
        # An iOS check on a Mac-shaped bundle finds neither Info.plist nor Watch app.
        failures, _ = self.run_verify("ios")
        self.assertGreaterEqual(failures, 1)

    def test_mac_dock_name_must_match_display_name(self) -> None:
        self.make_mac(mac_info(CFBundleName="OpenTodo"))
        failures, output = self.run_verify("macos")
        self.assertIn("FAIL  macos: CFBundleName is Dayline", output)
        self.assertGreaterEqual(failures, 1)

    # App Intent texts (ITMS-90626: App Store Connect refuses "Apple" in them, build 20261218.350)

    def write_intents(self, bundle: Path, key: str, translations: dict[str, str], *, utf16: bool = False) -> None:
        """App Intents metadata in `bundle` with one description, and its tables in en and de."""
        metadata = bundle / "Metadata.appintents" / "extract.actionsdata"
        metadata.parent.mkdir(parents=True, exist_ok=True)
        metadata.write_text(json.dumps({"actions": {"NewTaskIntent": {
            "title": {"key": "New Task", "table": "WatchShared", "alternatives": []},
            "descriptionMetadata": {"descriptionText": {"key": key, "table": "WatchShared", "alternatives": []}},
            "identifier": "com.apple.sample.NewTaskIntent",
        }}}), encoding="utf-8")
        for language, value in translations.items():
            table = bundle / f"{language}.lproj" / "WatchShared.strings"
            table.parent.mkdir(parents=True, exist_ok=True)
            if utf16:
                xml = plistlib.dumps({"New Task": "New Task", key: value}).decode("utf-8")
                table.write_bytes(xml.replace('encoding="UTF-8"', 'encoding="UTF-16"').encode("utf-16"))
            else:
                table.write_bytes(plistlib.dumps({"New Task": "New Task", key: value}, fmt=plistlib.FMT_BINARY))

    def test_intent_text_with_apple_fails(self) -> None:
        self.make_ios()
        watch = self.app / "Watch" / "OpenTodoWatch.app"
        self.write_intents(watch, "Opens Dayline on your Apple Watch.", {"en": "Opens Dayline on your Apple Watch."})
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn('FAIL  ios: no App Intent text contains "Apple"', output)
        self.assertIn("Dayline.app/Watch/OpenTodoWatch.app: 'Opens Dayline on your Apple Watch.'", output)
        self.assertIn("ITMS-90626", output)

    def test_intent_translation_with_apple_fails(self) -> None:
        self.make_ios()
        extension = self.app / "Watch" / "OpenTodoWatch.app" / "PlugIns" / "OpenTodoWatchComplication.appex"
        self.write_intents(extension, "Opens Dayline.", {"en": "Opens Dayline.", "de": "Öffnet Dayline auf der APPLE Watch."})
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("'Öffnet Dayline auf der APPLE Watch.'", output)

    def test_intent_text_in_utf16_mac_table_fails(self) -> None:
        self.make_mac()
        self.write_intents(
            self.app / "Contents" / "Resources", "Adds a task.", {"de": "Fügt auf dem Apple-Gerät eine Aufgabe hinzu."},
            utf16=True)
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 1, output)
        self.assertIn("'Fügt auf dem Apple-Gerät eine Aufgabe hinzu.'", output)

    def test_intent_texts_without_apple_and_identifiers_pass(self) -> None:
        self.make_ios()
        self.write_intents(
            self.app / "Watch" / "OpenTodoWatch.app", "Opens Dayline to dictate a task.",
            {"en": "Opens Dayline to dictate a task.", "de": "Öffnet Dayline, um eine Aufgabe zu diktieren."})
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)
        self.assertIn('ok    ios: no App Intent text contains "Apple"', output)

    def test_missing_archive_app_fails(self) -> None:
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1)
        self.assertIn("archive contains Dayline.app", output)

    # Export compliance and privacy

    def test_rejects_embedded_encryption_answers(self) -> None:
        self.make_mac()
        for value in (False, True, "NO"):
            with self.subTest(value=value):
                write_plist(self.app / "Contents" / "Info.plist", mac_info(ITSAppUsesNonExemptEncryption=value))
                failures, output = self.run_verify("macos")
                self.assertEqual(failures, 1, output)
                self.assertIn("FAIL  macos: app leaves export compliance to App Store Connect", output)
                self.assertIn('docs/release.md, "Export compliance"', output)

    def test_rejects_unreviewed_encryption_code(self) -> None:
        self.make_ios(app_info(ITSEncryptionExportComplianceCode="stale-code"))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: app leaves export compliance to App Store Connect", output)

    def test_rejects_encryption_answers_in_embedded_targets(self) -> None:
        watch = watch_info()
        watch["ITSAppUsesNonExemptEncryption"] = False
        widgets = widgets_info(app_info())
        widgets["ITSEncryptionExportComplianceCode"] = "stale-code"
        self.make_ios(watch=watch, widgets=widgets)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: Watch app leaves export compliance", output)

    def test_encryption_message_claims_no_system_only_basis(self) -> None:
        self.make_mac()
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 0)
        self.assertIn("ok    macos: app leaves export compliance to App Store Connect", output)
        source = Path(verify_archive.__file__).read_text(encoding="utf-8").lower()
        for claim in ("os-only", "only https", "no encryption of its own (", "no cryptographic code"):
            self.assertNotIn(claim, source)

    def test_missing_watch_privacy_manifest_fails(self) -> None:
        self.make_ios(watch_privacy=False)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1)
        self.assertIn("Watch app has a privacy manifest", output)

    def test_tracking_privacy_manifest_fails(self) -> None:
        self.make_mac()
        write_plist(self.app / "Contents" / "Resources" / "PrivacyInfo.xcprivacy", {**APP_PRIVACY, "NSPrivacyTracking": True})
        failures, _ = self.run_verify("macos")
        self.assertEqual(failures, 1)

    # Entitlements

    def test_push_entitlement_fails(self) -> None:
        self.make_ios()
        failures, _ = self.run_verify(
            "ios", app_entitlements=self.entitlements(
                "app", {"aps-environment": "production", GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertEqual(failures, 1)

    # Push (Config/DaylinePush.xcconfig)

    PUSH_INFO = {
        "DaylinePushRelayURL": "https://push.dayline-todo.app", "DaylinePushEnvironment": "production",
        "UIBackgroundModes": ["fetch", "processing", "remote-notification"],
    }

    def push_archive(self, aps: str | None = "development", export_method: str = "app-store-connect",
                     push: bool = True, **info) -> tuple[int, str]:
        self.make_ios(app_info(**{**self.PUSH_INFO, **info}))
        signed = {GROUPS: [IOS_GROUP], **TIME_SENSITIVE}
        if aps is not None:
            signed["aps-environment"] = aps
        return self.run_verify(
            "ios", app_entitlements=self.entitlements("app", signed), export_method=export_method, push=push)

    def test_push_archive_leaves_development_signing_to_the_export(self) -> None:
        failures, output = self.push_archive()
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    ios: app uses Dayline's push relay", output)
        self.assertIn("skip  ios: app is signed for production pushes", output)
        failures, output = self.push_archive("production", "")
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    ios: app is signed for production pushes", output)
        # No other export replaces the signature.
        failures, output = self.push_archive("development", "")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: app is signed for production pushes", output)

    def test_push_archive_needs_a_known_push_entitlement(self) -> None:
        for aps in (None, "", "sandbox"):
            with self.subTest(aps=aps):
                failures, output = self.push_archive(aps)
                self.assertEqual(failures, 1, output)
                self.assertIn("FAIL  ios: app has a push entitlement", output)
        self.make_ios(app_info(**self.PUSH_INFO))
        failures, output = self.run_verify("ios", push=True)
        self.assertEqual(failures, 1, output)
        self.assertIn("push needs the signed entitlements", output)

    def test_push_archive_accepts_only_the_exact_relay(self) -> None:
        for relay in (
            "", "https://push.dayline-todo.app/", "http://push.dayline-todo.app", "https://Push.Dayline-Todo.app",
            "https://push.dayline-todo.app:443", "https://push.dayline-todo.app.example.com",
            "https://user@push.dayline-todo.app", " https://push.dayline-todo.app", "https:/$()/push.dayline-todo.app",
        ):
            with self.subTest(relay=relay):
                failures, output = self.push_archive(DaylinePushRelayURL=relay)
                self.assertEqual(failures, 1, output)
                self.assertIn("FAIL  ios: app uses Dayline's push relay", output)

    def test_push_archive_must_ask_for_production_and_the_background_mode(self) -> None:
        for environment in ("", "development", "Production"):
            failures, output = self.push_archive(DaylinePushEnvironment=environment)
            self.assertEqual(failures, 1, output)
            self.assertIn("FAIL  ios: app asks the relay for production pushes", output)
        failures, output = self.push_archive(UIBackgroundModes=["fetch", "processing"])
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: app has the background mode remote-notification", output)

    def test_push_that_was_not_asked_for_fails(self) -> None:
        failures, output = self.push_archive(push=False)
        self.assertEqual(failures, 3, output)
        for key in ("DaylinePushRelayURL", "DaylinePushEnvironment"):
            self.assertIn(f"FAIL  ios: app has push off ({key})", output)
        self.assertIn("FAIL  ios: app has no push entitlement", output)
        # The background mode alone does nothing, so builds with push off may keep it.
        failures, output = self.push_archive(None, push=False, DaylinePushRelayURL="", DaylinePushEnvironment="")
        self.assertEqual(failures, 0, output)

    def test_the_mac_app_never_has_push(self) -> None:
        self.make_mac(mac_info(**self.PUSH_INFO))
        for push in (False, True):
            failures, output = self.run_verify("macos", push=push)
            self.assertEqual(failures, 2, output)

    def test_push_does_not_let_the_watch_or_an_extension_have_it(self) -> None:
        self.make_ios(app_info(**self.PUSH_INFO))
        aps = {"aps-environment": "production"}
        failures, output = self.run_verify(
            "ios", push=True,
            app_entitlements=self.entitlements("app", {GROUPS: [IOS_GROUP], **TIME_SENSITIVE, **aps}),
            watch_entitlements=self.entitlements("watch", {GROUPS: [WATCH_GROUP], **aps}),
            widgets_entitlements=self.entitlements("widgets", {GROUPS: [IOS_GROUP], **aps}),
            share_entitlements=self.entitlements("share", {GROUPS: [IOS_GROUP], **aps}),
            complication_entitlements=self.entitlements("complication", {GROUPS: [WATCH_GROUP], **aps}))
        self.assertEqual(failures, 4, output)
        for label in ("Watch app", "widget extension", "Share extension", "Watch complication"):
            self.assertIn(f"FAIL  ios: {label} has no push entitlement", output)

    def signed_app(self, environment: str = "production", info: dict | None = None, signed: dict | None = None,
                   allowed: dict | None = None, profile: dict | None = None) -> tuple[int, str]:
        """Checks an app signed for `environment`, with the given differences."""
        app = self.root / "Payload" / "Dayline.app"
        write_plist(app / "Info.plist", app_info(
            **{**self.PUSH_INFO, "DaylinePushEnvironment": environment, **(info or {})}))
        both = {"application-identifier": f"ABCDE12345.{BUNDLE_ID}", "aps-environment": environment,
                "get-task-allow": environment == "development"}
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            failures = verify_archive.verify_signed_ios_app(
                app, self.entitlements("signed", {**both, **(signed or {})}),
                self.entitlements("profile", {"Entitlements": {**both, **(allowed or {})}, **(profile or {})}),
                environment, BUNDLE_ID)
        self.assertNotIn(BUNDLE_ID, output.getvalue())
        return failures, output.getvalue()

    def test_a_signed_app_of_one_environment_passes(self) -> None:
        for environment, profile in (("production", {}), ("development", {"ProvisionedDevices": ["x"]})):
            failures, output = self.signed_app(environment, profile=profile)
            self.assertEqual(failures, 0, output)

    def test_a_signed_app_that_mixes_environments_or_profiles_fails(self) -> None:
        wildcard = {"application-identifier": "ABCDE12345.*"}
        for line, changes in (
            ("asks the relay for production", {"info": {"DaylinePushEnvironment": "development"}}),
            ("uses Dayline's push relay", {"info": {"DaylinePushRelayURL": ""}}),
            ("is signed for production", {"signed": {"aps-environment": "development"}}),
            ("profile allows production", {"allowed": {"aps-environment": "development"}}),
            ("profile belongs to this app", {"allowed": wildcard}),
            ("profile belongs to this app", {"signed": {"application-identifier": "ABCDE12345.x"},
                                             "allowed": {"application-identifier": "ABCDE12345.x"}}),
            ("is not debuggable", {"allowed": {"get-task-allow": True}}),
            # Ad hoc and enterprise profiles use production pushes too, but are not TestFlight's.
            ("has an App Store profile", {"profile": {"ProvisionedDevices": ["x"]}}),
            ("has an App Store profile", {"profile": {"ProvisionsAllDevices": True}}),
        ):
            with self.subTest(changes=changes):
                failures, output = self.signed_app(**changes)
                self.assertEqual(failures, 1, output)
                self.assertRegex(output, f"FAIL  ios: signed app.*{line}")

    def test_push_arguments(self) -> None:
        plist = str(self.entitlements("any", {}))
        for arguments in (
            ["--archive", "x", "--platform", "macos", "--build-number", BUILD, "--push"],
            ["--signed-ios-app", "x", "--app-entitlements", plist, "--profile", plist],
            ["--signed-ios-app", "x", "--app-entitlements", plist, "--profile", plist,
             "--push-environment", "production", "--push"],
            ["--archive", "x", "--platform", "ios", "--build-number", BUILD, "--push-environment", "production"],
        ):
            with self.subTest(arguments=arguments), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    verify_archive.main(arguments)
        # Nothing readable at the path is a failed check, not a pass.
        arguments = ["--signed-ios-app", str(self.root / "missing"), "--app-entitlements", plist,
                     "--profile", plist, "--push-environment", "production"]
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(verify_archive.main(arguments), 1)

    def test_mac_without_sandbox_or_network_fails(self) -> None:
        self.make_mac()
        failures, _ = self.run_verify(
            "macos", app_entitlements=self.entitlements(
                "app", {
                    "com.apple.application-identifier": "X.y", GROUPS: [MAC_GROUP], **MAC_KEYCHAIN,
                    **TIME_SENSITIVE, **AUDIO_INPUT}))
        self.assertEqual(failures, 2)

    def test_mac_app_needs_an_application_identifier_for_its_keychain(self) -> None:
        # Signed without a provisioning profile: the data protection keychain would refuse,
        # and a Release build never falls back to the login keychain (security review S10).
        self.make_mac()
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            GROUPS: [MAC_GROUP], **TIME_SENSITIVE, **AUDIO_INPUT,
        }
        for method in ("", "developer-id", "debugging"):
            failures, output = self.run_verify(
                "macos", app_entitlements=self.entitlements("app", mac), export_method=method)
            # Without a Keychain access group the app also fails that check (audit I-2).
            self.assertEqual(failures, 2, f"{method}: {output}")
            self.assertIn("FAIL  macos: app is signed with an application identifier", output)
            self.assertIn("FAIL  macos: app declares a Keychain access group", output)
        # A Keychain access group gives the app the data protection keychain too.
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements("app", {**mac, "keychain-access-groups": ["X.y"]}))
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    macos: app is signed with an application identifier", output)
        # The iPhone app is not asked: iOS has no other keychain.
        self.make_ios()
        failures, output = self.run_verify(
            "ios", app_entitlements=self.entitlements("app", {GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertNotIn("application identifier", output)

    def test_mac_archive_without_a_profile_is_left_to_the_app_store_connect_export(self) -> None:
        # What `xcodebuild archive` with automatic signing makes: signed for development, no
        # provisioning profile, no application identifier. The App Store Connect export signs
        # the app again with a distribution profile, so this is not a failure; the report says
        # that the check was not made instead of calling it passed.
        self.make_mac()
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            GROUPS: [MAC_GROUP], **TIME_SENSITIVE, **AUDIO_INPUT,
        }
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements("app", {**mac, **MAC_KEYCHAIN}),
            export_method="app-store-connect")
        self.assertEqual(failures, 0, output)
        self.assertIn("skip  macos: app is signed with an application identifier", output)
        self.assertNotIn("ok    macos: app is signed with an application identifier", output)
        # The other entitlement checks still run.
        self.assertIn("ok    macos: app is sandboxed", output)
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements(
                "app", {GROUPS: [MAC_GROUP], **MAC_KEYCHAIN, **TIME_SENSITIVE, **AUDIO_INPUT}),
            export_method="app-store-connect")
        self.assertEqual(failures, 2, output)

    def test_mac_archive_with_a_profile_needs_the_application_identifier_whatever_the_export(self) -> None:
        # A profile is embedded, so the signature is meant to be complete: entitlements that
        # still lack the application identifier are a signing error, not a step left to do.
        self.make_mac()
        (self.app / "Contents" / "embedded.provisionprofile").write_bytes(b"profile")
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            GROUPS: [MAC_GROUP], **TIME_SENSITIVE, **AUDIO_INPUT,
        }
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements("app", mac), export_method="app-store-connect")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  macos: app is signed with an application identifier", output)
        self.assertIn("FAIL  macos: app declares a Keychain access group", output)
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements(
                "app", {**mac, "com.apple.application-identifier": "X.y", **MAC_KEYCHAIN}),
            export_method="app-store-connect")
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    macos: app is signed with an application identifier", output)

    def test_mac_archive_without_a_keychain_access_group_fails_before_the_export(self) -> None:
        # Audit I-2: build 20261213.904 had no keychain-access-groups and its data protection
        # keychain refused with -34018. The App Store Connect export keeps the archive's
        # entitlements and only adds the application identifier, so a Mac archive whose app
        # declares no group must fail here, on the archive, for every export method and
        # whether or not a profile is embedded. Before, only the distributed app's check
        # (Xcode Cloud, --signed-app-entitlements) noticed it.
        self.make_mac()
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            "com.apple.application-identifier": "ABCDE12345.org.sample.todo", GROUPS: [MAC_GROUP],
            **TIME_SENSITIVE, **AUDIO_INPUT,
        }
        group_line = "macos: app declares a Keychain access group (data protection keychain)"
        for method in ("app-store-connect", "developer-id", ""):
            for groups in (None, [], [" "]):
                with self.subTest(method=method, groups=groups):
                    entitlements = dict(mac) if groups is None else {**mac, "keychain-access-groups": groups}
                    failures, output = self.run_verify(
                        "macos", app_entitlements=self.entitlements("app", entitlements), export_method=method)
                    self.assertEqual(failures, 1, output)
                    self.assertIn("FAIL  " + group_line, output)
                    self.assertIn("App/OpenTodo-Mac.entitlements", output)
                    self.assertNotIn("ABCDE12345", output)
        failures, output = self.run_verify(
            "macos", app_entitlements=self.entitlements(
                "app", {**mac, "keychain-access-groups": ["ABCDE12345.org.sample.todo"]}),
            export_method="app-store-connect")
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    " + group_line, output)
        # The iPhone app is not asked: its default group needs no entitlement.
        self.make_ios()
        failures, output = self.run_verify(
            "ios", app_entitlements=self.entitlements("app", {GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertEqual(failures, 0, output)
        self.assertNotIn("declares a Keychain access group", output)

    def test_export_method_argument_reaches_the_check(self) -> None:
        self.make_mac()
        mac = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            GROUPS: [MAC_GROUP], **TIME_SENSITIVE, **AUDIO_INPUT,
        }
        arguments = [
            "--archive", str(self.archive), "--platform", "macos", "--build-number", BUILD,
            "--app-entitlements", str(self.entitlements("app", mac))]
        # No Keychain access group: every export method fails (audit I-2), and only the
        # application identifier check tells them apart.
        for extra, line in (
            ([], "FAIL  macos: app is signed with an application identifier"),
            (["--export-method", "app-store-connect"], "skip  macos: app is signed with an application identifier"),
        ):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(verify_archive.main([*arguments, *extra]), 1)
            self.assertIn(line, output.getvalue())
        arguments[-1] = str(self.entitlements("app2", {**mac, **MAC_KEYCHAIN}))
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(verify_archive.main(arguments), 0)
            self.assertEqual(verify_archive.main([*arguments, "--export-method", "app-store-connect"]), 0)

    def test_signed_app_entitlements_need_an_application_identifier_or_keychain_group(self) -> None:
        # The app as distributed (Xcode Cloud): only these checks, without an archive.
        sandbox = {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            **TIME_SENSITIVE, **AUDIO_INPUT}
        for index, key in enumerate(verify_archive.APP_IDENTIFIER_ENTITLEMENTS):
            value = ["ABCDE12345.org.sample.todo"] if key == "keychain-access-groups" else "ABCDE12345.org.sample.todo"
            path = self.entitlements(f"signed{index}", {**sandbox, key: value})
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                code = verify_archive.main(["--signed-app-entitlements", str(path)])
            # Only an explicit Keychain access group passes: build 20261213.904 had the
            # application identifier alone and its keychain refused with -34018.
            self.assertEqual(code, 0 if key == "keychain-access-groups" else 1, key)
            self.assertIn("ok    macos: distributed app is signed with an application identifier", output.getvalue())
            group_line = "macos: distributed app declares a Keychain access group"
            self.assertIn(("ok    " if key == "keychain-access-groups" else "FAIL  ") + group_line, output.getvalue())
            self.assertNotIn("ABCDE12345", output.getvalue())

        both = {**sandbox, "com.apple.application-identifier": "ABCDE12345.org.sample.todo",
                "keychain-access-groups": ["ABCDE12345.org.sample.todo"]}
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(
                verify_archive.main(["--signed-app-entitlements", str(self.entitlements("both", both))]), 0)

        for name, value in (("none", sandbox), ("empty", {**sandbox, "keychain-access-groups": []})):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                code = verify_archive.main(["--signed-app-entitlements", str(self.entitlements(name, value))])
            self.assertEqual(code, 1, name)
            self.assertIn("FAIL  macos: distributed app is signed with an application identifier", output.getvalue())

    def test_signed_app_entitlements_that_cannot_be_read_fail(self) -> None:
        empty = self.root / "empty.plist"
        empty.write_bytes(b"")
        for path in (empty, self.root / "missing.plist"):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(verify_archive.main(["--signed-app-entitlements", str(path)]), 1)
            self.assertIn("FAIL  macos: distributed app entitlements readable", output.getvalue())

    def test_signed_app_entitlements_run_alone_and_an_archive_check_needs_its_arguments(self) -> None:
        path = self.entitlements("signed", {"application-identifier": "ABCDE12345.org.sample.todo"})
        for arguments in (
            ["--signed-app-entitlements", str(path), "--platform", "macos"],
            ["--archive", str(self.archive), "--platform", "macos"],
            [],
        ):
            with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as raised:
                verify_archive.main(arguments)
            self.assertEqual(raised.exception.code, 2, arguments)

    def test_keychain_group_must_be_in_the_entitlements(self) -> None:
        group = "ABCDE12345.org.sample.todo"
        self.make_ios(app_info(OpenTodoKeychainAccessGroup=group))
        failures, output = self.run_verify(
            "ios", app_entitlements=self.entitlements("app", {GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertEqual(failures, 1)
        self.assertIn("OPENTODO_APP_ENTITLEMENTS", output)
        self.assertNotIn(group, output)

        failures, _ = self.run_verify(
            "ios", app_entitlements=self.entitlements(
                "app2", {"keychain-access-groups": [group], GROUPS: [IOS_GROUP], **TIME_SENSITIVE}))
        self.assertEqual(failures, 0)

    # Time Sensitive Notifications (issue #44)

    def app_entitlements(self, platform: str) -> dict:
        """The complete entitlements of a signed Release app, with Time Sensitive Notifications."""
        if platform == "ios":
            return {"application-identifier": "X.y", GROUPS: [IOS_GROUP], **TIME_SENSITIVE}
        return {
            "com.apple.security.app-sandbox": True, "com.apple.security.network.client": True,
            "com.apple.application-identifier": "X.y", GROUPS: [MAC_GROUP], **MAC_KEYCHAIN, **TIME_SENSITIVE,
            **AUDIO_INPUT,
        }

    def test_an_app_without_time_sensitive_notifications_fails(self) -> None:
        for platform, make in (("ios", self.make_ios), ("macos", self.make_mac)):
            self.archive = self.root / f"{platform}.xcarchive"
            make()
            # Only a Boolean true grants it.
            for value in (None, False, "true", 1):
                # An export keeps the archive's entitlements, so its method makes no difference.
                for method in ("app-store-connect", ""):
                    with self.subTest(platform=platform, value=value, method=method):
                        entitlements = self.app_entitlements(platform)
                        del entitlements[verify_archive.TIME_SENSITIVE]
                        if value is not None:
                            entitlements[verify_archive.TIME_SENSITIVE] = value
                        failures, output = self.run_verify(
                            platform, app_entitlements=self.entitlements("app", entitlements), export_method=method)
                        self.assertEqual(failures, 1, output)
                        self.assertIn(
                            f"FAIL  {platform}: app has Time Sensitive Notifications: the Release entitlements need "
                            "com.apple.developer.usernotifications.time-sensitive", output)

    def test_an_unsigned_archive_is_not_asked_for_time_sensitive_notifications(self) -> None:
        # The release rehearsal (scripts/ci/rehearse.sh) archives without signing: no entitlements.
        self.make_ios()
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 0, output)
        self.assertNotIn("Time Sensitive", output)

    def test_an_extension_with_time_sensitive_notifications_fails(self) -> None:
        sandbox = {"com.apple.security.app-sandbox": True}
        for platform, make, argument, label, clean in (
            ("ios", self.make_ios, "widgets_entitlements", "widget extension", {GROUPS: [IOS_GROUP]}),
            ("ios", self.make_ios, "share_entitlements", "Share extension", {GROUPS: [IOS_GROUP]}),
            ("ios", self.make_ios, "complication_entitlements", "Watch complication", {GROUPS: [WATCH_GROUP]}),
            ("macos", self.make_mac, "widgets_entitlements", "widget extension", {GROUPS: [MAC_GROUP], **sandbox}),
            ("macos", self.make_mac, "share_entitlements", "Share extension", {GROUPS: [MAC_GROUP], **sandbox}),
        ):
            self.archive = self.root / f"{platform}-{argument}.xcarchive"
            make()
            app = self.entitlements("app", self.app_entitlements(platform))
            # The key alone is a mistake in the extension's file, whatever its value.
            for value, expected in ((None, 0), (True, 1), (False, 1)):
                with self.subTest(platform=platform, label=label, value=value):
                    entitlements = clean if value is None else {**clean, verify_archive.TIME_SENSITIVE: value}
                    failures, output = self.run_verify(
                        platform, app_entitlements=app, **{argument: self.entitlements("extension", entitlements)})
                    self.assertEqual(failures, expected, output)
                    self.assertIn(
                        ("FAIL  " if expected else "ok    ")
                        + f"{platform}: {label} has no Time Sensitive Notifications", output)

    def test_a_distributed_mac_app_without_time_sensitive_notifications_fails(self) -> None:
        signed = self.app_entitlements("macos")
        lacking = {key: value for key, value in signed.items() if key != verify_archive.TIME_SENSITIVE}
        for name, entitlements, code, marker in (("with", signed, 0, "ok    "), ("without", lacking, 1, "FAIL  ")):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                path = self.entitlements(name, entitlements)
                self.assertEqual(verify_archive.main(["--signed-app-entitlements", str(path)]), code)
            self.assertIn(marker + "macos: distributed app has Time Sensitive Notifications", output.getvalue())
            self.assertEqual(output.getvalue().count("FAIL"), code, output.getvalue())

    # The microphone, for Ramble (issue #11)

    def test_an_app_without_a_real_microphone_purpose_fails(self) -> None:
        purposes = (None, "", " \n", "TODO", "$(MICROPHONE_PURPOSE)", "$(APP NAME) records.", True, ["Records a note."])
        for platform, make, base in (("ios", self.make_ios, app_info), ("macos", self.make_mac, mac_info)):
            for index, purpose in enumerate(purposes):
                with self.subTest(platform=platform, purpose=purpose):
                    self.archive = self.root / f"{platform}{index}.xcarchive"
                    info = base()
                    del info["NSMicrophoneUsageDescription"]
                    if purpose is not None:
                        info["NSMicrophoneUsageDescription"] = purpose
                    make(info)
                    failures, output = self.run_verify(platform)
                    self.assertEqual(failures, 1, output)
                    self.assertIn(f"FAIL  {platform}: microphone purpose set: NSMicrophoneUsageDescription", output)

    def test_the_app_plist_in_the_repository_has_the_microphone_purpose(self) -> None:
        root = Path(__file__).resolve().parents[2]
        info = verify_archive.load_plist(root / "Config/OpenTodo-Info.plist")
        # SpeechAnalyzer's transcribers need no permission for speech recognition.
        self.assertNotIn("NSSpeechRecognitionUsageDescription", info)
        self.make_mac(mac_info(NSMicrophoneUsageDescription=info["NSMicrophoneUsageDescription"]))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 0, output)
        self.assertNotIn("SpeechRecognition", output)

    def test_an_extension_with_a_microphone_purpose_fails(self) -> None:
        purpose = {"NSMicrophoneUsageDescription": "Records a note while you speak."}
        ios, mac = app_info(), mac_info()
        for platform, make, argument, label, info in (
            ("ios", self.make_ios, "widgets", "widget extension", widgets_info(ios, **purpose)),
            ("ios", self.make_ios, "share", "Share extension", share_info(ios, **purpose)),
            ("ios", self.make_ios, "complication", "Watch complication", complication_info(watch_info(), **purpose)),
            ("macos", self.make_mac, "widgets", "widget extension", widgets_info(mac, **purpose)),
            ("macos", self.make_mac, "share", "Share extension", share_info(mac, **purpose)),
        ):
            with self.subTest(platform=platform, label=label):
                self.archive = self.root / f"{platform}-{argument}.xcarchive"
                make(**{argument: info})
                failures, output = self.run_verify(platform)
                self.assertEqual(failures, 1, output)
                self.assertIn(f"FAIL  {platform}: {label} has no microphone purpose", output)

    def test_a_mac_app_without_audio_input_fails(self) -> None:
        self.make_mac()
        # Only a Boolean true grants it, and no export adds it.
        for value in (None, False, "true", 1):
            for method in ("app-store-connect", ""):
                with self.subTest(value=value, method=method):
                    entitlements = self.app_entitlements("macos")
                    del entitlements[verify_archive.AUDIO_INPUT]
                    if value is not None:
                        entitlements[verify_archive.AUDIO_INPUT] = value
                    failures, output = self.run_verify(
                        "macos", app_entitlements=self.entitlements("app", entitlements), export_method=method)
                    self.assertEqual(failures, 1, output)
                    self.assertIn(
                        "FAIL  macos: app may use the microphone: com.apple.security.device.audio-input missing",
                        output)

    def test_an_unsigned_mac_archive_is_not_asked_for_audio_input(self) -> None:
        # The release rehearsal archives without signing; the text is still checked.
        self.make_mac()
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 0, output)
        self.assertIn("ok    macos: microphone purpose set", output)
        self.assertNotIn("may use the microphone", output)

    def test_an_extension_with_a_microphone_entitlement_fails(self) -> None:
        sandbox = {"com.apple.security.app-sandbox": True}
        for platform, make, argument, label, clean in (
            ("ios", self.make_ios, "widgets_entitlements", "widget extension", {GROUPS: [IOS_GROUP]}),
            ("ios", self.make_ios, "share_entitlements", "Share extension", {GROUPS: [IOS_GROUP]}),
            ("ios", self.make_ios, "complication_entitlements", "Watch complication", {GROUPS: [WATCH_GROUP]}),
            ("macos", self.make_mac, "widgets_entitlements", "widget extension", {GROUPS: [MAC_GROUP], **sandbox}),
            ("macos", self.make_mac, "share_entitlements", "Share extension", {GROUPS: [MAC_GROUP], **sandbox}),
        ):
            self.archive = self.root / f"{platform}-{argument}.xcarchive"
            make()
            app = self.entitlements("app", self.app_entitlements(platform))
            for key in ("com.apple.security.device.audio-input", "com.apple.security.device.microphone"):
                # An explicit false grants nothing.
                for value, expected in ((False, 0), (True, 1), ("true", 1)):
                    with self.subTest(platform=platform, label=label, key=key, value=value):
                        extension = self.entitlements("extension", {**clean, key: value})
                        failures, output = self.run_verify(platform, app_entitlements=app, **{argument: extension})
                        self.assertEqual(failures, expected, output)
                        line = f"{platform}: {label} has no microphone entitlement"
                        self.assertIn(f"FAIL  {line}: {key}" if expected else f"ok    {line}", output)

    def test_a_distributed_mac_app_without_audio_input_fails(self) -> None:
        signed = self.app_entitlements("macos")
        lacking = {key: value for key, value in signed.items() if key != verify_archive.AUDIO_INPUT}
        for name, entitlements, code, marker in (("with", signed, 0, "ok    "), ("without", lacking, 1, "FAIL  ")):
            output = io.StringIO()
            with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
                path = self.entitlements(name, entitlements)
                self.assertEqual(verify_archive.main(["--signed-app-entitlements", str(path)]), code)
            self.assertIn(marker + "macos: distributed app may use the microphone", output.getvalue())
            self.assertEqual(output.getvalue().count("FAIL"), code, output.getvalue())

    # App Group and the widget extension (WP-51)

    def test_app_without_app_group_fails(self) -> None:
        self.make_ios(app_info(OpenTodoAppGroup=""))
        failures, output = self.run_verify("ios")
        # The app has none, so the extensions' cannot match it either, nor the Watch's group,
        # which is the app's plus .watch.
        self.assertEqual(failures, 5, output)
        self.assertIn("FAIL  ios: app has an App Group", output)

    def test_ios_app_group_must_be_an_ios_group(self) -> None:
        self.make_ios(app_info(OpenTodoAppGroup=MAC_GROUP))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 5, output)
        self.assertNotIn(MAC_GROUP, output, "the group (team, prefix) must never be printed")

    def test_mac_group_without_team_fails(self) -> None:
        self.make_mac(mac_info(OpenTodoAppGroup=".org.sample.todo"))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 3, output)

    def test_app_group_must_be_in_the_app_entitlements(self) -> None:
        self.make_ios()
        failures, output = self.run_verify("ios", app_entitlements=self.entitlements("app", {**TIME_SENSITIVE}))
        self.assertEqual(failures, 1)
        self.assertIn("FAIL  ios: app entitlements contain the App Group", output)

    def test_missing_widget_extension_fails(self) -> None:
        for platform, make in (("ios", self.make_ios), ("macos", self.make_mac)):
            with self.subTest(platform=platform):
                self.tearDown()
                self.setUp()
                make(with_widgets=False)
                failures, output = self.run_verify(platform)
                self.assertEqual(failures, 1, output)
                self.assertIn(f"FAIL  {platform}: OpenTodoWidgets.appex embedded in the app", output)

    def test_widget_extension_must_match_the_app(self) -> None:
        info = app_info()
        self.make_ios(info, widgets=widgets_info(
            info, CFBundleIdentifier="org.other.widgets", CFBundleShortVersionString="0.2.0",
            CFBundleVersion="1", OpenTodoAppGroup="group.org.other"))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 4, output)

    def test_widget_extension_must_be_a_widgetkit_extension(self) -> None:
        info = mac_info()
        self.make_mac(info, widgets=widgets_info(
            info, NSExtension={"NSExtensionPointIdentifier": "com.apple.share-services"}))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 1)
        self.assertIn("is a WidgetKit extension", output)

    def test_widget_extension_needs_a_privacy_manifest(self) -> None:
        self.make_mac(widgets_privacy=False)
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 1)
        self.assertIn("widget extension has a privacy manifest", output)

    def test_widget_entitlements_hold_the_group_and_no_credentials(self) -> None:
        keychain = "ABCDE12345.org.sample.todo"
        self.make_ios(app_info(OpenTodoKeychainAccessGroup=keychain))
        widgets = {"aps-environment": "production", "keychain-access-groups": [keychain]}
        failures, output = self.run_verify("ios", widgets_entitlements=self.entitlements("widgets", widgets))
        self.assertEqual(failures, 3, output)
        self.assertIn("FAIL  ios: widget extension entitlements contain the App Group", output)
        self.assertIn("FAIL  ios: widget extension cannot read the app's Keychain access group", output)

    def test_mac_widget_extension_is_sandboxed_without_network(self) -> None:
        self.make_mac()
        widgets = {"com.apple.security.network.client": True, GROUPS: [MAC_GROUP]}
        failures, output = self.run_verify("macos", widgets_entitlements=self.entitlements("widgets", widgets))
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  macos: widget extension is sandboxed", output)
        self.assertIn("FAIL  macos: widget extension makes no outgoing connections", output)

    # The Share extension (WP-51)

    def test_missing_share_extension_fails(self) -> None:
        for platform, make in (("ios", self.make_ios), ("macos", self.make_mac)):
            with self.subTest(platform=platform):
                self.tearDown()
                self.setUp()
                make(with_share=False)
                failures, output = self.run_verify(platform)
                self.assertEqual(failures, 1, output)
                self.assertIn(f"FAIL  {platform}: OpenTodoShare.appex embedded in the app", output)

    def test_share_extension_must_match_the_app(self) -> None:
        info = mac_info()
        self.make_mac(info, share=share_info(
            info, CFBundleIdentifier=f"{BUNDLE_ID}.sharing", CFBundleShortVersionString="0.2.0",
            CFBundleVersion="1", OpenTodoAppGroup="ABCDE12345.org.other"))
        failures, output = self.run_verify("macos")
        self.assertEqual(failures, 4, output)
        self.assertIn("FAIL  macos: Share extension bundle ID is the app's plus .share", output)
        self.assertIn("FAIL  macos: Share extension uses the app's App Group", output)
        self.assertNotIn("ABCDE12345", output, "the group (team) must never be printed")

    def test_share_extension_must_be_a_share_extension(self) -> None:
        info = app_info()
        self.make_ios(info, share=share_info(
            info, NSExtension={"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"}))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: Share extension is a Share extension", output)

    def test_share_extension_needs_a_privacy_manifest(self) -> None:
        self.make_ios(share_privacy=False)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: Share extension has a privacy manifest", output)

    def test_share_entitlements_hold_the_group_and_no_credentials(self) -> None:
        keychain = "ABCDE12345.org.sample.todo"
        self.make_ios(app_info(OpenTodoKeychainAccessGroup=keychain))
        share = {"aps-environment": "production", "keychain-access-groups": [keychain]}
        failures, output = self.run_verify("ios", share_entitlements=self.entitlements("share", share))
        self.assertEqual(failures, 3, output)
        self.assertIn("FAIL  ios: Share extension entitlements contain the App Group", output)
        self.assertIn("FAIL  ios: Share extension has no push entitlement", output)
        self.assertIn("FAIL  ios: Share extension cannot read the app's Keychain access group", output)
        self.assertNotIn(keychain, output)

    def test_mac_share_extension_is_sandboxed_without_network(self) -> None:
        self.make_mac()
        share = {"com.apple.security.network.client": True, GROUPS: [MAC_GROUP]}
        failures, output = self.run_verify("macos", share_entitlements=self.entitlements("share", share))
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  macos: Share extension is sandboxed", output)
        self.assertIn("FAIL  macos: Share extension makes no outgoing connections", output)

    # The Watch complication (WP-51)

    def test_missing_watch_complication_fails(self) -> None:
        self.make_ios(with_complication=False)
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: OpenTodoWatchComplication.appex embedded in the Watch app", output)

    def test_watch_complication_must_match_the_watch_app(self) -> None:
        watch = watch_info()
        self.make_ios(watch=watch, complication=complication_info(
            watch, CFBundleIdentifier=f"{BUNDLE_ID}.widgets", CFBundleShortVersionString="0.2.0",
            CFBundleVersion="1"))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 3, output)
        self.assertIn("FAIL  ios: Watch complication bundle ID is the Watch app's plus .widgets", output)
        self.assertIn("FAIL  ios: Watch complication version matches the Watch app", output)
        self.assertIn(f"FAIL  ios: Watch complication build number is {BUILD}", output)

    def test_watch_complication_must_be_a_widgetkit_extension_with_a_privacy_manifest(self) -> None:
        watch = watch_info()
        self.make_ios(
            watch=watch, complication_privacy=False,
            complication=complication_info(watch, NSExtension={"NSExtensionPointIdentifier": "com.apple.other"}))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: Watch complication is a WidgetKit extension", output)
        self.assertIn("FAIL  ios: Watch complication has a privacy manifest", output)

    def test_watch_complication_holds_the_watch_group_and_no_push_or_keychain_entitlement(self) -> None:
        self.make_ios()
        complication = {"aps-environment": "development", "keychain-access-groups": ["ABCDE12345.x"]}
        failures, output = self.run_verify(
            "ios", complication_entitlements=self.entitlements("complication", complication))
        self.assertEqual(failures, 3, output)
        self.assertIn("FAIL  ios: Watch complication has no push entitlement", output)
        self.assertIn("FAIL  ios: Watch complication has no Keychain access group", output)
        # It reads what the Watch app writes in the Watch's App Group (audit G-20).
        self.assertIn("FAIL  ios: Watch complication entitlements contain the App Group", output)

    # The Watch's App Group (audit G-20)

    def test_watch_app_needs_the_watch_app_group(self) -> None:
        # The iPhone's group: the Watch's is its own, the iPhone's plus .watch.
        watch = watch_info(OpenTodoAppGroup=IOS_GROUP)
        self.make_ios(watch=watch, complication=complication_info(watch))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 2, output)
        self.assertIn("FAIL  ios: Watch app has the Watch's App Group (OpenTodoAppGroup)", output)
        self.assertIn("FAIL  ios: Watch complication uses the Watch app's App Group", output)
        self.assertNotIn(IOS_GROUP, output, "the group (prefix) must never be printed")

    def test_watch_complication_must_use_the_watch_app_group(self) -> None:
        watch = watch_info()
        self.make_ios(watch=watch, complication=complication_info(watch, OpenTodoAppGroup=""))
        failures, output = self.run_verify("ios")
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: Watch complication uses the Watch app's App Group", output)

    def test_watch_app_group_must_be_in_the_watch_entitlements(self) -> None:
        self.make_ios()
        failures, output = self.run_verify(
            "ios", watch_entitlements=self.entitlements("watch", {GROUPS: [IOS_GROUP]}),
            complication_entitlements=self.entitlements("complication", {GROUPS: [WATCH_GROUP]}))
        self.assertEqual(failures, 1, output)
        self.assertIn("FAIL  ios: Watch app entitlements contain the App Group", output)
        self.assertNotIn(WATCH_GROUP, output, "the group (prefix) must never be printed")

    # Command line

    def test_main_passes_the_extension_entitlements(self) -> None:
        self.make_ios()
        base = ["--archive", str(self.archive), "--platform", "ios", "--build-number", BUILD]
        share = self.entitlements("share", {"aps-environment": "production", GROUPS: [IOS_GROUP]})
        complication = self.entitlements("complication", {"aps-environment": "production"})
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(io.StringIO()):
            failed = verify_archive.main(
                [*base, "--share-entitlements", str(share), "--complication-entitlements", str(complication)])
        self.assertEqual(failed, 1)
        self.assertIn("FAIL  ios: Share extension has no push entitlement", output.getvalue())
        self.assertIn("FAIL  ios: Watch complication has no push entitlement", output.getvalue())

    def test_main_exit_status(self) -> None:
        self.make_ios()
        with contextlib.redirect_stdout(io.StringIO()):
            ok = verify_archive.main(["--archive", str(self.archive), "--platform", "ios", "--build-number", BUILD])
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            failed = verify_archive.main(["--archive", str(self.archive), "--platform", "ios", "--build-number", "7"])
        self.assertEqual((ok, failed), (0, 1))

    def test_main_expect_bundle_id(self) -> None:
        self.make_ios()
        base = ["--archive", str(self.archive), "--platform", "ios", "--build-number", BUILD]
        with contextlib.redirect_stdout(io.StringIO()):
            ok = verify_archive.main([*base, "--expect-bundle-id", BUNDLE_ID])
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            failed = verify_archive.main([*base, "--expect-bundle-id", "org.sample.other"])
        self.assertEqual((ok, failed), (0, 1))

        errors = io.StringIO()
        with contextlib.redirect_stderr(errors), self.assertRaises(SystemExit) as raised:
            verify_archive.main([*base, "--expect-bundle-id", f"{BUNDLE_ID}.watchkitapp"])
        self.assertEqual(raised.exception.code, 2)
        self.assertIn("without .watchkitapp", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
