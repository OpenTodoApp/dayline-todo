#!/usr/bin/env python3
"""Sets a TestFlight build's "What to Test" from a tester notes file, through the App Store
Connect API. Standard library only, plus the system `openssl` to sign the token.
Tests: scripts/release/test_testflight_notes.py (fake keys and a fake API, also on Linux).

  testflight_notes.py --build N [--file TestFlight/WhatToTest.en-US.txt] [--upload]

Without --upload (the default) it is a dry run: it reads and, if needed, shortens the notes,
checks that a token can be made when a key is configured, and prints the requests it would
send, with placeholders for the IDs and without the token. Nothing goes over the network.
With --upload it:
  1. finds the app: --app-id or OPENTODO_ASC_APP_ID (the Apple ID of the App Store Connect
     record), else by bundle ID: --bundle-id or OPENTODO_EXPECT_BUNDLE_ID, the variable
     archive.sh uses (GET /v1/apps?filter[bundleId]=…);
  2. waits until a build with that build number exists for each platform asked for (IOS and
     MAC_OS by default) and has left processing (GET /v1/builds?filter[app]=…&filter[version]=N
     &include=preReleaseVersion; a build's `processingState` is PROCESSING, FAILED, INVALID
     or VALID);
  3. for each build, reads its localizations (GET /v1/builds/{id}/betaBuildLocalizations) and
     updates the one for the locale (PATCH /v1/betaBuildLocalizations/{id}, attribute
     `whatsNew`) or creates it (POST /v1/betaBuildLocalizations, attributes `locale` and
     `whatsNew`, relationship `build`).

The key comes from the variables archive.sh uses (docs/release.md, "Signing in with an App
Store Connect API key instead"), or the matching arguments: OPENTODO_ASC_KEY_PATH (--key-path),
OPENTODO_ASC_KEY_ID (--key-id), OPENTODO_ASC_ISSUER_ID (--issuer-id) or
OPENTODO_ASC_ISSUER_ID_FILE (--issuer-id-file). The key file must be outside the repository.
None of these values, the token, the app's IDs or a server address is ever printed; output
names only the build number, the platforms, the locale and the length of the notes.

Apple's documentation, checked 2026-12-10:
  - Token: "Generating Tokens for API Requests": header alg ES256, kid (key ID), typ JWT;
    payload iss (issuer ID), iat, exp (at most 20 minutes ahead), aud "appstoreconnect-v1".
    https://developer.apple.com/documentation/appstoreconnectapi/generating-tokens-for-api-requests
  - POST /v1/betaBuildLocalizations (BetaBuildLocalizationCreateRequest: data.type
    "betaBuildLocalizations", data.attributes.locale and .whatsNew, data.relationships.build):
    https://developer.apple.com/documentation/appstoreconnectapi/post-v1-betabuildlocalizations
  - PATCH /v1/betaBuildLocalizations/{id} (BetaBuildLocalizationUpdateRequest: data.type,
    data.id, data.attributes.whatsNew):
    https://developer.apple.com/documentation/appstoreconnectapi/patch-v1-betabuildlocalizations-_id_
  - GET /v1/builds/{id}/betaBuildLocalizations:
    https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds-_id_-betabuildlocalizations
  - GET /v1/builds (filter[app], filter[version], filter[preReleaseVersion.version], include
    preReleaseVersion; Build.Attributes version, processingState; PrereleaseVersion.Attributes
    platform: IOS, MAC_OS, …):
    https://developer.apple.com/documentation/appstoreconnectapi/get-v1-builds
  - GET /v1/apps (filter[bundleId]):
    https://developer.apple.com/documentation/appstoreconnectapi/get-v1-apps
  - BetaBuildLocalization.Attributes: `locale` (en-US, de-DE, …) and `whatsNew`, "a field that
    describes changes and additions to a build and indicates features you would like your users
    to test". The reference gives no maximum length. --max-length defaults to 4000 characters,
    the limit App Store Connect uses for its other release-note fields; notes of about 2,800
    characters were pasted into "What to Test" by hand without trouble. Longer notes are
    shortened by pointing to the changelog first, then reducing the test list. Keep the
    known limits, including warnings about losing unsent work, for as long as they fit.
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Optional

API = "https://api.appstoreconnect.apple.com"
AUDIENCE = "appstoreconnect-v1"
TOKEN_LIFETIME = 15 * 60  # seconds; Apple accepts at most 20 minutes
TOKEN_RENEW_AFTER = 10 * 60
DEFAULT_NOTES = Path("TestFlight/WhatToTest.en-US.txt")
DEFAULT_LOCALE = "en-US"
DEFAULT_MAX_LENGTH = 4000
PLATFORMS = ("IOS", "MAC_OS")
PLATFORM_NAMES = {"IOS": "iPhone (with the Watch app)", "MAC_OS": "Mac", "TV_OS": "Apple TV", "VISION_OS": "Vision"}
BUILD_PATTERN = re.compile(r"^[0-9]+(\.[0-9]+){0,2}$")
CHANGELOG_POINTER = "- More in the changelog: https://dayline-todo.app/changelog"
REPO_ROOT = Path(__file__).resolve().parents[2]


class NotesError(Exception):
    """A problem to fix; printed without a traceback, and without any secret value."""


# --- The token ----------------------------------------------------------------------------------


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode("ascii")


def jwt_parts(key_id: str, issuer_id: str, now: int, lifetime: int = TOKEN_LIFETIME) -> tuple[dict, dict]:
    """The header and the claims of an App Store Connect token for a team key."""
    if not 0 < lifetime <= 20 * 60:
        raise NotesError("A token may live at most 20 minutes.")
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    claims = {"iss": issuer_id, "iat": now, "exp": now + lifetime, "aud": AUDIENCE}
    return header, claims


def der_to_raw(signature: bytes, size: int = 32) -> bytes:
    """An ECDSA signature as openssl writes it (DER: SEQUENCE of INTEGER r and s) in the form a
    JWT carries (r and s, 32 bytes each, big-endian)."""

    def length(data: bytes, at: int) -> tuple[int, int]:
        first = data[at]
        if first < 0x80:
            return first, at + 1
        count = first & 0x7F
        return int.from_bytes(data[at + 1 : at + 1 + count], "big"), at + 1 + count

    try:
        if signature[0] != 0x30:
            raise ValueError
        _, at = length(signature, 1)
        values = []
        for _ in range(2):
            if signature[at] != 0x02:
                raise ValueError
            count, at = length(signature, at + 1)
            value = int.from_bytes(signature[at : at + count], "big")
            at += count
            values.append(value.to_bytes(size, "big"))
    except (IndexError, ValueError, OverflowError) as error:
        raise NotesError("openssl did not return an ECDSA signature; is the key a P-256 key?") from error
    return b"".join(values)


def openssl_sign(key_path: Path, data: bytes) -> bytes:
    """Signs data with ES256 (SHA-256, P-256) through the system openssl; returns DER."""
    try:
        result = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", str(key_path)],
            input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False,
        )
    except FileNotFoundError as error:
        raise NotesError("openssl was not found.") from error
    if result.returncode != 0 or not result.stdout:
        raise NotesError("openssl could not sign with the key (is it the .p8 file from App Store Connect?).")
    return result.stdout


def make_token(
    key_path: Path, key_id: str, issuer_id: str, now: int,
    sign: Callable[[Path, bytes], bytes] = openssl_sign,
) -> str:
    header, claims = jwt_parts(key_id, issuer_id, now)
    signing_input = b64url(json.dumps(header, separators=(",", ":")).encode()) + "." + b64url(
        json.dumps(claims, separators=(",", ":")).encode()
    )
    signature = der_to_raw(sign(key_path, signing_input.encode("ascii")))
    return signing_input + "." + b64url(signature)


@dataclass
class Credentials:
    key_path: Path
    key_id: str
    issuer_id: str


def inside(path: Path, folder: Path) -> bool:
    try:
        path.resolve().relative_to(folder.resolve())
        return True
    except ValueError:
        return False


def credentials(args: argparse.Namespace, environ: dict, warn: Callable[[str], None]) -> Optional[Credentials]:
    """The key from the arguments or the environment; None when nothing is set. Never puts a
    value into a message."""
    key_path = args.key_path or environ.get("OPENTODO_ASC_KEY_PATH", "")
    key_id = args.key_id or environ.get("OPENTODO_ASC_KEY_ID", "")
    issuer_id = args.issuer_id or environ.get("OPENTODO_ASC_ISSUER_ID", "")
    issuer_file = args.issuer_id_file or environ.get("OPENTODO_ASC_ISSUER_ID_FILE", "")
    if issuer_file:
        if issuer_id:
            raise NotesError("Set the issuer ID or the issuer ID file, not both.")
        path = Path(issuer_file).expanduser()
        if not path.is_file():
            raise NotesError("The issuer ID file is not a file.")
        if inside(path, REPO_ROOT):
            raise NotesError("Keep the issuer ID file outside the repository.")
        issuer_id = "".join(path.read_text(encoding="utf-8").split())
        if not issuer_id:
            raise NotesError("The issuer ID file is empty.")
    if not (key_path or key_id or issuer_id):
        return None
    if not (key_path and key_id and issuer_id):
        raise NotesError(
            "Set all three of OPENTODO_ASC_KEY_PATH, OPENTODO_ASC_KEY_ID and OPENTODO_ASC_ISSUER_ID "
            "(or OPENTODO_ASC_ISSUER_ID_FILE), or the matching arguments."
        )
    path = Path(key_path).expanduser()
    if not path.is_file():
        raise NotesError("The key path is not a file.")
    if inside(path, REPO_ROOT):
        raise NotesError("Keep the key file outside the repository.")
    if os.name == "posix" and path.stat().st_mode & 0o077:
        warn("the key file can be read by others; chmod 600 it.")
    return Credentials(path, key_id, issuer_id)


# --- The notes ----------------------------------------------------------------------------------


def text_length(text: str) -> int:
    """Characters as App Store Connect most likely counts them (UTF-16 code units: an emoji
    counts twice), which is never less than Python's count."""
    return len(text.encode("utf-16-le")) // 2


