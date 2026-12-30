#!/usr/bin/env python3
"""Tests for archive.sh with stand-ins for xcodebuild, codesign, plutil and uname (no Xcode
needed, runs on Linux). They cover the script's flow, not signing: the bundle ID checks
before archiving, --upload-only, the order of checks and uploads, and the API key settings.

The stand-in xcodebuild resolves the bundle IDs from FAKE_BUNDLE_ID, writes archives whose
apps carry FAKE_ARCHIVE_BUNDLE_ID (default: the same) and logs every call to FAKE_CALLS.
Exports of the platforms listed in FAKE_EXPORT_FAILS fail. Push is on when the call names
Config/DaylinePush.xcconfig, or with FAKE_LOCAL_PUSH, as if Local.xcconfig included it.

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

RELEASE = Path(__file__).resolve().parent
BUNDLE_ID = "test.sentinel.observed"
EXPECTED_ID = "test.sentinel.expected"
TEAM_ID = "SYNTEAM001"
WATCH_ID = "test.sentinel.watch"
BUILD = "42"
ISSUER = "00000000-0000-0000-0000-000000000000"

FAKE_XCODEBUILD = r'''
import os, plistlib, sys
from pathlib import Path

args = sys.argv[1:]
with open(os.environ["FAKE_CALLS"], "a") as calls:
    calls.write(" ".join(args) + "\n")

def option(name):
    return args[args.index(name) + 1]

bundle_id = os.environ["FAKE_BUNDLE_ID"]
push = "-xcconfig" in args and option("-xcconfig") == "Config/DaylinePush.xcconfig" or "FAKE_LOCAL_PUSH" in os.environ
relay = os.environ.get("FAKE_PUSH_RELAY", "https://push.dayline-todo.app")
environment = os.environ.get("FAKE_PUSH_ENVIRONMENT", "production")
if "-showBuildSettings" in args:
    print("Build settings for action build and target OpenTodo:")
    mac = option("-destination") == "generic/platform=macOS"
    ios_push = push and not mac
    signed_with = "App/OpenTodo-iOS-Push.entitlements" if ios_push else "App/OpenTodo-iOS.entitlements"
    for key, value in (
        ("BUNDLE_ID_PREFIX", bundle_id),
        ("DEVELOPMENT_TEAM", os.environ["FAKE_TEAM_ID"]),
        ("PRODUCT_BUNDLE_IDENTIFIER", os.environ.get("FAKE_MAC_ID", bundle_id) if mac else bundle_id),
        ("PRODUCT_BUNDLE_IDENTIFIER_WIDGETS", bundle_id + ".widgets"),
        ("PRODUCT_BUNDLE_IDENTIFIER_SHARE", os.environ.get("FAKE_SHARE_ID", bundle_id + ".share")),
        ("PRODUCT_BUNDLE_IDENTIFIER_WATCH_COMPLICATION", bundle_id + ".watchkitapp.widgets"),
        ("PRODUCT_BUNDLE_IDENTIFIER_APP", bundle_id),
        ("PRODUCT_BUNDLE_IDENTIFIER_WATCH", os.environ.get("FAKE_WATCH_ID", bundle_id + ".watchkitapp")),
        ("OPENTODO_SERVER_URL", ""),
        ("DAYLINE_PUSH_RELAY_URL", relay if ios_push else ""),
        ("DAYLINE_PUSH_ENVIRONMENT", environment if ios_push else ""),
        ("OPENTODO_APP_ENTITLEMENTS_FILE", os.environ.get("FAKE_ENTITLEMENTS_FILE", signed_with)),
    ):
        print(f"    {key} = {value}")
    sys.exit(0)

def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("wb") as file:
        plistlib.dump(value, file)

def build_failure():
    print(f"error: raw diagnostic for {bundle_id}, team {os.environ['FAKE_TEAM_ID']}", file=sys.stderr)
    sys.exit(70)

if "archive" in args:
    if os.environ.get("FAKE_ARCHIVE_FAILS"):
        build_failure()
    version = os.environ.get("FAKE_VERSION", "0.1.0")
    archived_id = os.environ.get("FAKE_ARCHIVE_BUNDLE_ID") or bundle_id
    build = next(a.split("=", 1)[1] for a in args if a.startswith("CURRENT_PROJECT_VERSION="))
    app = Path(option("-archivePath")) / "Products" / "Applications" / "Dayline.app"
    privacy = {"NSPrivacyTracking": False, "NSPrivacyAccessedAPITypes": [{
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
        "NSPrivacyAccessedAPITypeReasons": ["CA92.1"],
    }]}
    app_privacy = {**privacy, "NSPrivacyAccessedAPITypes": [*privacy["NSPrivacyAccessedAPITypes"], {
        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
        "NSPrivacyAccessedAPITypeReasons": ["C617.1"],
    }]}
    mac = option("-destination").endswith("macOS")
    group = ("TEAM000000." if mac else "group.") + archived_id
    info = plistlib.loads(Path("Config/OpenTodo-Info.plist").read_bytes())
    info.update({
        "OpenTodoDefaultServerURL": "", "OpenTodoKeychainAccessGroup": "",
        "DaylinePushRelayURL": relay if push and not mac else "",
        "DaylinePushEnvironment": environment if push and not mac else "",
        "CFBundleName": "Dayline",
        "CFBundleDisplayName": "Dayline",
        "CFBundleExecutable": "Dayline",
        "CFBundleIdentifier": archived_id, "CFBundleShortVersionString": version,
        "CFBundleVersion": build, "OpenTodoAppGroup": group,
    })
    extensions = {
        "OpenTodoWidgets.appex": {
            "CFBundleDisplayName": "Dayline", "CFBundleIdentifier": archived_id + ".widgets", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "OpenTodoAppGroup": group,
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        },
        "OpenTodoShare.appex": {
            "CFBundleDisplayName": "Dayline", "CFBundleIdentifier": archived_id + ".share", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "OpenTodoAppGroup": group,
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.share-services"},
        },
    }
    if not os.getenv("FAKE_MISSING_SQLCIPHER_" + ("MAC" if mac else "IOS")):
        from sqlcipher_fixture import embed
        embed(app, mac)
    if mac:
        write(app / "Contents" / "Info.plist", info)
        write(app / "Contents" / "Resources" / "PrivacyInfo.xcprivacy", app_privacy)
        for name, extension_info in extensions.items():
            extension = app / "Contents" / "PlugIns" / name / "Contents"
            write(extension / "Info.plist", extension_info)
            write(extension / "Resources" / "PrivacyInfo.xcprivacy", privacy)
    else:
        info["UIDeviceFamily"] = [1, 2]
        for extension_info in extensions.values():
            extension_info["UIDeviceFamily"] = [1, 2]
        write(app / "Info.plist", info)
        write(app / "PrivacyInfo.xcprivacy", app_privacy)
        for name, extension_info in extensions.items():
            extension = app / "PlugIns" / name
            write(extension / "Info.plist", extension_info)
            write(extension / "PrivacyInfo.xcprivacy", privacy)
        watch = app / "Watch" / "OpenTodoWatch.app"
        write(watch / "Info.plist", {
            "CFBundleDisplayName": "Dayline", "CFBundleIdentifier": archived_id + ".watchkitapp", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "WKCompanionAppBundleIdentifier": archived_id,
            # The Watch's own App Group (audit G-20).
            "OpenTodoAppGroup": group + ".watch",
        })
        write(watch / "PrivacyInfo.xcprivacy", privacy)
        complication = watch / "PlugIns" / "OpenTodoWatchComplication.appex"
        write(complication / "Info.plist", {
            "CFBundleDisplayName": "Dayline", "CFBundleIdentifier": archived_id + ".watchkitapp.widgets", "CFBundleShortVersionString": version,
            "CFBundleVersion": build, "OpenTodoAppGroup": group + ".watch",
            "NSExtension": {"NSExtensionPointIdentifier": "com.apple.widgetkit-extension"},
        })
        write(complication / "PrivacyInfo.xcprivacy", privacy)
    sys.exit(0)

if "-exportArchive" in args:
    platform = "macos" if option("-archivePath").endswith("macos.xcarchive") else "ios"
    if platform in os.environ.get("FAKE_EXPORT_FAILS", "").split():
        build_failure()
    folder = Path(option("-exportPath"))
    folder.mkdir(parents=True)
    options = plistlib.loads(Path(option("-exportOptionsPlist")).read_bytes())
    if platform == "ios" and options["destination"] == "export":
        import zipfile
        app = Path(option("-archivePath")) / "Products" / "Applications" / "Dayline.app"
        with zipfile.ZipFile(folder / "Dayline.ipa", "w") as package:
            for path in sorted(app.rglob("*")):
                if path.is_file():
                    package.write(path, Path("Payload/Dayline.app") / path.relative_to(app))
            package.writestr("Payload/Dayline.app/embedded.mobileprovision", "stand-in")
    sys.exit(0)

sys.exit(64)
'''

FAKE_CODESIGN = r'''
import os, plistlib, sys
from pathlib import Path

bundle = Path(sys.argv[-1])
is_mac = (bundle / "Contents").is_dir()
info = plistlib.loads((bundle / "Contents" / "Info.plist" if is_mac else bundle / "Info.plist").read_bytes())
entitlements = {}
if "OpenTodoAppGroup" in info:
    entitlements["com.apple.security.application-groups"] = [info["OpenTodoAppGroup"]]
# Time Sensitive Notifications (issue #44): the iPhone and Mac app have them, the Watch app and the
# extensions don't. FAKE_TIME_SENSITIVE names the bundles that get them instead.
if bundle.name in os.environ.get("FAKE_TIME_SENSITIVE", "Dayline.app").split():
    entitlements["com.apple.developer.usernotifications.time-sensitive"] = True
if not is_mac and bundle.name == "Dayline.app" and info.get("DaylinePushRelayURL"):
    # The archive is signed for development, the exported app for production.
    exported = "Payload" in bundle.parts
    value = os.environ.get("FAKE_EXPORTED_APS", "production") if exported else os.environ.get("FAKE_APS", "development")
    if value:
        entitlements["aps-environment"] = value
    if exported:
        entitlements["application-identifier"] = "ABCDE12345." + info["CFBundleIdentifier"]
if is_mac:
    entitlements["com.apple.security.app-sandbox"] = True
    # The microphone (issue #11): only the app has it. FAKE_AUDIO_INPUT names the bundles that get it
    # instead.
    if bundle.name in os.environ.get("FAKE_AUDIO_INPUT", "Dayline.app").split():
        entitlements["com.apple.security.device.audio-input"] = True
    if bundle.suffix == ".app":
        entitlements["com.apple.security.network.client"] = True
        # No application identifier: like a real archive made with automatic signing, the app is
        # signed for development without a provisioning profile. The App Store Connect export
        # signs it again with a distribution profile, which adds the identifier. The app's own
        # Keychain access group is there already (App/OpenTodo-Mac.entitlements, Release): no
        # export adds it (audit I-2). FAKE_NO_KEYCHAIN_GROUP=1 leaves it out.
        if os.environ.get("FAKE_NO_KEYCHAIN_GROUP") != "1":
            entitlements["keychain-access-groups"] = ["ABCDE12345." + info["CFBundleIdentifier"]]
sys.stdout.buffer.write(plistlib.dumps(entitlements))
'''

# `security cms -D -i <profile>`: the App Store profile of the exported app beside it.
FAKE_SECURITY = r'''
import os, plistlib, sys
from pathlib import Path

assert sys.argv[1:4] == ["cms", "-D", "-i"], sys.argv
info = plistlib.loads((Path(sys.argv[4]).parent / "Info.plist").read_bytes())
sys.stdout.buffer.write(plistlib.dumps({"Entitlements": {
    "application-identifier": "ABCDE12345." + info["CFBundleIdentifier"], "get-task-allow": False,
    "aps-environment": os.environ.get("FAKE_PROFILE_APS", "production"),
}}))
'''

FAKE_PLUTIL = r'''
import plistlib, sys
from pathlib import Path

_, key, _, value, path = sys.argv[1:]
path = Path(path)
data = plistlib.loads(path.read_bytes())
data[key] = value
path.write_bytes(plistlib.dumps(data))
'''


class ArchiveScriptTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        base = Path(self._temp.name).resolve()
        self.repo = base / "repo"
        self.outside = base / "outside"
        self.outside.mkdir()
        release = self.repo / "scripts" / "release"
        release.mkdir(parents=True)
        for name in ("archive.sh", "check_sqlcipher.py", "verify_archive.py", "ExportOptions.plist"):
            shutil.copy2(RELEASE / name, release / name)
        (release / "release_gate.py").write_text(
            "import os, sys\nfrom pathlib import Path\n"
            "if '--revision' in sys.argv: print('dirty' if Path('edit').exists() else 'a' * 40)\n"
            "elif os.getenv('FAKE_BLOCK'): sys.exit(1)\n"
            "elif os.getenv('FAKE_EDIT'): Path('edit').touch()\n")
        (self.repo / "Config").mkdir()
        shutil.copy2(RELEASE.parents[1] / "Config/OpenTodo-Info.plist", self.repo / "Config")
        (self.repo / "Config" / "Local.xcconfig").write_text("// stand-in\n")

        self.bin = base / "bin"
        self.bin.mkdir()
        shutil.copy2(RELEASE / "sqlcipher_fixture.py", self.bin)
        for name, body in (("xcodebuild", FAKE_XCODEBUILD), ("codesign", FAKE_CODESIGN), ("plutil", FAKE_PLUTIL),
                           ("security", FAKE_SECURITY)):
            self.write_tool(name, f"#!{sys.executable}\n{body}")
        self.write_tool("uname", "#!/bin/sh\necho Darwin\n")
        self.write_tool("lipo", '#!/bin/sh\nif [ "$1" = -archs ]; then echo "arm64 x86_64"; fi\n')
        self.write_tool("otool", """#!/bin/sh
