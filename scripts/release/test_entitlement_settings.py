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


if __name__ == "__main__":
    unittest.main()