def _blocks(text: str) -> list[list[str]]:
    blocks: list[list[str]] = [[]]
    for line in text.strip("\n").split("\n"):
        if line.strip():
            blocks[-1].append(line)
        elif blocks[-1]:
            blocks.append([])
    return [block for block in blocks if block]


def _join(blocks: list[list[str]]) -> str:
    return "\n\n".join("\n".join(block) for block in blocks) + "\n"


def trim_notes(text: str, limit: int) -> tuple[str, int]:
    """Shorten the changes first, then test steps, then warnings. Count omitted lines.
    Preserve the title and feedback unless a hard cut is the only way to fit."""
    if text_length(text) <= limit:
        return text, 0
    blocks = _blocks(text)
    dropped = 0

    def find(prefix: str) -> Optional[list[str]]:
        return next((block for block in blocks if block[0].strip().startswith(prefix)), None)

    for heading in ("NEW IN THIS", "PLEASE TEST", "KNOWN LIMITS"):
        block = find(heading)
        if block is None:
            continue
        pointer = heading == "NEW IN THIS"
        # A link can cost more than the short changes it would replace.
        if (pointer and CHANGELOG_POINTER not in block
                and text_length("\n".join(block[2:])) <= text_length(CHANGELOG_POINTER)):
            continue
        while text_length(_join(blocks)) > limit and len(block) > (2 if pointer else 1):
            index = len(block) - 1
            if pointer and block[index] == CHANGELOG_POINTER:
                index -= 1
            if index < (2 if pointer else 1):
                break
            del block[index]
            dropped += 1
            if pointer and CHANGELOG_POINTER not in block:
                block.append(CHANGELOG_POINTER)
        if not pointer and len(block) == 1:
            blocks.remove(block)
        if text_length(_join(blocks)) <= limit:
            return _join(blocks), dropped
    result = _join(blocks)
    while text_length(result) > limit - 1:
        result = result[:-1]
    return result.rstrip() + "…", dropped + 1


