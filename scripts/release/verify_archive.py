#!/usr/bin/env python3
"""Checks an OpenTodo .xcarchive before it is exported and uploaded.

Called by scripts/release/archive.sh after each `xcodebuild archive`, and again before an
--upload-only export; runs on any Python 3.9+
(tests: scripts/release/test_verify_archive.py, also on Linux). Fails (exit 1) when:

- the app's Info.plist holds a non-empty `OpenTodoDefaultServerURL` (Release builds must never
  embed a server address), or the text given in OPENTODO_RELEASE_FORBIDDEN_TEXT (the Debug
  server's host) appears in any file of the app;
- the Labs experiments, which belong to Debug builds only (docs/labs-access.md), left a trace in
  any file of the app: their code, their strings or their help;
- test code, which belongs to Debug builds only, left a trace in any file of the app: the fake
  sign-in service or the launch arguments and defaults the UI tests start the app with (audit
  I-14);
- the placeholder that Debug builds had before Ramble (WP-52, U7) is back in any file of the app.
  Ramble itself (issue #11) replaced it and ships in every build;
- the iPhone or Mac app's Info.plist has no real text for the microphone question
  (`NSMicrophoneUsageDescription`), which Ramble needs, or an extension has one. Ramble transcribes
  with SpeechAnalyzer on the device, which needs no `NSSpeechRecognitionUsageDescription`;
- the app, the Watch app or an extension is not named Dayline (`CFBundleDisplayName`);
- a text of an App Intent (a title, a description, a parameter or a phrase, in
  `Metadata.appintents` and its translations in the bundle's `.lproj` tables) contains
  "Apple": App Store Connect refuses such a build after the upload (ITMS-90626, TestFlight build
  20261218.350);
- a privacy manifest is missing, declares tracking, or, for the app, the Watch app and the widget
  extension, does not declare UserDefaults with reason CA92.1 (they link OpenTodoDesignSystem);
- the build number (`CFBundleVersion`) is not the one archive.sh asked for, or the Watch app's
  version, build number or bundle IDs do not match the iPhone app;
- the widget extension (`PlugIns/OpenTodoWidgets.appex`, iPhone and Mac) is missing, is not a
  WidgetKit extension, or its bundle ID, version, build number or App Group do not match the app;
- the Share extension (`PlugIns/OpenTodoShare.appex`, iPhone and Mac) is missing, is not a Share
  extension, or its bundle ID (`<app>.share`), version, build number or App Group do not match
  the app;
- the Watch complication (`OpenTodoWatch.app/PlugIns/OpenTodoWatchComplication.appex`) is
  missing, is not a WidgetKit extension, or its bundle ID (`<Watch app>.widgets`), version,
  build number or App Group do not match the Watch app;
- the Watch app has not the Watch's own App Group (`OpenTodoAppGroup`: the app's group plus
  `.watch`, audit G-20), where it writes what the complications show;
- the app has no App Group (`OpenTodoAppGroup`), or an iPhone group that does not start with
  `group.`;
- the bundle ID is still the placeholder prefix `com.example`, or, given `--expect-bundle-id
  <id>`, the app's bundle ID is not `<id>` or the Watch app's is not `<id>.watchkitapp`;
- an app or extension embeds an export compliance answer or code instead of leaving the
  encryption questions to App Store Connect (see docs/release.md, "Export compliance");
- the app's ATS settings differ from the local networking policy, the app lacks its local network
  purpose, or the Watch app declares either setting;
- a privacy manifest (`PrivacyInfo.xcprivacy`) is missing or declares tracking;
- push (docs/release.md, "Push builds") is not what the caller asked for. Without `--push` the
  app's Info.plist must name no relay and no APNs environment (`DaylinePushRelayURL`,
  `DaylinePushEnvironment`), and its signed entitlements hold no push entitlement. With `--push`
  (iOS only) the relay must be exactly the one in `PUSH_RELAY`, the environment `production`,
  `UIBackgroundModes` must list `remote-notification`, and the signature must have
  `aps-environment`. An App Store Connect export signs the app again, so an archive signed for
  `development` is left to the check of the exported app. The Mac app, the Watch app and the
  extensions never have a push entitlement;
- given `--signed-ios-app <app>` instead of an archive, with its signed entitlements, its decoded
  provisioning profile and `--push-environment`: relay, Info.plist, signature and profile don't
  all belong to that environment. For `production` the profile must also be an App Store one, as
  TestFlight uses. archive.sh runs this on the exported app before it uploads;
- given the signed entitlements: a push entitlement is present without `--push`, the Mac app is
  not sandboxed or cannot make outgoing connections, a configured Keychain access group is
  missing from `keychain-access-groups`, or the App Group is missing from
  `com.apple.security.application-groups`;
- given the iPhone or Mac app's signed entitlements: they lack Time Sensitive Notifications
  (`com.apple.developer.usernotifications.time-sensitive`, issue #44). Without it the system
  treats the reminders like any other;
- given the Mac app's signed entitlements: they declare no Keychain access group at all
  (`keychain-access-groups`, App/OpenTodo-Mac.entitlements in Release). The App Store Connect
  export signs the app again but keeps the archive's entitlements, adding only the application
  identifier, so an archive without the group ships without it, whatever the export method and
  whether or not a profile is embedded (TestFlight build 20261213.904, audit I-2);
- given the Mac app's signed entitlements: they lack audio input
  (`com.apple.security.device.audio-input`, issue #11). Without it App Sandbox and the hardened
  runtime keep the microphone from Ramble. The export adds none either;
- the Mac app's signed entitlements hold neither an application identifier nor a Keychain
  access group (its Keychain would not work, security review S10) although this signature is
  the one that ships. That is the case when the archive embeds a provisioning profile, or when
  the export is not an App Store Connect export (`--export-method`, which archive.sh reads from
  the export options it uses; not given counts as "not App Store Connect"). An archive made
  with automatic signing is normally signed for development without a profile, so its app has
  no application identifier; an App Store Connect export signs it again with a distribution
  profile, which adds one. For such an archive the check is reported as left to the export:
  this script sees the archive, not the exported package, so it cannot confirm it there.
  Where the distributed app itself can be read (Xcode Cloud, ci_scripts/ci_post_xcodebuild.sh),
  `--signed-app-entitlements <plist>` checks its entitlements for this, the Keychain access
  group, Time Sensitive Notifications and audio input, and nothing else;
- given the widget or Share extension's signed entitlements: it lacks the App Group, has a push
  entitlement, Time Sensitive Notifications (only the app schedules reminders), the microphone
  (only the app records) or the app's Keychain access group (it holds no credentials), or on the
  Mac is not sandboxed or may make outgoing connections (it never uses the network);
- given the Watch app's signed entitlements: they lack the Watch's App Group;
- given the Watch complication's signed entitlements: it lacks the Watch's App Group, or has a
  push entitlement, Time Sensitive Notifications, the microphone or a Keychain access group (it
  holds no credentials).

Prints the result of each check. Signing identifiers and hostnames stay out of the report.
"""

