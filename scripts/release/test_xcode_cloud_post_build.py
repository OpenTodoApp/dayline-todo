"""Tests for ci_scripts/ci_post_xcodebuild.sh: the release checks Xcode Cloud runs on an archive.

The script runs as it is, in a copy of the repository's release scripts, with stand-ins for
`codesign` and `pkgutil` on PATH. Covered: the archive check with the App Store Connect rule, and
the check of the Mac app Xcode Cloud signed for App Store Connect (CI_APP_STORE_SIGNED_APP_PATH)
in every shape that path may have.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

import test_verify_archive as fixtures
from sqlcipher_fixture import embed

RELEASE = Path(__file__).resolve().parent
SCRIPT = RELEASE.parent.parent / "ci_scripts" / "ci_post_xcodebuild.sh"
BUILD = fixtures.BUILD
IDENTIFIER = "ABCDE12345." + fixtures.BUNDLE_ID
# What the Mac app's signature holds besides its identifier and groups: App Sandbox, outgoing
# connections, the microphone (issue #11) and Time Sensitive Notifications (issue #44).
NETWORK = {"com.apple.security.app-sandbox": True, "com.apple.security.network.client": True}
SANDBOX = {**NETWORK, **fixtures.AUDIO_INPUT}
MAC_APP = {**SANDBOX, **fixtures.TIME_SENSITIVE}
SKIP = "skip  macos: distributed app is signed with an application identifier"

# Prints the entitlements kept next to the bundle (<bundle>.entitlements), as
# `codesign -d --entitlements - --xml <bundle>` prints the signed ones; fails without that file.
FAKE_CODESIGN = r'''#!/bin/bash
for last; do :; done
[[ -f "$last.entitlements" ]] || exit 1
cat "$last.entitlements"
'''

# `pkgutil --expand-full <package> <directory>`: copies <package>.contents, the stand-in for
# what the package holds; fails when the directory exists, as pkgutil does.
FAKE_PKGUTIL = r'''#!/bin/bash
[[ "$1" == --expand-full && -d "$2.contents" && ! -e "$3" ]] || exit 1
cp -R "$2.contents" "$3"
'''


class XcodeCloudPostBuildTests(unittest.TestCase):
    def setUp(self) -> None:
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.repository = self.root / "repository"
        shutil.copytree(RELEASE, self.repository / "scripts" / "release", ignore=shutil.ignore_patterns("__pycache__"))
        (self.repository / "TestFlight").mkdir()
        self.tools = self.root / "tools"
        self.tools.mkdir()
        for name, text in (("codesign", FAKE_CODESIGN), ("pkgutil", FAKE_PKGUTIL),
                           ("lipo", "#!/bin/sh\necho arm64\n"),
                           ("otool", "#!/bin/sh\necho 'cmd LC_RPATH'\necho 'path @executable_path/../Frameworks'\n")):
            tool = self.tools / name
            tool.write_text(text)
            tool.chmod(0o755)

        # A Mac archive signed for development: no provisioning profile, no application identifier,
        # but the app's own Keychain access group (App/OpenTodo-Mac.entitlements, Release).
        self.archive = self.root / "OpenTodo.xcarchive"
        self.app = self.archive / "Products" / "Applications" / "Dayline.app"
        embed(self.app, mac=True)
        info = fixtures.mac_info()
        contents = self.app / "Contents"
        fixtures.write_plist(contents / "Info.plist", info)
        fixtures.write_plist(contents / "Resources" / "PrivacyInfo.xcprivacy", fixtures.APP_PRIVACY)
        (contents / "MacOS").mkdir(parents=True)
        (contents / "MacOS" / "Dayline").write_bytes(b"\x00binary\x00")
        group = {fixtures.GROUPS: [fixtures.MAC_GROUP]}
        self.sign(self.app, {**MAC_APP, **group, "keychain-access-groups": [IDENTIFIER]})
        for name, extension_info in (
            ("OpenTodoWidgets.appex", fixtures.widgets_info(info)), ("OpenTodoShare.appex", fixtures.share_info(info)),
        ):
            extension = contents / "PlugIns" / name
            fixtures.write_plist(extension / "Contents" / "Info.plist", extension_info)
            fixtures.write_plist(extension / "Contents" / "Resources" / "PrivacyInfo.xcprivacy", fixtures.PRIVACY)
            self.sign(extension, {"com.apple.security.app-sandbox": True, **group})

    def tearDown(self) -> None:
        self.directory.cleanup()

    def sign(self, bundle: Path, entitlements: dict) -> None:
        fixtures.write_plist(Path(f"{bundle}.entitlements"), entitlements)

    def distributed_app(self, parent: Path, entitlements: dict | None) -> Path:
        """An exported Dayline.app in `parent`; `entitlements` None leaves it unsigned."""
        app = parent / "Dayline.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        if entitlements is not None:
            self.sign(app, entitlements)
        return app

    def run_script(self, signed: Path | None = None, **env: str) -> subprocess.CompletedProcess[str]:
        environment = {
            "PATH": f"{self.tools}{os.pathsep}{os.environ['PATH']}",
            "CI_XCODE_CLOUD": "TRUE", "CI_XCODEBUILD_ACTION": "archive", "CI_XCODEBUILD_EXIT_CODE": "0",
            "CI_PRODUCT_PLATFORM": "macOS", "CI_PRIMARY_REPOSITORY_PATH": str(self.repository),
            "CI_ARCHIVE_PATH": str(self.archive), "CI_BUNDLE_ID": fixtures.BUNDLE_ID, **env,
        }
        if signed is not None:
            environment["CI_APP_STORE_SIGNED_APP_PATH"] = str(signed)
        return subprocess.run(
            ["/bin/bash", str(SCRIPT)], env=environment, capture_output=True, text=True, check=False)

    def assert_passes(self, result: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        # The archive's own signature is left to the export, as with archive.sh.
        self.assertIn("skip  macos: app is signed with an application identifier", result.stdout)
        self.assertNotIn(IDENTIFIER, result.stdout + result.stderr)

    def test_missing_framework_manifest_fails_the_archive(self) -> None:
        (self.app / "Contents/Frameworks/SQLCipher.framework/Versions/A/Resources/PrivacyInfo.xcprivacy").unlink()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SQLCipher bundle check failed", result.stdout + result.stderr)

    def test_without_the_variable_the_distributed_app_is_reported_as_skipped(self) -> None:
        result = self.run_script()
        self.assert_passes(result)
        self.assertIn(f"{SKIP} (data protection keychain): CI_APP_STORE_SIGNED_APP_PATH is not set", result.stdout)

    def test_an_archive_without_a_keychain_access_group_fails_even_when_the_distributed_app_is_not_found(self) -> None:
        # Audit I-2: the export keeps the archive's entitlements, so the archive check fails the
        # action itself; it does not depend on finding the distributed app.
        self.sign(self.app, {**MAC_APP, fixtures.GROUPS: [fixtures.MAC_GROUP]})
        for signed in (None, self.root / "missing"):
            with self.subTest(signed=signed):
                result = self.run_script(signed)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("FAIL  macos: app declares a Keychain access group", result.stdout)
                self.assertIn("failed its release checks", result.stdout + result.stderr)
                self.assertNotIn(IDENTIFIER, result.stdout + result.stderr)

    def test_an_archive_without_time_sensitive_notifications_fails_the_action(self) -> None:
        # Issue #44: like the Keychain access group, the export never adds them.
        self.sign(self.app, {
            **SANDBOX, fixtures.GROUPS: [fixtures.MAC_GROUP], "keychain-access-groups": [IDENTIFIER]})
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
        self.assertIn("FAIL  macos: app has Time Sensitive Notifications", result.stdout)
        self.assertIn("failed its release checks", result.stdout + result.stderr)

    def test_an_extension_with_time_sensitive_notifications_fails_the_action(self) -> None:
        extension = self.app / "Contents" / "PlugIns" / "OpenTodoWidgets.appex"
        self.sign(extension, {
            "com.apple.security.app-sandbox": True, fixtures.GROUPS: [fixtures.MAC_GROUP], **fixtures.TIME_SENSITIVE})
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
        self.assertIn("FAIL  macos: widget extension has no Time Sensitive Notifications", result.stdout)

    def test_a_distributed_app_without_time_sensitive_notifications_fails_the_action(self) -> None:
        app = self.distributed_app(self.root / "export", {
            **SANDBOX, "com.apple.application-identifier": IDENTIFIER, "keychain-access-groups": [IDENTIFIER]})
        result = self.run_script(app)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
        self.assertIn("FAIL  macos: distributed app has Time Sensitive Notifications", result.stdout)
        self.assertIn("must not reach TestFlight", result.stderr)

    def test_an_archive_without_audio_input_fails_the_action(self) -> None:
        # Issue #11: the export never adds it, and Ramble could not record.
        self.sign(self.app, {
            **NETWORK, **fixtures.TIME_SENSITIVE, fixtures.GROUPS: [fixtures.MAC_GROUP],
            "keychain-access-groups": [IDENTIFIER]})
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
        self.assertIn("FAIL  macos: app may use the microphone", result.stdout)
        self.assertIn("failed its release checks", result.stdout + result.stderr)

    def test_a_distributed_app_without_audio_input_fails_the_action(self) -> None:
        app = self.distributed_app(self.root / "export", {
            **NETWORK, **fixtures.TIME_SENSITIVE, "com.apple.application-identifier": IDENTIFIER,
            "keychain-access-groups": [IDENTIFIER]})
        result = self.run_script(app)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
        self.assertIn("FAIL  macos: distributed app may use the microphone", result.stdout)
        self.assertIn("must not reach TestFlight", result.stderr)

    def test_a_path_that_does_not_exist_or_holds_no_app_is_reported_as_skipped(self) -> None:
        result = self.run_script(self.root / "missing")
        self.assert_passes(result)
        self.assertIn("nothing exists at CI_APP_STORE_SIGNED_APP_PATH", result.stdout)

        empty = self.root / "export"
        empty.mkdir()
        (empty / "notes.txt").write_text("no app here")
        for signed in (empty, empty / "notes.txt"):
            result = self.run_script(signed)
            self.assert_passes(result)
            self.assertIn("no Dayline.app found at CI_APP_STORE_SIGNED_APP_PATH", result.stdout)

    def test_the_app_itself_and_a_directory_with_it_pass_with_an_application_identifier(self) -> None:
        export = self.root / "export"
        app = self.distributed_app(export, {
            **MAC_APP, "com.apple.application-identifier": IDENTIFIER, "keychain-access-groups": [IDENTIFIER]})
        for signed in (app, export):
            result = self.run_script(signed)
            self.assert_passes(result)
            self.assertIn("ok    macos: distributed app is signed with an application identifier", result.stdout)
            self.assertNotIn(SKIP, result.stdout)

    def test_a_keychain_access_group_counts_as_well(self) -> None:
        app = self.distributed_app(self.root / "export", {**MAC_APP, "keychain-access-groups": [IDENTIFIER]})
        result = self.run_script(app)
        self.assert_passes(result)
        self.assertIn("ok    macos: distributed app is signed with an application identifier", result.stdout)
        self.assertIn("ok    macos: distributed app declares a Keychain access group", result.stdout)

    def test_an_application_identifier_without_a_keychain_access_group_fails_the_action(self) -> None:
        # Build 20261213.904: identifier and profile, no keychain-access-groups, keychain -34018.
        app = self.distributed_app(self.root / "export", {**MAC_APP, "com.apple.application-identifier": IDENTIFIER})
        result = self.run_script(app)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("ok    macos: distributed app is signed with an application identifier", result.stdout)
        self.assertIn("FAIL  macos: distributed app declares a Keychain access group", result.stdout)
        self.assertIn("must not reach TestFlight", result.stderr)

    def test_a_distributed_app_without_an_application_identifier_fails_the_action(self) -> None:
        export = self.root / "export"
        app = self.distributed_app(export, MAC_APP)
        for signed in (app, export):
            result = self.run_script(signed)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("FAIL  macos: distributed app is signed with an application identifier", result.stdout)
            self.assertIn("must not reach TestFlight", result.stderr)

    def test_a_distributed_app_without_readable_entitlements_fails_the_action(self) -> None:
        app = self.distributed_app(self.root / "export", None)
        result = self.run_script(app)
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("FAIL  macos: distributed app entitlements readable", result.stdout)

    def test_a_package_is_expanded_and_its_app_checked(self) -> None:
        for index, (entitlements, code) in enumerate((
            ({**MAC_APP, "application-identifier": IDENTIFIER, "keychain-access-groups": [IDENTIFIER]}, 0),
            (MAC_APP, 1),
        )):
            export = self.root / f"export{index}"
            package = export / "OpenTodo.pkg"
            export.mkdir()
            package.write_bytes(b"xar!")
            self.distributed_app(Path(f"{package}.contents") / "Payload" / "Applications", entitlements)
            # The package itself, and the directory Xcode Cloud may hand over instead.
            for signed in (package, export):
                result = self.run_script(signed)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                marker = "ok   " if code == 0 else "FAIL "
                self.assertIn(
                    f"{marker} macos: distributed app is signed with an application identifier", result.stdout)

    def test_a_package_that_cannot_be_expanded_is_reported_as_skipped(self) -> None:
        package = self.root / "OpenTodo.pkg"
        package.write_bytes(b"not a package")
        result = self.run_script(package)
        self.assert_passes(result)
        self.assertIn("no Dayline.app found at CI_APP_STORE_SIGNED_APP_PATH", result.stdout)


if __name__ == "__main__":
    unittest.main()