# --- Requests -----------------------------------------------------------------------------------


def create_body(build_id: str, locale: str, text: str) -> dict:
    return {
        "data": {
            "type": "betaBuildLocalizations",
            "attributes": {"locale": locale, "whatsNew": text},
            "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
        }
    }


def update_body(localization_id: str, text: str) -> dict:
    return {"data": {"type": "betaBuildLocalizations", "id": localization_id, "attributes": {"whatsNew": text}}}


def builds_query(app_id: str, build: str, version: Optional[str]) -> str:
    query = {
        "filter[app]": app_id,
        "filter[version]": build,
        "include": "preReleaseVersion",
        "fields[builds]": "version,processingState,preReleaseVersion",
        "fields[preReleaseVersions]": "platform,version",
        "limit": "20",
    }
    if version:
        query["filter[preReleaseVersion.version]"] = version
    return "/v1/builds?" + urllib.parse.urlencode(query, safe="[],")


class APIError(NotesError):
    pass


Transport = Callable[[str, str, dict, Optional[bytes]], tuple[int, bytes]]


def urllib_transport(method: str, url: str, headers: dict, data: Optional[bytes]) -> tuple[int, bytes]:
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        return error.code, error.read()
    except urllib.error.URLError as error:
        raise APIError(f"App Store Connect could not be reached ({type(error.reason).__name__}).") from None