from __future__ import annotations

import argparse
import json
import os
import plistlib
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

APP_NAME = "Dayline.app"
WATCH_APP_NAME = "OpenTodoWatch.app"
WIDGETS_NAME = "OpenTodoWidgets.appex"
SHARE_NAME = "OpenTodoShare.appex"
COMPLICATION_NAME = "OpenTodoWatchComplication.appex"
WIDGETKIT_EXTENSION_POINT = "com.apple.widgetkit-extension"
SHARE_EXTENSION_POINT = "com.apple.share-services"
APP_GROUPS = "com.apple.security.application-groups"
PLACEHOLDER_PREFIX = "com.example"
# The name people see for the app and everything it installs. OpenTodo names the server only.
DISPLAY_NAME = "Dayline"
# App Store Connect refuses an App Intent text with this word, in any letter case and language.
INTENT_FORBIDDEN_WORD = re.compile(r"apple", re.IGNORECASE)
# Labs (docs/labs-access.md) must not ship: type names and identifiers in the binaries, and the
# files its String Catalogs and help articles become.
# Release builds name the Keychain service Labs stored its credentials under, "Dayline Labs
# multi-server credentials", on purpose: they remove those items once (RetiredLabsCredentials,
# audit I-10). It matches none of these markers.
LABS_MARKERS = (b"LabsAccess", b"MultiServerLab", b"LabSidebar", b"labs-multi-server")
LABS_FILES = re.compile(r"(Labs|LabsAccess|MultiServer)\.(strings|stringsdict|loctable)|labs(-servers)?\.md")
# Test code must not ship either (audit I-14): the fake sign-in service, and the launch arguments
# and defaults the UI tests start the app with, which Release builds ignore (`#if DEBUG`).
TEST_MARKERS = (
    b"FakeSignInService", b"--sign-in-scenario", b"--show-sign-in", b"--ramble-available",
    b"--fixture-database-retry", b"OpenTodoResetSettings", b"OpenTodoResetQuickAddDraft",
    b"OpenTodoResetWorkCompleted", b"OpenTodoResetHomeCompleted", b"OpenTodoResetNavigation",
    b"OpenTodoQuickAction", b"--quick-actions-fixture-count",
    b"--quick-add-recovery", b"--switching-fixture", b"--revocable-alpha-team",
    b"--revocable-alpha-launch", b"--profile-from-1.0", b"--hold-alpha-save",
    b"--long-inbox", b"--enrol-server", b"--encrypted-beta",
)
# The placeholder that stood in for Ramble in Debug builds (U7) was removed when Ramble shipped
# (issue #11). A regression check that it stays out: its view's type name and accessibility
# identifier. Not the word "Ramble", which the real feature's code and texts use.
RAMBLE_PLACEHOLDER_MARKERS = (b"RamblePlaceholderView", b"ramble-placeholder")
USER_DEFAULTS_API = "NSPrivacyAccessedAPICategoryUserDefaults"
USER_DEFAULTS_REASON = "CA92.1"
FILE_TIMESTAMP_API = "NSPrivacyAccessedAPICategoryFileTimestamp"
FILE_TIMESTAMP_REASON = "C617.1"
FORBIDDEN_TEXT_ENV = "OPENTODO_RELEASE_FORBIDDEN_TEXT"
APS_ENVIRONMENT = "aps-environment"  # The iOS key; the other one is the Mac's.
PUSH_ENTITLEMENTS = (APS_ENVIRONMENT, "com.apple.developer.aps-environment")
# Push in the iPhone and iPad app, only with Config/DaylinePush.xcconfig.
PUSH_RELAY_KEY = "DaylinePushRelayURL"
PUSH_ENVIRONMENT_KEY = "DaylinePushEnvironment"
PUSH_RELAY = "https://push.dayline-todo.app"
PUSH_ENVIRONMENTS = ("development", "production")
PUSH_BACKGROUND_MODE = "remote-notification"
# Lets a reminder break through a Focus (issue #44). The app has it in every Release build
# (App/OpenTodo-iOS.entitlements, App/OpenTodo-Mac.entitlements and, when Local.xcconfig names it,
# App/OpenTodo-KeychainSharing.entitlements); no extension may have it.
TIME_SENSITIVE = "com.apple.developer.usernotifications.time-sensitive"
# Ramble records speech in the iPhone and Mac app (issue #11, docs/ramble.md): the text of the
# system's microphone question and, on the Mac, the audio input entitlement
# (ENABLE_RESOURCE_ACCESS_AUDIO_INPUT in project.yml). No extension records.
MICROPHONE_PURPOSE = "NSMicrophoneUsageDescription"
AUDIO_INPUT = "com.apple.security.device.audio-input"
MICROPHONE_ENTITLEMENTS = (AUDIO_INPUT, "com.apple.security.device.microphone")
# What gives a Mac app the data protection keychain: the application identifier of a
# provisioning profile, or a Keychain access group.
APP_IDENTIFIER_ENTITLEMENTS = (
    "com.apple.application-identifier", "application-identifier", "keychain-access-groups")
# The export method (ExportOptions.plist, `method`) whose export always signs the app again with
# a distribution profile.
APP_STORE_CONNECT_METHOD = "app-store-connect"
PROVISIONING_PROFILE_NAME = "embedded.provisionprofile"
WATCH_SUFFIX = ".watchkitapp"
# The Watch's own App Group is the app's plus this (OPENTODO_WATCH_APP_GROUP, audit G-20).
WATCH_GROUP_SUFFIX = ".watch"
# Reverse-DNS: at least two dot-separated parts of letters, digits and hyphens.
BUNDLE_ID_PATTERN = re.compile(r"[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")


