#!/usr/bin/env python3
"""Tests which entitlements file each target is signed with, from the project's text files (no
Xcode needed): Config/Base.xcconfig, OpenTodo.xcodeproj and the entitlements files. They cover
what an archive asks for; verify_archive.py checks what its signature holds.

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import re
import sys
import unittest
from fnmatch import fnmatchcase
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import verify_archive  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
APP_FILE_SETTING = "OPENTODO_APP_ENTITLEMENTS_FILE"
KEYCHAIN_SHARING = "App/OpenTodo-KeychainSharing.entitlements"
ASSIGNMENT = re.compile(r"(\w+)((?:\[\w+=[^\]]+\])*)\s*=\s*(.*)")
# `$(NAME:default=<value>)`: the value of NAME, or <value> when it is empty.
WITH_DEFAULT = re.compile(r"\$\((\w+):default=([^)]*)\)")


def app_entitlements_file(xcconfig: str, sdk: str, configuration: str, local: str = "") -> str:
    """The app's entitlements file for `sdk` and `configuration`; `local` is what Local.xcconfig
    sets OPENTODO_APP_ENTITLEMENTS to. The last assignment whose conditions hold counts."""
    result = ""
    for line in xcconfig.splitlines():
        match = ASSIGNMENT.fullmatch(line.split("//", 1)[0].strip())
        if not match or match[1] != APP_FILE_SETTING:
            continue
        conditions = re.findall(r"\[(\w+)=([^\]]+)\]", match[2])
        actual = {"sdk": sdk, "config": configuration}
        if all(fnmatchcase(actual[name], pattern) for name, pattern in conditions):
            value = WITH_DEFAULT.fullmatch(match[3])
            assert value and value[1] == "OPENTODO_APP_ENTITLEMENTS", line
            result = local or value[2]
    return result


def setting(xcconfig: str, name: str, sdk: str, configuration: str) -> str:
    """The last value assigned to `name` whose conditions hold, with the empty `$()` taken out."""
    result = ""
    for line in xcconfig.splitlines():
        match = ASSIGNMENT.fullmatch(line.split("//", 1)[0].strip())
        if match and match[1] == name:
            conditions = re.findall(r"\[(\w+)=([^\]]+)\]", match[2])
            if all(fnmatchcase({"sdk": sdk, "config": configuration}[key], value) for key, value in conditions):
                result = match[3].replace("$()", "")
    return result


def signed_with(project: str) -> dict[tuple[str, str], str]:
    """CODE_SIGN_ENTITLEMENTS of every target that has one, by (bundle ID setting, configuration)."""
    found = {}
    for settings, name in re.findall(
            r"isa = XCBuildConfiguration;(.*?)\n\t\t\tname = (\w+);", project, flags=re.DOTALL):
        values = dict(re.findall(r'^\t+(\w+) = "?(.*?)"?;$', settings, flags=re.MULTILINE))
        if "CODE_SIGN_ENTITLEMENTS" in values:
            found[values["PRODUCT_BUNDLE_IDENTIFIER"], name] = values["CODE_SIGN_ENTITLEMENTS"]
    return found


class EntitlementSettingsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.xcconfig = (ROOT / "Config/Base.xcconfig").read_text(encoding="utf-8")
        self.signed = signed_with((ROOT / "OpenTodo.xcodeproj/project.pbxproj").read_text(encoding="utf-8"))

    def time_sensitive(self, file: str) -> object:
        entitlements = verify_archive.load_plist(ROOT / file)
        self.assertIsNotNone(entitlements, file)
        return entitlements.get(verify_archive.TIME_SENSITIVE)

    def test_the_app_has_time_sensitive_notifications_in_every_release_build(self) -> None:
        for sdk, file in (
            ("iphoneos26.2", "App/OpenTodo-iOS.entitlements"), ("macosx26.2", "App/OpenTodo-Mac.entitlements"),
        ):
            with self.subTest(sdk=sdk):
                self.assertEqual(app_entitlements_file(self.xcconfig, sdk, "Release"), file)
                self.assertIs(self.time_sensitive(file), True)
                # A Keychain-sharing file named in Local.xcconfig replaces it, for every build.
                self.assertEqual(
                    app_entitlements_file(self.xcconfig, sdk, "Release", KEYCHAIN_SHARING), KEYCHAIN_SHARING)
        self.assertIs(self.time_sensitive(KEYCHAIN_SHARING), True)

    def test_a_mac_debug_build_goes_without(self) -> None:
        # Signed without a team, as for the Mac UI tests, it would not launch with it.
        file = app_entitlements_file(self.xcconfig, "macosx26.2", "Debug")
        self.assertEqual(file, "App/OpenTodo.entitlements")
        self.assertIsNone(self.time_sensitive(file))
        for sdk in ("iphoneos26.2", "iphonesimulator26.2"):
            self.assertEqual(
                app_entitlements_file(self.xcconfig, sdk, "Debug"), "App/OpenTodo-iOS.entitlements")

    def test_only_the_app_uses_the_app_files_and_no_extension_has_time_sensitive_notifications(self) -> None:
        extensions = {
            "$(PRODUCT_BUNDLE_IDENTIFIER_WIDGETS)": "Extensions/OpenTodoWidgets.entitlements",
            "$(PRODUCT_BUNDLE_IDENTIFIER_SHARE)": "Extensions/OpenTodoShare.entitlements",
            "$(PRODUCT_BUNDLE_IDENTIFIER_WATCH_COMPLICATION)": "Extensions/OpenTodoWatchComplication.entitlements",
        }
        expected = {
            "$(PRODUCT_BUNDLE_IDENTIFIER_APP)": f"$({APP_FILE_SETTING})",
            "$(PRODUCT_BUNDLE_IDENTIFIER_WATCH)": "Config/OpenTodoWatch.entitlements",
            **extensions,
        }
        self.assertEqual(self.signed, {
            (target, configuration): file
            for target, file in expected.items() for configuration in ("Debug", "Release")})
        for file in extensions.values():
            with self.subTest(file=file):
                self.assertIsNone(self.time_sensitive(file))

    # Push (Config/DaylinePush.xcconfig)

    PUSH_FILE = "App/OpenTodo-iOS-Push.entitlements"

    def push_settings(self, xcconfig: str, sdk: str, configuration: str) -> tuple[str, str, str]:
        return (
            setting(xcconfig, "DAYLINE_PUSH_RELAY_URL", sdk, configuration),
            setting(xcconfig, "DAYLINE_PUSH_ENVIRONMENT", sdk, configuration),
            app_entitlements_file(xcconfig, sdk, configuration))

    def test_push_is_off_by_default(self) -> None:
        for sdk in ("iphoneos26.2", "iphonesimulator26.2", "macosx26.2", "watchos26.2"):
            for configuration in ("Debug", "Release"):
                relay, environment, file = self.push_settings(self.xcconfig, sdk, configuration)
                self.assertEqual((relay, environment), ("", ""))
                self.assertNotEqual(file, self.PUSH_FILE)

    def test_the_push_file_turns_everything_on_for_ios_only(self) -> None:
        push = (ROOT / "Config/DaylinePush.xcconfig").read_text(encoding="utf-8")
        include = '#include? "Local.xcconfig"'
        self.assertEqual(self.xcconfig.count(include), 1)
        # Given to xcodebuild it overrides everything; Local.xcconfig may include it as well.
        for used in (f"{self.xcconfig}\n{push}", self.xcconfig.replace(include, push)):
            for sdk in ("iphoneos26.2", "iphonesimulator26.2"):
                for configuration, environment in (("Debug", "development"), ("Release", "production")):
                    self.assertEqual(
                        self.push_settings(used, sdk, configuration),
                        (verify_archive.PUSH_RELAY, environment, self.PUSH_FILE))
            for sdk in ("macosx26.2", "watchos26.2"):
                for configuration in ("Debug", "Release"):
                    self.assertEqual(
                        self.push_settings(used, sdk, configuration),
                        self.push_settings(self.xcconfig, sdk, configuration))

    def test_only_the_push_file_has_a_push_entitlement(self) -> None:
        plain = verify_archive.load_plist(ROOT / "App/OpenTodo-iOS.entitlements")
        # Automatic signing archives with a development profile; the export makes it production.
        self.assertEqual(
            verify_archive.load_plist(ROOT / self.PUSH_FILE), {**plain, "aps-environment": "development"})
        files = [path for folder in ("App", "Config", "Extensions", "Watch")
                 for path in (ROOT / folder).rglob("*.entitlements")]
        self.assertGreater(len(files), 6)
        for path in files:
            if path != ROOT / self.PUSH_FILE:
                entitlements = verify_archive.load_plist(path)
                self.assertFalse(set(verify_archive.PUSH_ENTITLEMENTS) & set(entitlements), path.name)

    def test_only_the_app_plist_has_the_push_keys(self) -> None:
        keys = {"DaylinePushRelayURL": "$(DAYLINE_PUSH_RELAY_URL)",
                "DaylinePushEnvironment": "$(DAYLINE_PUSH_ENVIRONMENT)"}
        for path in (ROOT / "Config").glob("*-Info.plist"):
            info = verify_archive.load_plist(path)
            expected = keys if path.name == "OpenTodo-Info.plist" else {}
            self.assertEqual({key: info[key] for key in keys if key in info}, expected, path.name)
            self.assertEqual("remote-notification" in info.get("UIBackgroundModes", []), bool(expected), path.name)


if __name__ == "__main__":
    unittest.main()