class Client:
    """App Store Connect over HTTPS, with a token renewed before it expires. Error messages
    carry the method, the path without IDs, the status and Apple's error codes only."""

    def __init__(self, token: Callable[[], str], transport: Transport = urllib_transport,
                 clock: Callable[[], float] = time.time) -> None:
        self._make_token = token
        self._transport = transport
        self._clock = clock
        self._token: Optional[str] = None
        self._made = 0.0

    def _bearer(self) -> str:
        if self._token is None or self._clock() - self._made > TOKEN_RENEW_AFTER:
            self._token = self._make_token()
            self._made = self._clock()
        return self._token

    def request(self, method: str, path: str, body: Optional[dict] = None, what: str = "") -> dict:
        headers = {"Authorization": f"Bearer {self._bearer()}", "Accept": "application/json"}
        data = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(body).encode("utf-8")
        status, payload = self._transport(method, API + path, headers, data)
        if not 200 <= status < 300:
            codes = []
            try:
                codes = [error.get("code", "") for error in json.loads(payload or b"{}").get("errors", [])]
            except (ValueError, AttributeError):
                pass
            detail = f" ({', '.join(code for code in codes if code)})" if any(codes) else ""
            raise APIError(f"{method} {what or path.split('?')[0]} answered {status}{detail}.")
        return json.loads(payload) if payload else {}


def find_app_id(client: Client, bundle_id: str) -> str:
    query = urllib.parse.urlencode({"filter[bundleId]": bundle_id, "fields[apps]": "bundleId", "limit": "5"}, safe="[]")
    apps = client.request("GET", f"/v1/apps?{query}", what="/v1/apps").get("data", [])
    matches = [app["id"] for app in apps if app.get("attributes", {}).get("bundleId") == bundle_id]
    if len(matches) != 1:
        raise NotesError(f"Found {len(matches)} apps with the bundle ID; set the app's Apple ID instead.")
    return matches[0]


@dataclass
class Build:
    id: str
    platform: str
    state: str