class Report:
    def __init__(self) -> None:
        self.failures = 0

    def check(self, ok: bool, name: str, detail: str = "") -> bool:
        if ok:
            print(f"ok    {name}")
        else:
            self.failures += 1
            print(f"FAIL  {name}" + (f": {detail}" if detail else ""))
        return ok

    def skip(self, name: str, reason: str) -> None:
        """A check that does not apply to this archive; it is neither passed nor failed."""
        print(f"skip  {name}: {reason}")


def expected_bundle_id_problem(bundle_id: str) -> str | None:
    """Why `bundle_id` cannot be an expected app bundle ID, or None when it can."""
    if not BUNDLE_ID_PATTERN.fullmatch(bundle_id):
        return "not a bundle ID (reverse-DNS, for example com.example.opentodo)"
    if bundle_id.endswith(WATCH_SUFFIX):
        return f"give the app's bundle ID, without {WATCH_SUFFIX}"
    return None


def load_plist(path: Path) -> dict | None:
    try:
        with path.open("rb") as file:
            value = plistlib.load(file)
    except (OSError, plistlib.InvalidFileException, ValueError):
        return None
    return value if isinstance(value, dict) else None


def forbidden_needles(text: str) -> list[bytes]:
    """The host of a server URL (or the text itself when it has no scheme), as bytes."""
    text = text.strip()
    if not text:
        return []
    host = urlsplit(text).hostname if "://" in text else text.split("/")[0]
    host = (host or "").strip()
    if not host:
        return []
    needles = {host, host.lower()}
    return [needle.encode("utf-8") for needle in sorted(needles)]


def files_containing(root: Path, needles: list[bytes]) -> list[Path]:
    hits = []
    for path in sorted(root.rglob("*")):
        if not path.is_file() or path.is_symlink():
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        lowered = data.lower()
        if any(needle in data or needle.lower() in lowered for needle in needles):
            hits.append(path.relative_to(root))
    return hits


def check_universal_ios(report: Report, info: dict, label: str) -> None:
    families = info.get("UIDeviceFamily")
    report.check(
        isinstance(families, list) and 1 in families and 2 in families,
        f"ios: {label} supports iPhone and iPad", f"UIDeviceFamily is {families!r}")


def check_local_networking(report: Report, info: dict, label: str) -> None:
    ats = info.get("NSAppTransportSecurity")
    valid = isinstance(ats, dict) and set(ats) == {"NSAllowsLocalNetworking"} and ats["NSAllowsLocalNetworking"] is True
    report.check(valid, f"{label}: ATS sets only NSAllowsLocalNetworking")
    purpose = info.get("NSLocalNetworkUsageDescription")
    report.check(isinstance(purpose, str) and bool(purpose.strip()), f"{label}: local network purpose set")


def check_microphone_purpose(report: Report, info: dict, label: str) -> None:
    """Fails an app without a real text for the microphone question: the system ends an app that
    asks without one. An empty text, a single word ("TODO") and a build setting that was not
    filled in are no explanation."""
    purpose = info.get(MICROPHONE_PURPOSE)
    report.check(
        isinstance(purpose, str) and len(purpose.split()) > 1 and "$(" not in purpose,
        f"{label}: microphone purpose set",
        f"{MICROPHONE_PURPOSE} in Config/OpenTodo-Info.plist must say what Ramble records for")


def check_no_labs(report: Report, app: Path, platform: str) -> None:
    hits = set(files_containing(app, list(LABS_MARKERS)))
    hits.update(path.relative_to(app) for path in app.rglob("*") if LABS_FILES.fullmatch(path.name))
    report.check(
        not hits, f"{platform}: Labs is not in the app",
        "found in " + ", ".join(str(path) for path in sorted(hits)) + " (docs/labs-access.md)")


def check_no_test_code(report: Report, app: Path, platform: str) -> None:
    hits = files_containing(app, list(TEST_MARKERS))
    report.check(
        not hits, f"{platform}: test code is not in the app",
        "found in " + ", ".join(str(path) for path in hits)
        + " (Debug builds only: fake sign-in, UI test launch arguments)")


def check_no_ramble_placeholder(report: Report, app: Path, platform: str) -> None:
    hits = files_containing(app, list(RAMBLE_PLACEHOLDER_MARKERS))
    report.check(
        not hits, f"{platform}: the Ramble placeholder is not in the app",
        "found in " + ", ".join(str(path) for path in hits)
        + " (Ramble replaced it, issue #11)")


def load_strings(path: Path) -> dict:
    """A compiled `.strings` table: a binary plist (iOS) or an XML plist, also in UTF-16 with
    a byte order mark (macOS). Empty when it can't be read."""
    try:
        data = path.read_bytes()
    except OSError:
        return {}
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        try:
            text = data.decode("utf-16")
        except UnicodeDecodeError:
            return {}
        data = re.sub(r'encoding="[^"]*"', 'encoding="UTF-8"', text, count=1).encode("utf-8")
    try:
        value = plistlib.loads(data)
    except Exception:  # plistlib raises ValueError, InvalidFileException or an expat error
        return {}
    return value if isinstance(value, dict) else {}


def localized_references(value: object) -> list[tuple[str, str]]:
    """Every localized text in App Intents metadata: the dictionaries with a `key` and a
    `table`, as (key, table)."""
    found: list[tuple[str, str]] = []
    if isinstance(value, dict):
        key, table = value.get("key"), value.get("table")
        if isinstance(key, str) and isinstance(table, str):
            found.append((key, table))
        for item in value.values():
            found.extend(localized_references(item))
    elif isinstance(value, list):
        for item in value:
            found.extend(localized_references(item))
    return found