echo 'cmd LC_RPATH'
if [ "$2" != "$FAKE_MISSING_IOS_RPATH" ]; then
    echo 'path @executable_path/Frameworks (offset 12)'
fi
if [ "$2" != "$FAKE_MISSING_RPATH" ]; then
    echo 'cmd LC_RPATH'
    echo 'path @executable_path/../Frameworks (offset 12)'
fi
""")

        self.calls = base / "calls.log"
        self.env = {
            key: value for key, value in os.environ.items()
            if not key.startswith(("OPENTODO_", "FAKE_"))
        }
        self.env.update({
            "PATH": f"{self.bin}{os.pathsep}{os.environ.get('PATH', '')}",
            "FAKE_CALLS": str(self.calls),
            "FAKE_BUNDLE_ID": BUNDLE_ID,
            "FAKE_TEAM_ID": TEAM_ID,
        })

    def tearDown(self) -> None:
        self._temp.cleanup()

    def write_tool(self, name: str, text: str) -> None:
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def run_script(self, *args: str, **env: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(self.repo / "scripts" / "release" / "archive.sh"), *args],
            cwd=self.outside, env={**self.env, **env}, capture_output=True, text=True, timeout=60)

    def xcodebuild_calls(self, action: str) -> list[str]:
        if not self.calls.exists():
            return []
        return [line for line in self.calls.read_text().splitlines() if action in line.split()]

    def out(self, build: str = BUILD) -> Path:
        return self.repo / "build" / "release" / build

    # Bundle IDs

    def assert_signing_values_hidden(self, result: subprocess.CompletedProcess[str]) -> None:
        output = result.stdout + result.stderr
        for sentinel in (BUNDLE_ID, EXPECTED_ID, WATCH_ID, TEAM_ID, "error: raw diagnostic"):
            with self.subTest(sentinel=sentinel):
                self.assertNotIn(sentinel, output)

    def test_archives_checks_and_uploads_both_platforms_with_match_status(self) -> None:
        result = self.run_script("--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_signing_values_hidden(result)
        self.assertIn("iPhone app bundle ID matches the expected ID", result.stdout)
        self.assertIn("Mac app bundle ID matches the expected ID", result.stdout)
        self.assertIn("Watch app bundle ID matches the expected ID", result.stdout)
        self.assertIn("ok    ios: Watch bundle ID matches the expected ID", result.stdout)
        self.assertIn("ok    macos: app bundle ID matches the expected ID", result.stdout)
        self.assertEqual(len(self.xcodebuild_calls("archive")), 2)
        self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 2)
        # Every check runs before the first upload.
        self.assertLess(result.stdout.index("[macos] Checking the archive"), result.stdout.index("Uploading"))

    def test_local_archives_use_only_installed_profiles_and_never_export(self) -> None:
        result = self.run_script("--local-archives-only", "--build-number", BUILD,
                                 OPENTODO_ASC_ISSUER_ID_FILE="/does/not/exist")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.xcodebuild_calls("archive")), 2)
        self.assertTrue((self.out() / "revision").is_file())
        for platform in ("ios", "macos"):
            self.assertTrue((self.out() / f"{platform}-checks.txt").is_file())
        for flag in ("-allowProvisioningUpdates", "-authenticationKeyPath", "-exportArchive"):
            self.assertFalse(self.xcodebuild_calls(flag))
        self.assertIn("Distribution signing remains unverified", result.stdout)

    def test_local_archives_refuse_upload_in_either_argument_order(self) -> None:
        for arguments in (("--local-archives-only", "--upload-only"), ("--upload-only", "--local-archives-only")):
            result = self.run_script(*arguments, "--build-number", BUILD)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("exclude each other", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_profile_update_only_provisions_archives_after_release_ci(self) -> None:
        result = self.run_script("--local-archives-only", "--update-profiles", "--build-number", BUILD,
                                 "--expect-bundle-id", BUNDLE_ID, OPENTODO_ASC_ISSUER_ID_FILE="/does/not/exist")
        self.assertEqual(result.returncode, 0, result.stderr)
        archives = self.xcodebuild_calls("archive")
        self.assertEqual(len(archives), 2)
        self.assertEqual(self.xcodebuild_calls("-allowProvisioningUpdates"), archives)
        self.assertFalse(self.xcodebuild_calls("-authenticationKeyPath"))
        self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_profile_update_needs_local_mode_and_expected_id(self) -> None:
        for args in (("--expect-bundle-id", BUNDLE_ID), ("--no-upload", "--expect-bundle-id", BUNDLE_ID),
                     ("--local-archives-only",), ("--local-archives-only", "--upload-only", "--expect-bundle-id", BUNDLE_ID)):
            with self.subTest(args=args):
                result = self.run_script("--update-profiles", *args, OPENTODO_EXPECT_BUNDLE_ID="")
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.calls.exists())

    def test_change_after_ci_check_stops_provisioning(self) -> None:
        result = self.run_script("--update-profiles", "--local-archives-only", "--build-number", BUILD,
                                 "--expect-bundle-id", BUNDLE_ID, FAKE_EDIT="yes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Checkout changed before provisioning", result.stderr)
        self.assertFalse(self.xcodebuild_calls("-allowProvisioningUpdates"))
        self.assertFalse(self.xcodebuild_calls("archive"))
        self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_profile_update_refuses_failed_gate_or_other_bundle_before_first_archive(self) -> None:
        for key in ("FAKE_BLOCK", "FAKE_MAC_ID", "FAKE_SHARE_ID", "FAKE_WATCH_ID"):
            with self.subTest(key=key):
                result = self.run_script("--update-profiles", "--local-archives-only", "--build-number", BUILD,
                                         "--expect-bundle-id", BUNDLE_ID, **{key: "another.app"})
                self.assertNotEqual(result.returncode, 0)
                if key == "FAKE_BLOCK":
                    self.assertIn("Release CI", result.stderr)
                self.assertFalse(self.xcodebuild_calls("-allowProvisioningUpdates"))
                self.assertFalse(self.xcodebuild_calls("archive"))
                self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_missing_framework_prevents_upload(self) -> None:
        for build, platform in ((BUILD, "IOS"), ("43", "MAC")):
            with self.subTest(platform=platform):
                result = self.run_script("--build-number", build, **{"FAKE_MISSING_SQLCIPHER_" + platform: "1"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("missing the embedded SQLCipher", result.stderr)
        self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_mac_runpath_on_ios_is_not_enough(self) -> None:
        result = self.run_script("--build-number", BUILD, FAKE_MISSING_IOS_RPATH="arm64")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("arm64) lacks the iOS runpath", result.stderr)
        self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_ios_runpath_alone_on_one_mac_architecture_prevents_upload(self) -> None:
        result = self.run_script("--build-number", BUILD, FAKE_MISSING_RPATH="x86_64")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("x86_64) lacks the macOS runpath", result.stderr)
        self.assertFalse(self.xcodebuild_calls("-exportArchive"))

    def test_mac_archive_without_a_profile_passes_for_an_app_store_connect_export(self) -> None:
        # The export method comes from the export options in use, also from the copy made
        # for --no-upload.
        for build, arguments in ((BUILD, ()), ("43", ("--no-upload",))):
            result = self.run_script("--build-number", build, "--platform", "macos", *arguments)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("skip  macos: app is signed with an application identifier", result.stdout)
            self.assertNotIn("FAIL", result.stdout)

    def test_mac_archive_without_an_application_identifier_fails_for_another_export_method(self) -> None:
        options = self.repo / "scripts" / "release" / "ExportOptions.plist"
        values = plistlib.loads(options.read_bytes())
        self.assertEqual(values["method"], "app-store-connect")
        options.write_bytes(plistlib.dumps({**values, "method": "developer-id"}))
        # Neither an application identifier nor a Keychain access group, which would count too.
        result = self.run_script("--build-number", BUILD, "--platform", "macos", FAKE_NO_KEYCHAIN_GROUP="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAIL  macos: app is signed with an application identifier", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_mac_archive_without_a_keychain_access_group_fails_before_the_export(self) -> None:
        # Audit I-2: with the App Store Connect export (the default) the archive's missing
        # application identifier is left to the export, but its missing Keychain access group is
        # not: the export keeps the archive's entitlements. Nothing is exported or uploaded.
        result = self.run_script("--build-number", BUILD, "--platform", "macos", FAKE_NO_KEYCHAIN_GROUP="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("skip  macos: app is signed with an application identifier", result.stdout)
        self.assertIn("FAIL  macos: app declares a Keychain access group", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])
        self.assert_signing_values_hidden(result)

    def test_archives_without_time_sensitive_notifications_upload_nothing(self) -> None:
        # Issue #44: the export keeps the archive's entitlements, so nothing adds them later.
        for build, platform in ((BUILD, "ios"), ("43", "macos")):
            with self.subTest(platform=platform):
                result = self.run_script("--build-number", build, "--platform", platform, FAKE_TIME_SENSITIVE="")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
                self.assertIn(f"FAIL  {platform}: app has Time Sensitive Notifications", result.stdout)
                self.assertIn("nothing was uploaded", result.stderr)
                self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])
                self.assert_signing_values_hidden(result)

    def test_an_extension_with_time_sensitive_notifications_uploads_nothing(self) -> None:
        for build, platform, bundle, label in (
            (BUILD, "ios", "OpenTodoWidgets.appex", "widget extension"),
            ("43", "ios", "OpenTodoWatchComplication.appex", "Watch complication"),
            ("44", "macos", "OpenTodoShare.appex", "Share extension"),
        ):
            with self.subTest(platform=platform, bundle=bundle):
                result = self.run_script(
                    "--build-number", build, "--platform", platform, FAKE_TIME_SENSITIVE=f"Dayline.app {bundle}")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
                self.assertIn(f"FAIL  {platform}: {label} has no Time Sensitive Notifications", result.stdout)
                self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_a_mac_archive_with_the_wrong_microphone_entitlements_uploads_nothing(self) -> None:
        # Issue #11: the app needs audio input for Ramble, and no extension may have it.
        for build, bundles, line in (
            (BUILD, "", "app may use the microphone"),
            ("43", "Dayline.app OpenTodoShare.appex", "Share extension has no microphone entitlement"),
        ):
            with self.subTest(bundles=bundles):
                result = self.run_script("--build-number", build, "--platform", "macos", FAKE_AUDIO_INPUT=bundles)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout.count("FAIL"), 1, result.stdout)
                self.assertIn(f"FAIL  macos: {line}", result.stdout)
                self.assertIn("nothing was uploaded", result.stderr)
                self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_without_an_expected_bundle_id_the_comparison_is_reported_as_skipped(self) -> None:
        result = self.run_script("--build-number", BUILD, "--platform", "macos")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_signing_values_hidden(result)
        self.assertNotIn("Watch app", result.stdout)
        self.assertIn("No expected bundle ID given", result.stdout)

    def test_another_bundle_id_in_local_xcconfig_fails_before_archiving(self) -> None:
        result = self.run_script("--build-number", BUILD, "--expect-bundle-id", EXPECTED_ID)
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("iPhone app bundle ID does not match the expected ID", result.stderr)
        self.assertIn("Nothing was archived.", result.stderr)
        self.assertEqual(self.xcodebuild_calls("archive"), [])
        self.assertFalse(self.out().exists())

    def test_a_watch_mismatch_reports_the_watch_target(self) -> None:
        result = self.run_script("--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID, FAKE_WATCH_ID=WATCH_ID)
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("iPhone app bundle ID matches the expected ID", result.stdout)
        self.assertIn("Mac app bundle ID matches the expected ID", result.stdout)
        self.assertIn("Watch app bundle ID does not match the expected ID", result.stderr)
        self.assertEqual(self.xcodebuild_calls("archive"), [])

    def test_expected_bundle_id_from_the_environment(self) -> None:
        result = self.run_script("--build-number", BUILD, OPENTODO_EXPECT_BUNDLE_ID=EXPECTED_ID)
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("bundle ID does not match the expected ID", result.stderr)
        self.assertEqual(self.xcodebuild_calls("archive"), [])

    def test_failed_archive_keeps_raw_diagnostic_in_the_local_log(self) -> None:
        result = self.run_script("--build-number", BUILD, "--platform", "ios", FAKE_ARCHIVE_FAILS="1")
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("ios-archive.log", result.stderr)
        local_log = (self.out() / "ios-archive.log").read_text()
        self.assertIn(f"error: raw diagnostic for {BUNDLE_ID}, team {TEAM_ID}", local_log)

    def test_malformed_expected_bundle_ids_are_refused(self) -> None:
        for bad in (f"{BUNDLE_ID}.watchkitapp", "opentodo", "com.example opentodo"):
            result = self.run_script("--build-number", BUILD, "--expect-bundle-id", bad)
            self.assertEqual(result.returncode, 1, bad)
            self.assertIn("error:", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_an_archive_with_another_bundle_id_uploads_nothing(self) -> None:
        # The settings resolve the expected ID, but the archived apps have another one.
        result = self.run_script(
            "--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID,
            FAKE_ARCHIVE_BUNDLE_ID=EXPECTED_ID)
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("FAIL  ios: app bundle ID matches the expected ID", result.stdout)
        self.assertIn("nothing was uploaded", result.stderr)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    # Push (Config/DaylinePush.xcconfig)

    def test_push_is_off_without_the_option(self) -> None:
        result = self.run_script("--build-number", BUILD)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.xcodebuild_calls("-xcconfig"), [])
        for platform in ("ios", "macos"):
            self.assertIn(f"ok    {platform}: app has push off (DaylinePushRelayURL)", result.stdout)
            self.assertIn(f"ok    {platform}: app has no push entitlement", result.stdout)

    def test_110_upload_requires_push_before_either_platform_exports(self) -> None:
        result = self.run_script("--build-number", BUILD, FAKE_VERSION="1.1.0")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Dayline 1.1.0 uploads require push", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_110_local_archive_cannot_bypass_push_with_upload_only(self) -> None:
        args = ("--platform", "ios", "--build-number", BUILD)
        local = self.run_script(*args, "--local-archives-only", FAKE_VERSION="1.1.0")
        self.assertEqual(local.returncode, 0, local.stdout + local.stderr)
        result = self.run_script(*args, "--upload-only")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Dayline 1.1.0 uploads require push", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_push_checks_the_exported_app_before_the_first_upload(self) -> None:
        result = self.run_script("--push", "--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID, FAKE_VERSION="1.1.0")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_signing_values_hidden(result)
        for call in self.xcodebuild_calls("-showBuildSettings") + self.xcodebuild_calls("archive"):
            self.assertIn("-xcconfig Config/DaylinePush.xcconfig", call)
        self.assertIn("skip  ios: app is signed for production pushes", result.stdout)
        self.assertIn("ok    macos: app has no push entitlement", result.stdout)
        self.assertIn("ok    ios: signed app is signed for production pushes", result.stdout)
        self.assertLess(result.stdout.index("ios: signed app is signed for"), result.stdout.index("Uploading"))
        exports = self.xcodebuild_calls("-exportArchive")
        self.assertEqual(len(exports), 3)
        self.assertIn("push-check-ios", exports[0])
        self.assertFalse([call for call in exports if "-xcconfig" in call])

    def test_push_without_upload_checks_the_one_export(self) -> None:
        result = self.run_script("--push", "--no-upload", "--platform", "ios", "--build-number", BUILD)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 1)
        self.assertIn("ok    ios: signed app has an App Store profile", result.stdout)

    def test_push_archives_stay_local_with_local_archives_only(self) -> None:
        result = self.run_script("--push", "--local-archives-only", "--build-number", BUILD)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])
        self.assertIn("Distribution signing remains unverified", result.stdout)

    def test_a_wrong_push_signature_in_the_export_uploads_nothing(self) -> None:
        for build, env in ((BUILD, {"FAKE_EXPORTED_APS": "development"}), ("43", {"FAKE_EXPORTED_APS": ""}),
                           ("44", {"FAKE_PROFILE_APS": "development"})):
            with self.subTest(env=env):
                if self.calls.exists():
                    self.calls.unlink()
                result = self.run_script("--push", "--build-number", build, **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("nothing was uploaded", result.stderr)
                self.assertNotIn("Uploading", result.stdout)
                self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 1)

    def test_an_archive_without_the_push_entitlement_exports_nothing(self) -> None:
        result = self.run_script("--push", "--platform", "ios", "--build-number", BUILD, FAKE_APS="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAIL  ios: app has a push entitlement", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_push_settings_that_do_not_fit_stop_before_archiving(self) -> None:
        for arguments, env, message in (
            ((), {"FAKE_LOCAL_PUSH": "1"}, "Give --push or turn it off"),
            (("--push",), {"FAKE_PUSH_RELAY": "https://push.example.com"}, "is not Dayline's relay"),
            (("--push",), {"FAKE_PUSH_ENVIRONMENT": "development"}, "must be production in Release"),
            (("--push",), {"FAKE_ENTITLEMENTS_FILE": "App/OpenTodo-KeychainSharing.entitlements"},
             "OPENTODO_APP_ENTITLEMENTS"),
        ):
            with self.subTest(env=env):
                result = self.run_script(*arguments, "--build-number", BUILD, **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertEqual(self.xcodebuild_calls("archive"), [])

    def test_push_needs_the_ios_app(self) -> None:
        result = self.run_script("--push", "--platform", "macos", "--build-number", BUILD)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--push is for the iPhone and iPad app", result.stderr)
        self.assertFalse(self.calls.exists())

    def test_upload_only_must_repeat_the_push_option(self) -> None:
        self.assertEqual(self.run_script(
            "--push", "--platform", "ios", "--local-archives-only", "--build-number", BUILD).returncode, 0)
        upload = ("--upload-only", "--platform", "ios", "--build-number", BUILD)
        result = self.run_script(*upload)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("FAIL  ios: app has push off", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])
        # The folder of an attempt is named after the second it started in.
        for attempt in self.out().glob("upload-*"):
            shutil.rmtree(attempt)
        result = self.run_script(*upload, "--push")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 2)

    # Upload only

    def test_upload_gate_blocks_unapproved_or_mismatched_archives(self):
        result = self.run_script("--build-number", BUILD, "--platform", "ios", FAKE_BLOCK="yes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Release CI", result.stderr)
        (self.out() / "revision").write_text("b" * 40)
        result = self.run_script("--upload-only", "--build-number", BUILD, "--platform", "ios")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("revision", result.stderr)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_upload_only_checks_and_uploads_existing_archives_without_archiving(self) -> None:
        result = self.run_script("--build-number", BUILD, "--no-upload")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.calls.unlink()

        result = self.run_script("--upload-only", "--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Upload only", result.stdout)
        self.assertEqual(self.xcodebuild_calls("archive"), [])
        self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 2)
        self.assertIn("ok    ios: app bundle ID matches the expected ID", result.stdout)
        attempts = sorted(self.out().glob("upload-*"))
        self.assertEqual(len(attempts), 1)
        self.assertTrue((attempts[0] / "ios-checks.txt").is_file())
        self.assertTrue((attempts[0] / "export-macos").is_dir())
        # The first run's export stays as it was.
        self.assertTrue((self.out() / "export-ios").is_dir())

    def test_upload_only_refuses_archives_with_another_bundle_id(self) -> None:
        self.assertEqual(self.run_script("--build-number", BUILD, "--platform", "ios", "--no-upload").returncode, 0)
        self.calls.unlink()
        result = self.run_script(
            "--upload-only", "--build-number", BUILD, "--platform", "ios", "--expect-bundle-id", EXPECTED_ID)
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("FAIL  ios: Watch bundle ID matches the expected ID", result.stdout)
        self.assertEqual(self.xcodebuild_calls("-exportArchive"), [])

    def test_upload_only_needs_the_build_number_and_its_archives(self) -> None:
        result = self.run_script("--upload-only")
        self.assertEqual(result.returncode, 1)
        self.assertIn("--upload-only needs the --build-number", result.stderr)

        result = self.run_script("--upload-only", "--build-number", BUILD)
        self.assertEqual(result.returncode, 1)
        self.assertIn("does not exist", result.stderr)

        self.assertEqual(self.run_script("--build-number", BUILD, "--platform", "ios", "--no-upload").returncode, 0)
        result = self.run_script("--upload-only", "--build-number", BUILD)
        self.assertEqual(result.returncode, 1)
        self.assertIn("OpenTodo-macos.xcarchive is missing", result.stderr)

        result = self.run_script("--upload-only", "--no-upload", "--build-number", BUILD)
        self.assertEqual(result.returncode, 1)
        self.assertIn("exclude each other", result.stderr)

    def test_a_failed_upload_names_the_upload_only_command(self) -> None:
        result = self.run_script("--build-number", BUILD, "--expect-bundle-id", BUNDLE_ID, FAKE_EXPORT_FAILS="macos")
        self.assertEqual(result.returncode, 1)
        self.assert_signing_values_hidden(result)
        self.assertIn("ios: build 42 uploaded", result.stderr)
        self.assertIn("OPENTODO_EXPECT_BUNDLE_ID", result.stderr)
        self.assertIn("--upload-only --build-number 42 --platform macos", result.stderr)

        self.calls.unlink()
        result = self.run_script("--upload-only", "--build-number", BUILD, "--platform", "macos")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.xcodebuild_calls("-exportArchive")), 1)

    def test_an_existing_build_folder_is_refused_without_upload_only(self) -> None:
        self.out().mkdir(parents=True)
        result = self.run_script("--build-number", BUILD)
        self.assertEqual(result.returncode, 1)
        self.assertIn("--upload-only", result.stderr)

    # App Store Connect API key

    def key(self, mode: int = 0o600, inside: bool = False) -> Path:
        folder = self.repo / "keys" if inside else self.outside
        folder.mkdir(exist_ok=True)
        path = folder / "AuthKey_TEST.p8"
        path.write_text("not a key\n")
        path.chmod(mode)
        return path

    def auth_arguments(self) -> list[str]:
        line = self.xcodebuild_calls("-exportArchive")[0].split()
        return [line[line.index(name) + 1] for name in (
            "-authenticationKeyPath", "-authenticationKeyID", "-authenticationKeyIssuerID")]

    def test_api_key_with_issuer_id_from_a_file(self) -> None:
        key = self.key()
        issuer = self.outside / "issuer.txt"
        issuer.write_text(f"{ISSUER}\n")
        result = self.run_script(
            "--build-number", BUILD, "--platform", "macos",
            OPENTODO_ASC_KEY_PATH=key.name, OPENTODO_ASC_KEY_ID="TESTKEY", OPENTODO_ASC_ISSUER_ID_FILE=str(issuer))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("warning", result.stderr)
        # A relative key path is taken from the folder the script was started in.
        self.assertEqual(self.auth_arguments(), [str(key), "TESTKEY", ISSUER])
        self.assertNotIn(ISSUER, result.stdout + result.stderr)
        self.assertNotIn("TESTKEY", result.stdout + result.stderr)

    def test_api_key_readable_by_others_warns(self) -> None:
        key = self.key(0o644)
        result = self.run_script(
            "--build-number", BUILD, "--platform", "macos",
            OPENTODO_ASC_KEY_PATH=str(key), OPENTODO_ASC_KEY_ID="TESTKEY", OPENTODO_ASC_ISSUER_ID=ISSUER)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("warning: the API key file has permissions -rw-r--r--", result.stderr)
        self.assertIn("chmod 600", result.stderr)

    def test_api_key_settings_that_are_refused(self) -> None:
        key = self.key()
        issuer = self.outside / "issuer.txt"
        issuer.write_text(ISSUER)
        empty = self.outside / "empty.txt"
        empty.write_text("\n")
        inside_issuer = self.repo / "issuer.txt"
        inside_issuer.write_text(ISSUER)
        cases = (
            ({"OPENTODO_ASC_KEY_PATH": str(key)}, "set all three"),
            ({"OPENTODO_ASC_KEY_PATH": str(self.key(inside=True)), "OPENTODO_ASC_KEY_ID": "K",
              "OPENTODO_ASC_ISSUER_ID": ISSUER}, "outside the repository"),
            ({"OPENTODO_ASC_KEY_PATH": str(key), "OPENTODO_ASC_KEY_ID": "K", "OPENTODO_ASC_ISSUER_ID": ISSUER,
              "OPENTODO_ASC_ISSUER_ID_FILE": str(issuer)}, "not both"),
            ({"OPENTODO_ASC_KEY_PATH": str(key), "OPENTODO_ASC_KEY_ID": "K",
              "OPENTODO_ASC_ISSUER_ID_FILE": str(empty)}, "is empty"),
            ({"OPENTODO_ASC_KEY_PATH": str(key), "OPENTODO_ASC_KEY_ID": "K",
              "OPENTODO_ASC_ISSUER_ID_FILE": str(inside_issuer)}, "issuer ID file outside the repository"),
            ({"OPENTODO_ASC_KEY_PATH": str(key), "OPENTODO_ASC_KEY_ID": "K",
              "OPENTODO_ASC_ISSUER_ID_FILE": str(self.outside / "missing")}, "is not a file"),
        )
        for env, message in cases:
            result = self.run_script("--build-number", BUILD, **env)
            self.assertEqual(result.returncode, 1, env)
            self.assertIn(message, result.stderr, env)
        self.assertFalse(self.calls.exists())


if __name__ == "__main__":
    unittest.main()