def find_builds(client: Client, app_id: str, build: str, version: Optional[str]) -> list[Build]:
    answer = client.request("GET", builds_query(app_id, build, version), what="/v1/builds")
    platforms = {
        item["id"]: item.get("attributes", {}).get("platform", "")
        for item in answer.get("included", [])
        if item.get("type") == "preReleaseVersions"
    }
    builds = []
    for item in answer.get("data", []):
        if item.get("attributes", {}).get("version") != build:
            continue
        related = (item.get("relationships", {}).get("preReleaseVersion", {}).get("data") or {}).get("id")
        builds.append(Build(item["id"], platforms.get(related, ""), item.get("attributes", {}).get("processingState", "")))
    return builds


def wait_for_builds(
    client: Client, app_id: str, build: str, version: Optional[str], platforms: list[str],
    timeout: float, interval: float, log: Callable[[str], None],
    sleep: Callable[[float], None] = time.sleep, clock: Callable[[], float] = time.monotonic,
) -> list[Build]:
    """The builds of each platform once none of them is processing any more."""
    deadline = clock() + timeout
    while True:
        builds = [b for b in find_builds(client, app_id, build, version) if b.platform in platforms]
        found = {b.platform for b in builds}
        missing = [p for p in platforms if p not in found]
        processing = [b for b in builds if b.state == "PROCESSING"]
        if not missing and not processing:
            broken = [b for b in builds if b.state in ("FAILED", "INVALID")]
            if broken:
                names = ", ".join(PLATFORM_NAMES.get(b.platform, b.platform) for b in broken)
                raise NotesError(f"Build {build} failed processing in App Store Connect: {names}.")
            return builds
        if clock() >= deadline:
            waiting = [PLATFORM_NAMES.get(p, p) for p in missing] + [
                PLATFORM_NAMES.get(b.platform, b.platform) + " (processing)" for b in processing
            ]
            raise NotesError(f"Build {build} is not ready after {int(timeout // 60)} minutes: {', '.join(waiting)}.")
        log(f"Build {build}: waiting for " + ", ".join(
            [PLATFORM_NAMES.get(p, p) for p in missing] + [PLATFORM_NAMES.get(b.platform, b.platform) for b in processing]
        ) + ".")
        sleep(interval)


def set_whats_new(client: Client, build: Build, locale: str, text: str) -> str:
    """Creates or updates the build's localization; returns created, updated or unchanged."""
    path = f"/v1/builds/{build.id}/betaBuildLocalizations?fields[betaBuildLocalizations]=locale,whatsNew&limit=50"
    existing = client.request("GET", path, what="/v1/builds/{id}/betaBuildLocalizations").get("data", [])
    for localization in existing:
        attributes = localization.get("attributes", {})
        if attributes.get("locale") == locale:
            if attributes.get("whatsNew") == text:
                return "unchanged"
            client.request("PATCH", f"/v1/betaBuildLocalizations/{localization['id']}",
                           update_body(localization["id"], text), what="/v1/betaBuildLocalizations/{id}")
            return "updated"
    client.request("POST", "/v1/betaBuildLocalizations", create_body(build.id, locale, text))
    return "created"


# --- Command ------------------------------------------------------------------------------------