def intent_texts_with_forbidden_word(app: Path) -> list[str]:
    """The App Intent texts in `app` and its nested bundles that contain "Apple": the keys in
    each bundle's `Metadata.appintents/extract.actionsdata` and their values in the bundle's
    `<language>.lproj/<table>.strings`, as "<bundle>: <text>"."""
    hits: list[str] = []
    for metadata in sorted(app.rglob("Metadata.appintents/extract.actionsdata")):
        bundle = metadata.parent.parent
        try:
            data = json.loads(metadata.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            hits.append(f"{bundle.relative_to(app.parent)}: unreadable {metadata.name}")
            continue
        texts: set[str] = set()
        for key, table in localized_references(data):
            texts.add(key)
            for strings in bundle.glob(f"*.lproj/{table}.strings"):
                value = load_strings(strings).get(key)
                if isinstance(value, str):
                    texts.add(value)
        hits.extend(
            f"{bundle.relative_to(app.parent)}: {text!r}"
            for text in sorted(texts) if INTENT_FORBIDDEN_WORD.search(text))
    return hits


def check_intent_texts(report: Report, app: Path, platform: str) -> None:
    hits = intent_texts_with_forbidden_word(app)
    report.check(
        not hits, f"{platform}: no App Intent text contains \"Apple\"",
        "; ".join(hits) + " (App Store Connect refuses the build, ITMS-90626)")


def check_export_compliance(report: Report, info: dict, label: str) -> None:
    report.check(
        "ITSAppUsesNonExemptEncryption" not in info and "ITSEncryptionExportComplianceCode" not in info,
        f"{label} leaves export compliance to App Store Connect",
        'remove embedded encryption answers and codes until reviewed per docs/release.md, "Export compliance"')


def check_display_name(report: Report, info: dict, label: str) -> None:
    name = info.get("CFBundleDisplayName")
    report.check(name == DISPLAY_NAME, f"{label} is named {DISPLAY_NAME}", f"CFBundleDisplayName is {name!r}")


def check_privacy_manifest(
    report: Report, path: Path, label: str, *, uses_defaults: bool = False, checks_database_file: bool = False,
) -> None:
    manifest = load_plist(path)
    if not report.check(manifest is not None, f"{label} has a privacy manifest", "PrivacyInfo.xcprivacy missing"):
        return
    report.check(
        manifest.get("NSPrivacyTracking") is False,
        f"{label} privacy manifest declares no tracking",
        "NSPrivacyTracking must be false")
    for required, api, reason, name in (
        (uses_defaults, USER_DEFAULTS_API, USER_DEFAULTS_REASON, "UserDefaults"),
        (checks_database_file, FILE_TIMESTAMP_API, FILE_TIMESTAMP_REASON, "FileTimestamp"),
    ):
        if not required:
            continue
        reasons = [
            value for entry in manifest.get("NSPrivacyAccessedAPITypes") or []
            if entry.get("NSPrivacyAccessedAPIType") == api
            for value in entry.get("NSPrivacyAccessedAPITypeReasons") or []]
        report.check(reason in reasons, f"{label} privacy manifest declares {name} ({reason})")


def check_push_info(report: Report, info: dict, label: str, environment: str) -> None:
    """The push keys of the app's Info.plist for `environment`; empty means push is off."""
    if not environment:
        for key in (PUSH_RELAY_KEY, PUSH_ENVIRONMENT_KEY):
            report.check(
                info.get(key, "") == "", f"{label} has push off ({key})",
                "not empty; Config/DaylinePush.xcconfig is in use, but push was not asked for (--push)")
        return
    report.check(
        info.get(PUSH_RELAY_KEY) == PUSH_RELAY, f"{label} uses Dayline's push relay",
        f"{PUSH_RELAY_KEY} must be exactly {PUSH_RELAY} (Config/DaylinePush.xcconfig)")
    report.check(
        info.get(PUSH_ENVIRONMENT_KEY) == environment, f"{label} asks the relay for {environment} pushes",
        f"{PUSH_ENVIRONMENT_KEY} must be {environment} (Config/DaylinePush.xcconfig)")
    modes = info.get("UIBackgroundModes")
    report.check(
        isinstance(modes, list) and PUSH_BACKGROUND_MODE in modes,
        f"{label} has the background mode {PUSH_BACKGROUND_MODE}", "UIBackgroundModes in Config/OpenTodo-Info.plist")


def check_archived_push_entitlement(
    report: Report, entitlements: dict, label: str, export_method: str,
) -> None:
    """The push entitlement of an iOS archive made with push on.

    Automatic signing archives with a development profile, so the archive says `development`.
    Only an App Store Connect export replaces that; for any other method the archive must say
    `production` itself.
    """
    value = entitlements.get(APS_ENVIRONMENT)
    if not report.check(
            value in PUSH_ENVIRONMENTS, f"{label} has a push entitlement",
            f"{APS_ENVIRONMENT} missing or unknown: sign with App/OpenTodo-iOS-Push.entitlements"):
        return
    name = f"{label} is signed for production pushes"
    if value == "development" and export_method == APP_STORE_CONNECT_METHOD:
        report.skip(name, "the archive is signed for development; the App Store Connect export signs it again")
    else:
        report.check(value == "production", name, f"{APS_ENVIRONMENT} is {value}")


def verify_signed_ios_app(
    app: Path, entitlements_path: Path, profile_path: Path, environment: str, expected_bundle_id: str = "",
) -> int:
    """Checks that an iOS app signed with push on belongs to one APNs environment throughout;
    returns the number of failures.

    `entitlements_path` holds the app's signed entitlements, `profile_path` its embedded
    provisioning profile as a plist (`security cms -D -i`).
    """
    report = Report()
    label = "ios: signed app"
    info = load_plist(app / "Info.plist")
    entitlements = load_plist(entitlements_path)
    profile = load_plist(profile_path)
    readable = [
        report.check(value is not None, f"{label} {name} readable")
        for value, name in ((info, "Info.plist"), (entitlements, "entitlements"), (profile, "provisioning profile"))]
    if not all(readable):
        return report.failures

    check_push_info(report, info, label, environment)
    bundle_id = info.get("CFBundleIdentifier")
    if expected_bundle_id:
        report.check(bundle_id == expected_bundle_id, f"{label} bundle ID matches the expected ID")
    report.check(
        entitlements.get(APS_ENVIRONMENT) == environment, f"{label} is signed for {environment} pushes",
        f"{APS_ENVIRONMENT} is {entitlements.get(APS_ENVIRONMENT)!r}")

    allowed = profile.get("Entitlements")
    allowed = allowed if isinstance(allowed, dict) else {}
    report.check(
        allowed.get(APS_ENVIRONMENT) == environment, f"{label}'s profile allows {environment} pushes",
        f"{APS_ENVIRONMENT} in the profile is {allowed.get(APS_ENVIRONMENT)!r}; the App ID needs Push Notifications")
    # A wildcard profile can't have push, and another app's profile is the wrong one.
    identifier = entitlements.get("application-identifier")
    report.check(
        isinstance(identifier, str) and isinstance(bundle_id, str) and bool(bundle_id)
        and identifier.partition(".")[2] == bundle_id and allowed.get("application-identifier") == identifier,
        f"{label}'s profile belongs to this app", "its application-identifier is another one or a wildcard")
    if environment == "production":
        debuggable = [
            name for name, values in (("signature", entitlements), ("profile", allowed))
            if values.get("get-task-allow", False) is not False]
        report.check(not debuggable, f"{label} is not debuggable", "get-task-allow in the " + " and ".join(debuggable))
        report.check(
            "ProvisionedDevices" not in profile and not profile.get("ProvisionsAllDevices"),
            f"{label} has an App Store profile", "the profile is for registered devices or enterprise distribution")
    return report.failures


def check_entitlements(
    report: Report, path: Path | None, label: str, *, is_mac: bool, keychain_group: str, app_group: str = "",
    requires_app_identifier: bool | None = None, requires_keychain_group: bool = False,
    requires_time_sensitive: bool = False, push: bool = False, export_method: str = "",
) -> None:
    """Checks a bundle's signed entitlements.

    `requires_app_identifier` is for the Mac app only: True fails entitlements without an
    application identifier or Keychain access group, False reports that check as left to the
    App Store Connect export (see `mac_signature_ships`), None leaves it out.
    `requires_keychain_group`, also for the Mac app only, fails entitlements that declare no
    Keychain access group (`check_mac_keychain_group`). Unlike the application identifier, no
    export adds one, so it is checked on every archive.
    `requires_time_sensitive` is for the iPhone and the Mac app, not the Watch app
    (`check_time_sensitive`).
    `push` is for the iPhone and iPad app of an archive made with push on; every other bundle
    fails with a push entitlement.
    """
    if path is None:
        if push:
            report.check(False, f"{label} has a push entitlement", "push needs the signed entitlements")
        return
    entitlements = load_plist(path)
    if not report.check(entitlements is not None, f"{label} entitlements readable"):
        return
    if app_group:
        report.check(
            app_group in (entitlements.get(APP_GROUPS) or []),
            f"{label} entitlements contain the App Group",
            "register the App Group (docs/release.md, \"App Group\")")
    if push:
        check_archived_push_entitlement(report, entitlements, label, export_method)
    else:
        present = [key for key in PUSH_ENTITLEMENTS if key in entitlements]
        report.check(not present, f"{label} has no push entitlement", ", ".join(present))
    if requires_time_sensitive:
        check_time_sensitive(report, entitlements, label)
    if is_mac:
        report.check(
            entitlements.get("com.apple.security.app-sandbox") is True,
            f"{label} is sandboxed", "com.apple.security.app-sandbox missing")
        report.check(
            entitlements.get("com.apple.security.network.client") is True,
            f"{label} may make outgoing connections", "com.apple.security.network.client missing")
        check_mac_audio_input(report, entitlements, label)
    if requires_app_identifier:
        check_app_identifier(report, entitlements, label)
    elif requires_app_identifier is False:
        report.skip(
            f"{label} is signed with an application identifier (data protection keychain)",
            "the archive has no provisioning profile; the App Store Connect export signs the app "
            "again with one, and that package is not checked here")
    if requires_keychain_group:
        check_mac_keychain_group(report, entitlements, label)
    if keychain_group:
        groups = entitlements.get("keychain-access-groups") or []
        report.check(
            keychain_group in groups,
            f"{label} entitlements contain the configured Keychain access group",
            "set OPENTODO_APP_ENTITLEMENTS in Config/Local.xcconfig (docs/release.md)")


def check_time_sensitive(report: Report, entitlements: dict, label: str) -> None:
    """Fails an app, archived or distributed, without Time Sensitive Notifications (issue #44).

    Only a Boolean true grants it. The export keeps the archive's entitlements, so an archive
    without it ships without it.
    """
    report.check(
        entitlements.get(TIME_SENSITIVE) is True,
        f"{label} has Time Sensitive Notifications",
        f"the Release entitlements need {TIME_SENSITIVE} (docs/reminder-actions-1.1.md, \"Entitlement\")")


def check_mac_audio_input(report: Report, entitlements: dict, label: str) -> None:
    """Fails a Mac app, archived or distributed, that may not use the microphone (issue #11).

    Only a Boolean true grants it. The export keeps the archive's entitlements, so an archive
    without it ships without it.
    """
    report.check(
        entitlements.get(AUDIO_INPUT) is True,
        f"{label} may use the microphone",
        f"{AUDIO_INPUT} missing (ENABLE_RESOURCE_ACCESS_AUDIO_INPUT in project.yml, then generate the "
        "Xcode project again)")


def check_app_identifier(report: Report, entitlements: dict, label: str) -> None:
    """Fails entitlements with neither an application identifier nor a Keychain access group.

    The Mac's data protection keychain needs the application identifier that a provisioning
    profile adds (or a Keychain access group). Without it a Release build cannot store its
    credentials: it never falls back to the login keychain (security review S10;
    KeychainCredentialStore).
    """
    report.check(
        any(entitlements.get(key) for key in APP_IDENTIFIER_ENTITLEMENTS),
        f"{label} is signed with an application identifier (data protection keychain)",
        "sign with a provisioning profile (docs/release.md, \"Entitlements\")")


def verify_signed_app(entitlements_path: Path) -> int:
    """The checks of the Mac app as it is distributed; returns the number of failures.

    `entitlements_path` holds the signed entitlements of the app in the exported package (what
    `codesign -d --entitlements - --xml` prints). An app without readable entitlements fails:
    it has no application identifier either.
    """
    report = Report()
    label = "macos: distributed app"
    entitlements = load_plist(entitlements_path)
    if report.check(entitlements is not None, f"{label} entitlements readable"):
        check_app_identifier(report, entitlements, label)
        check_mac_keychain_group(report, entitlements, label)
        check_time_sensitive(report, entitlements, label)
        check_mac_audio_input(report, entitlements, label)
    return report.failures


def check_mac_keychain_group(report: Report, entitlements: dict, label: str) -> None:
    """Fails a Mac app, archived or distributed, that declares no Keychain access group.

    TestFlight build 20261213.904 was signed with the application identifier and an App Store
    profile that allows `<TEAM>.*`, yet its data protection keychain refused every call with
    `errSecMissingEntitlement` (-34018): the app showed "This version can't save your sign-in".
    The Mac app therefore lists its own group in `keychain-access-groups`
    (App/OpenTodo-Mac.entitlements, Release only), which is also its default group. The export
    keeps the archive's entitlements, so the archive check runs this too (audit I-2).
    """
    groups = entitlements.get("keychain-access-groups") or []
    report.check(
        isinstance(groups, list) and any(isinstance(group, str) and group.strip() for group in groups),
        f"{label} declares a Keychain access group (data protection keychain)",
        "the Release entitlements need keychain-access-groups (App/OpenTodo-Mac.entitlements)")


def mac_signature_ships(contents: Path, export_method: str) -> bool:
    """Whether the archived Mac app's signature is the one its users get.

    An App Store Connect export always signs the app again with a distribution profile, so the
    signature of an archive without a profile (automatic signing: development, no profile, no
    application identifier) never ships. It does ship, or is at least meant to be complete,
    when the archive already embeds a profile or when the export method is any other one (or
    unknown): then its entitlements must hold the application identifier themselves.
    """
    return export_method != APP_STORE_CONNECT_METHOD or (contents / PROVISIONING_PROFILE_NAME).is_file()


def check_app_group(report: Report, info: dict, platform: str) -> str:
    """The app's App Group from its Info.plist (`OpenTodoAppGroup`); empty when it has none."""
    group = info.get("OpenTodoAppGroup", "")
    group = group.strip() if isinstance(group, str) else ""
    ok = bool(group) and not group.startswith(".")
    if platform == "ios":
        ok = ok and group.startswith("group.")
    report.check(
        ok, f"{platform}: app has an App Group (OpenTodoAppGroup)",
        "OPENTODO_APP_GROUP in Config/Base.xcconfig needs BUNDLE_ID_PREFIX (and DEVELOPMENT_TEAM on the Mac)")
    return group if ok else ""


def check_extension(
    report: Report,
    container: Path,
    platform: str,
    *,
    name: str,
    label: str,
    kind: str,
    extension_point: str,
    container_label: str,
    bundle_id: str,
    version: str,
    build_number: str,
    app_group: str | None,
    entitlements: Path | None,
    keychain_group: str,
    holds_no_keychain: bool = False,
) -> None:
    """An app extension embedded in `container` (the app's or the Watch app's bundle contents):
    `PlugIns/<name>`, WP-51.

    `bundle_id` is the extension's expected bundle ID. `app_group` is the App Group it must
    share with its container (the Watch complication: the Watch's own, audit G-20); `None` for
    an extension that needs none. `holds_no_keychain` fails any Keychain access group in its
    entitlements, as does `app_group=None`.
    """
    is_mac = platform == "macos"
    extension = container / "PlugIns" / name
    if not report.check(extension.is_dir(), f"{platform}: {name} embedded in the {container_label}"):
        return
    extension_contents = extension / "Contents" if is_mac else extension
    extension_resources = extension_contents / "Resources" if is_mac else extension
    info = load_plist(extension_contents / "Info.plist")
    if report.check(info is not None, f"{platform}: {label} Info.plist readable"):
        if platform == "ios" and container_label == "app":
            check_universal_ios(report, info, label)
        check_export_compliance(report, info, f"{platform}: {label}")
        check_display_name(report, info, f"{platform}: {label}")
        point = (info.get("NSExtension") or {}).get("NSExtensionPointIdentifier")
        report.check(
            point == extension_point,
            f"{platform}: {label} is a {kind}", f"NSExtensionPointIdentifier is {point!r}")
        suffix = bundle_id.rsplit(".", 1)[-1]
        report.check(
            info.get("CFBundleIdentifier") == bundle_id,
            f"{platform}: {label} bundle ID is the {container_label}'s plus .{suffix}")
        report.check(
            info.get("CFBundleShortVersionString") == version,
            f"{platform}: {label} version matches the {container_label}")
        report.check(
            info.get("CFBundleVersion") == build_number,
            f"{platform}: {label} build number is {build_number}",
            f"CFBundleVersion is {info.get('CFBundleVersion')!r}")
        if app_group is not None:
            report.check(
                bool(app_group) and info.get("OpenTodoAppGroup") == app_group,
                f"{platform}: {label} uses the {container_label}'s App Group")
        report.check(
            MICROPHONE_PURPOSE not in info,
            f"{platform}: {label} has no microphone purpose", "only the app records (Ramble)")
    check_privacy_manifest(
        report, extension_resources / "PrivacyInfo.xcprivacy", f"{platform}: {label}",
        uses_defaults=name == WIDGETS_NAME)

    if entitlements is None:
        return
    values = load_plist(entitlements)
    label = f"{platform}: {label}"
    if not report.check(values is not None, f"{label} entitlements readable", str(entitlements)):
        return
    if app_group:
        report.check(
            app_group in (values.get(APP_GROUPS) or []),
            f"{label} entitlements contain the App Group",
            "register the App Group (docs/release.md, \"App Group\")")
    present = [key for key in PUSH_ENTITLEMENTS if key in values]
    report.check(not present, f"{label} has no push entitlement", ", ".join(present))
    report.check(
        TIME_SENSITIVE not in values,
        f"{label} has no Time Sensitive Notifications", "only the app schedules reminders")
    # A Boolean false grants nothing.
    microphone = [key for key in MICROPHONE_ENTITLEMENTS if values.get(key, False) is not False]
    report.check(not microphone, f"{label} has no microphone entitlement", ", ".join(microphone))
    if app_group is None or holds_no_keychain:
        report.check(
            not values.get("keychain-access-groups"),
            f"{label} has no Keychain access group", "it holds no credentials")
    elif keychain_group:
        report.check(
            keychain_group not in (values.get("keychain-access-groups") or []),
            f"{label} cannot read the app's Keychain access group",
            "the extension holds no credentials (docs/architecture.md)")
    if is_mac:
        report.check(
            values.get("com.apple.security.app-sandbox") is True,
            f"{label} is sandboxed", "com.apple.security.app-sandbox missing")
        report.check(
            values.get("com.apple.security.network.client") is not True,
            f"{label} makes no outgoing connections", "com.apple.security.network.client is set")


def verify(
    archive: Path,
    platform: str,
    build_number: str,
    app_entitlements: Path | None = None,
    watch_entitlements: Path | None = None,
    forbidden_text: str = "",
    widgets_entitlements: Path | None = None,
    expected_bundle_id: str = "",
    share_entitlements: Path | None = None,
    complication_entitlements: Path | None = None,
    export_method: str = "",
    push: bool = False,
    for_upload: bool = False,
) -> int:
    """Runs all checks; returns the number of failures.

    `expected_bundle_id` is the app's bundle ID as registered in App Store Connect; empty
    skips that comparison (the placeholder check still runs). `export_method` is the `method`
    of the export options the archive will be exported with; it decides whether the Mac app
    must already hold an application identifier (`mac_signature_ships`). `push` says that the
    iOS archive was made with push on; without it, push must be off everywhere.
    """
    report = Report()
    app = archive / "Products" / "Applications" / APP_NAME
    if not report.check(app.is_dir(), f"{platform}: archive contains {APP_NAME}"):
        return report.failures

    is_mac = platform == "macos"
    contents = app / "Contents" if is_mac else app
    resources = contents / "Resources" if is_mac else app
    info = load_plist(contents / "Info.plist")
    if not report.check(info is not None, f"{platform}: app Info.plist readable"):
        return report.failures

    for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"):
        report.check(info.get(key) == "Dayline", f"{platform}: {key} is Dayline")

    if platform == "ios":
        check_universal_ios(report, info, "app")
    check_no_labs(report, app, platform)
    check_no_test_code(report, app, platform)
    check_no_ramble_placeholder(report, app, platform)
    check_intent_texts(report, app, platform)
    check_local_networking(report, info, platform)
    check_microphone_purpose(report, info, platform)
    push = push and not is_mac
    # An archive is always meant for TestFlight or the App Store.
    check_push_info(report, info, f"{platform}: app", "production" if push else "")

    server = info.get("OpenTodoDefaultServerURL", "")
    report.check(
        isinstance(server, str) and not server.strip(),
        f"{platform}: no default server URL in Info.plist",
        "OpenTodoDefaultServerURL is not empty; Release builds must not embed it (Config/Base.xcconfig)")

    needles = forbidden_needles(forbidden_text)
    if needles:
        hits = files_containing(app, needles)
        report.check(
            not hits, f"{platform}: Debug server host appears nowhere in the app",
            f"found in {len(hits)} file(s)")

    bundle_id = info.get("CFBundleIdentifier", "")
    bundle_id = bundle_id if isinstance(bundle_id, str) else ""
    report.check(
        bool(bundle_id) and not bundle_id.startswith(PLACEHOLDER_PREFIX),
        f"{platform}: bundle ID is not the placeholder",
        "set BUNDLE_ID_PREFIX in Config/Local.xcconfig")
    if expected_bundle_id:
        report.check(
            bundle_id == expected_bundle_id,
            f"{platform}: app bundle ID matches the expected ID",
            "check BUNDLE_ID_PREFIX in this checkout's Config/Local.xcconfig")
    version = info.get("CFBundleShortVersionString", "")
    report.check(bool(version), f"{platform}: version (CFBundleShortVersionString) set")
    # Check the archive itself, including when uploading a previously signed build.
    if for_upload and platform == "ios" and version == "1.1.0":
        report.check(push, "ios: Dayline 1.1.0 uploads require push", "archive and upload with --push")
    report.check(
        info.get("CFBundleVersion") == build_number,
        f"{platform}: build number matches the requested number")
    check_export_compliance(report, info, f"{platform}: app")
    check_privacy_manifest(
        report, resources / "PrivacyInfo.xcprivacy", f"{platform}: app", uses_defaults=True, checks_database_file=True)

    keychain_group = info.get("OpenTodoKeychainAccessGroup", "")
    keychain_group = keychain_group.strip() if isinstance(keychain_group, str) else ""
    app_group = check_app_group(report, info, platform)
    check_entitlements(
        report, app_entitlements, f"{platform}: app", is_mac=is_mac, keychain_group=keychain_group,
        app_group=app_group,
        requires_app_identifier=mac_signature_ships(contents, export_method) if is_mac else None,
        requires_keychain_group=is_mac, requires_time_sensitive=True, push=push, export_method=export_method)
    # The extensions embedded in the app (WP-51): they share the app's App Group and hold no
    # credentials.
    for name, label, kind, point, suffix, extension_entitlements in (
        (WIDGETS_NAME, "widget extension", "WidgetKit extension", WIDGETKIT_EXTENSION_POINT, "widgets",
         widgets_entitlements),
        (SHARE_NAME, "Share extension", "Share extension", SHARE_EXTENSION_POINT, "share", share_entitlements),
    ):
        check_extension(
            report, contents, platform, name=name, label=label, kind=kind, extension_point=point,
            container_label="app", bundle_id=f"{bundle_id}.{suffix}", version=version, build_number=build_number,
            app_group=app_group, entitlements=extension_entitlements, keychain_group=keychain_group)

    if platform == "ios":
        watch = app / "Watch" / WATCH_APP_NAME
        watch_group = f"{app_group}{WATCH_GROUP_SUFFIX}" if app_group else ""
        if report.check(watch.is_dir(), f"ios: {WATCH_APP_NAME} embedded in the app"):
            watch_info = load_plist(watch / "Info.plist")
            if report.check(watch_info is not None, "ios: Watch app Info.plist readable"):
                check_export_compliance(report, watch_info, "ios: Watch app")
                check_display_name(report, watch_info, "ios: Watch app")
                report.check("NSAppTransportSecurity" not in watch_info, "ios: Watch app uses default ATS")
                report.check("NSLocalNetworkUsageDescription" not in watch_info, "ios: Watch app has no local network purpose")
                watch_id = watch_info.get("CFBundleIdentifier", "")
                watch_id = watch_id if isinstance(watch_id, str) else ""
                report.check(
                    watch_id == f"{bundle_id}{WATCH_SUFFIX}",
                    f"ios: Watch bundle ID matches the app's ID plus {WATCH_SUFFIX}")
                if expected_bundle_id:
                    report.check(
                        watch_id == f"{expected_bundle_id}{WATCH_SUFFIX}",
                        "ios: Watch bundle ID matches the expected ID")
                report.check(
                    watch_info.get("WKCompanionAppBundleIdentifier") == bundle_id,
                    "ios: Watch companion bundle ID is the app's")
                report.check(
                    watch_info.get("CFBundleShortVersionString") == version,
                    "ios: Watch version matches the app")
                report.check(
                    watch_info.get("CFBundleVersion") == build_number,
                    "ios: Watch build number matches the requested number")
                # The Watch's own App Group (audit G-20): the Watch app writes what the
                # complications show there. None when the app has no group to derive it from.
                report.check(
                    bool(watch_group) and watch_info.get("OpenTodoAppGroup") == watch_group,
                    "ios: Watch app has the Watch's App Group (OpenTodoAppGroup)",
                    "OPENTODO_WATCH_APP_GROUP in Config/Base.xcconfig: the app's group plus "
                    f"{WATCH_GROUP_SUFFIX}")
                # The complications, Smart Stack card and New Task control (WP-51, audit G-20),
                # embedded in the Watch app. They read the Watch's App Group and hold no
                # credentials.
                check_extension(
                    report, watch, platform, name=COMPLICATION_NAME, label="Watch complication",
                    kind="WidgetKit extension", extension_point=WIDGETKIT_EXTENSION_POINT,
                    container_label="Watch app", bundle_id=f"{watch_id}.widgets", version=version,
                    build_number=build_number, app_group=watch_group, entitlements=complication_entitlements,
                    keychain_group="", holds_no_keychain=True)
            check_privacy_manifest(report, watch / "PrivacyInfo.xcprivacy", "ios: Watch app", uses_defaults=True)
            check_entitlements(
                report, watch_entitlements, "ios: Watch app", is_mac=False, keychain_group="", app_group=watch_group)

    return report.failures


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--archive", type=Path)
    parser.add_argument("--platform", choices=("ios", "macos"))
    parser.add_argument("--build-number")
    parser.add_argument(
        "--signed-app-entitlements", type=Path,
        help="the signed entitlements (plist) of the Mac app as distributed; checks only their "
             "application identifier, Keychain access group, Time Sensitive Notifications and audio "
             "input, without an archive")
    parser.add_argument("--app-entitlements", type=Path, help="the app's signed entitlements (plist)")
    parser.add_argument("--watch-entitlements", type=Path, help="the Watch app's signed entitlements (plist)")
    parser.add_argument(
        "--widgets-entitlements", type=Path, help="the widget extension's signed entitlements (plist)")
    parser.add_argument(
        "--share-entitlements", type=Path, help="the Share extension's signed entitlements (plist)")
    parser.add_argument(
        "--complication-entitlements", type=Path,
        help="the Watch complication's signed entitlements (plist; iOS archives)")
    parser.add_argument(
        "--expect-bundle-id", default="",
        help="the app's bundle ID in App Store Connect; the Watch app must have <id>.watchkitapp")
    parser.add_argument(
        "--export-method", default="",
        help="the method of the export options used for this archive (ExportOptions.plist); the Mac "
             "app needs no application identifier yet when it is app-store-connect and the archive "
             "has no provisioning profile")
    parser.add_argument(
        "--for-upload", action="store_true",
        help="enforce distribution requirements before uploading a signed archive")
    parser.add_argument(
        "--push", action="store_true",
        help="the iOS archive was made with Config/DaylinePush.xcconfig; without this, push must be off")
    parser.add_argument(
        "--signed-ios-app", type=Path,
        help="a signed Dayline.app for iOS with push on, for example from an exported package; checks only its "
             "push setup, without an archive. Needs --app-entitlements, --profile and --push-environment")
    parser.add_argument("--profile", type=Path, help="the app's provisioning profile, decoded (plist)")
    parser.add_argument("--push-environment", choices=PUSH_ENVIRONMENTS)
    args = parser.parse_args(argv)
    if args.expect_bundle_id:
        problem = expected_bundle_id_problem(args.expect_bundle_id)
        if problem:
            parser.error(f"--expect-bundle-id: {problem}")
    if args.signed_ios_app:
        if args.archive or args.platform or args.build_number or args.push or args.signed_app_entitlements:
            parser.error("--signed-ios-app runs alone, without an archive, --push and --signed-app-entitlements")
        if not (args.app_entitlements and args.profile and args.push_environment):
            parser.error("--signed-ios-app needs --app-entitlements, --profile and --push-environment")
        if verify_signed_ios_app(
                args.signed_ios_app, args.app_entitlements, args.profile, args.push_environment, args.expect_bundle_id):
            print("ios: the signed app failed its push checks.", file=sys.stderr)
            return 1
        return 0
    if args.profile or args.push_environment:
        parser.error("--profile and --push-environment belong to --signed-ios-app")
    if args.signed_app_entitlements:
        if args.archive or args.platform or args.build_number:
            parser.error("--signed-app-entitlements runs alone, without --archive, --platform and --build-number")
        if verify_signed_app(args.signed_app_entitlements):
            print("macos: the distributed app failed its check.", file=sys.stderr)
            return 1
        return 0
    if not (args.archive and args.platform and args.build_number):
        parser.error("--archive, --platform and --build-number are required")
    if args.push and args.platform != "ios":
        parser.error("--push is for the iPhone and iPad app: use it with --platform ios")
    failures = verify(
        args.archive,
        args.platform,
        args.build_number,
        app_entitlements=args.app_entitlements,
        watch_entitlements=args.watch_entitlements,
        widgets_entitlements=args.widgets_entitlements,
        share_entitlements=args.share_entitlements,
        complication_entitlements=args.complication_entitlements,
        forbidden_text=os.environ.get(FORBIDDEN_TEXT_ENV, ""),
        expected_bundle_id=args.expect_bundle_id,
        export_method=args.export_method,
        push=args.push,
        for_upload=args.for_upload,
    )
    if failures:
        print(f"{args.platform}: {failures} check(s) failed.", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