def parse_args(argv: Optional[list[str]]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--build", required=True, help="the build number (CFBundleVersion), e.g. 20261210.1515")
    parser.add_argument("--file", default=str(DEFAULT_NOTES), help=f"the tester notes (default {DEFAULT_NOTES})")
    parser.add_argument("--locale", default=DEFAULT_LOCALE)
    parser.add_argument("--version", help="only builds of this version (MARKETING_VERSION), e.g. 0.1.0")
    parser.add_argument("--platforms", default=",".join(PLATFORMS),
                        help="platforms that must have the build: IOS, MAC_OS (default both)")
    parser.add_argument("--max-length", type=int, default=DEFAULT_MAX_LENGTH)
    parser.add_argument("--upload", action="store_true", help="send the requests (default: a dry run)")
    parser.add_argument("--wait-minutes", type=float, default=45, help="how long to wait for processing")
    parser.add_argument("--app-id", help="the app's Apple ID (or OPENTODO_ASC_APP_ID)")
    parser.add_argument("--bundle-id", help="to find the app (or OPENTODO_EXPECT_BUNDLE_ID)")
    parser.add_argument("--key-path", help="(or OPENTODO_ASC_KEY_PATH)")
    parser.add_argument("--key-id", help="(or OPENTODO_ASC_KEY_ID)")
    parser.add_argument("--issuer-id", help="(or OPENTODO_ASC_ISSUER_ID)")
    parser.add_argument("--issuer-id-file", help="(or OPENTODO_ASC_ISSUER_ID_FILE)")
    return parser.parse_args(argv)


def run(
    args: argparse.Namespace,
    environ: dict,
    transport: Transport = urllib_transport,
    sign: Callable[[Path, bytes], bytes] = openssl_sign,
    sleep: Callable[[float], None] = time.sleep,
    out: Callable[[str], None] = print,
) -> int:
    if not BUILD_PATTERN.match(args.build):
        raise NotesError("The build number must look like 20261210.1515 or 42.")
    platforms = [p.strip().upper() for p in args.platforms.split(",") if p.strip()]
    if not platforms or any(p not in PLATFORM_NAMES for p in platforms):
        raise NotesError("--platforms takes IOS and MAC_OS.")
    path = Path(args.file)
    if not path.is_file():
        raise NotesError(f"No tester notes at {path}.")
    original = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    if not original.strip():
        raise NotesError(f"{path} is empty.")
    text, dropped = trim_notes(original, args.max_length)
    text = text.rstrip("\n")
    out(f"Notes: {path}, {text_length(text)} characters" + (f", {dropped} line(s) left out to fit {args.max_length}." if dropped else "."))

    keys = credentials(args, environ, lambda message: out(f"warning: {message}"))
    app_id = args.app_id or environ.get("OPENTODO_ASC_APP_ID", "")
    bundle_id = args.bundle_id or environ.get("OPENTODO_EXPECT_BUNDLE_ID", "")

    def token() -> str:
        assert keys is not None
        return make_token(keys.key_path, keys.key_id, keys.issuer_id, int(time.time()), sign)

    if not args.upload:
        out("Dry run: nothing is sent. With --upload these requests go to App Store Connect:")
        if not app_id:
            out("  GET /v1/apps?filter[bundleId]=<bundle ID>")
        out(f"  GET /v1/builds?filter[app]=<app>&filter[version]={args.build}&include=preReleaseVersion"
            f"  (until {', '.join(PLATFORM_NAMES[p] for p in platforms)} left processing)")
        out("  for each build: GET /v1/builds/<build>/betaBuildLocalizations, then")
        out(f"  PATCH /v1/betaBuildLocalizations/<localization> or POST /v1/betaBuildLocalizations ({args.locale}):")
        out(json.dumps(create_body("<build>", args.locale, text), indent=2, ensure_ascii=False))
        if keys is None:
            out("Key: not set (see --help); needed for --upload.")
        else:
            token()
            out("Key: a token can be made.")
        if not (app_id or bundle_id):
            out("App: not set (OPENTODO_ASC_APP_ID or OPENTODO_EXPECT_BUNDLE_ID); needed for --upload.")
        return 0

    if keys is None:
        raise NotesError("--upload needs the App Store Connect key (see --help).")
    if not (app_id or bundle_id):
        raise NotesError("--upload needs OPENTODO_ASC_APP_ID or OPENTODO_EXPECT_BUNDLE_ID (or --app-id, --bundle-id).")
    client = Client(token, transport)
    app_id = app_id or find_app_id(client, bundle_id)
    builds = wait_for_builds(client, app_id, args.build, args.version, platforms,
                             args.wait_minutes * 60, 30, out, sleep)
    for build in builds:
        result = set_whats_new(client, build, args.locale, text)
        out(f"Build {args.build}, {PLATFORM_NAMES.get(build.platform, build.platform)}: What to Test ({args.locale}) {result}.")
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    try:
        return run(args, dict(os.environ))
    except NotesError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
