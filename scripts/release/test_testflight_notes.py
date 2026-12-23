#!/usr/bin/env python3
"""Tests for testflight_notes.py with fake keys, fake IDs and a fake App Store Connect.
Nothing goes over the network. The token test signs with the system openssl and a key made
for the test.

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import argparse
import base64
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Optional

sys.path.insert(0, str(Path(__file__).resolve().parent))

import testflight_notes as tn  # noqa: E402

KEY_ID = "FAKEKEY123"
ISSUER = "00000000-1111-2222-3333-444444444444"
APP_ID = "987654321"
BUNDLE = "example.invalid.dayline"
NOTES = """Dayline build 20261211.900 (iPhone, Mac, Apple Watch)

NEW IN THIS BUILD
- Snooze a task.
- Fixed: The app could crash.

PLEASE TEST
1. Snooze a task until tonight.
2. Leave the app often.

KNOWN LIMITS
- No widgets yet.
- No push yet.

Feedback: TestFlight screenshot feedback or https://dayline-todo.app/support
"""


def unb64(text: str) -> bytes:
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


def fake_der(r: int, s: int) -> bytes:
    def integer(value: int) -> bytes:
        data = value.to_bytes(max(1, (value.bit_length() + 8) // 8), "big")  # a leading 0 when the top bit is set
        return b"\x02" + bytes([len(data)]) + data

    body = integer(r) + integer(s)
    return b"\x30" + bytes([len(body)]) + body


class TokenTests(unittest.TestCase):
    def test_claims(self) -> None:
        header, claims = tn.jwt_parts(KEY_ID, ISSUER, 1_000)
        self.assertEqual(header, {"alg": "ES256", "kid": KEY_ID, "typ": "JWT"})
        self.assertEqual(claims, {"iss": ISSUER, "iat": 1_000, "exp": 1_000 + 15 * 60, "aud": "appstoreconnect-v1"})
        with self.assertRaises(tn.NotesError):
            tn.jwt_parts(KEY_ID, ISSUER, 1_000, lifetime=21 * 60)

    def test_der_to_raw(self) -> None:
        r, s = (1 << 255) + 5, 7  # r needs a leading zero byte in DER; s is short
        raw = tn.der_to_raw(fake_der(r, s))
        self.assertEqual(len(raw), 64)
        self.assertEqual(int.from_bytes(raw[:32], "big"), r)
        self.assertEqual(int.from_bytes(raw[32:], "big"), s)
        with self.assertRaises(tn.NotesError):
            tn.der_to_raw(b"not a signature")

    def test_token_with_fake_signer(self) -> None:
        seen: list[bytes] = []

        def sign(path: Path, data: bytes) -> bytes:
            seen.append(data)
            return fake_der(3, 4)

        token = tn.make_token(Path("key.p8"), KEY_ID, ISSUER, 1_000, sign)
        header, claims, signature = token.split(".")
        self.assertEqual(json.loads(unb64(header)), {"alg": "ES256", "kid": KEY_ID, "typ": "JWT"})
        self.assertEqual(json.loads(unb64(claims))["aud"], "appstoreconnect-v1")
        self.assertEqual(seen, [f"{header}.{claims}".encode()])
        self.assertEqual(unb64(signature), (3).to_bytes(32, "big") + (4).to_bytes(32, "big"))
        self.assertNotIn("=", token)

    def test_token_signed_by_openssl_verifies(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            key = Path(folder) / "AuthKey_FAKE.p8"
            public = Path(folder) / "public.pem"
            subprocess.run(["openssl", "genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256",
                            "-out", str(key)], check=True, capture_output=True)
            subprocess.run(["openssl", "pkey", "-in", str(key), "-pubout", "-out", str(public)],
                           check=True, capture_output=True)
            token = tn.make_token(key, KEY_ID, ISSUER, 1_000)
            signing_input, _, signature = token.rpartition(".")
            raw = unb64(signature)
            self.assertEqual(len(raw), 64)
            der = fake_der(int.from_bytes(raw[:32], "big"), int.from_bytes(raw[32:], "big"))
            (Path(folder) / "sig").write_bytes(der)
            verify = subprocess.run(
                ["openssl", "dgst", "-sha256", "-verify", str(public), "-signature", str(Path(folder) / "sig")],
                input=signing_input.encode(), capture_output=True,
            )
            self.assertEqual(verify.returncode, 0, verify.stdout + verify.stderr)


class NotesTests(unittest.TestCase):
    def test_short_notes_are_kept(self) -> None:
        self.assertEqual(tn.trim_notes(NOTES, 4000), (NOTES, 0))

    def test_long_build_keeps_test_steps_and_data_loss_warning(self) -> None:
        changes = "\n".join(f"- Change {i} to the task editor." for i in range(150))
        notes = NOTES.replace("- Fixed: The app could crash.", changes).replace(
            "- No push yet.", "- Signing out deletes unsent edits."
        )
        text, dropped = tn.trim_notes(notes, tn.DEFAULT_MAX_LENGTH)
        self.assertLessEqual(tn.text_length(text), tn.DEFAULT_MAX_LENGTH)
        self.assertGreater(dropped, 0)
        self.assertEqual(text.count(tn.CHANGELOG_POINTER), 1)
        self.assertTrue(text.endswith(tn.CHANGELOG_POINTER + "\n\nPLEASE TEST" + notes.split("PLEASE TEST")[1]))
        self.assertEqual(tn.trim_notes(text, tn.DEFAULT_MAX_LENGTH), (text, 0))

    def test_short_changes_keep_their_text_when_the_pointer_would_cost_more(self) -> None:
        shorter = NOTES.replace("2. Leave the app often.\n", "")
        self.assertEqual(tn.trim_notes(NOTES, tn.text_length(shorter)), (shorter, 1))
        without_tests = shorter.replace("PLEASE TEST\n1. Snooze a task until tonight.\n\n", "")
        self.assertEqual(tn.trim_notes(NOTES, tn.text_length(without_tests)), (without_tests, 2))
        one_limit = without_tests.replace("- No push yet.\n", "")
        self.assertEqual(tn.trim_notes(NOTES, tn.text_length(one_limit)), (one_limit, 3))

    def test_keep_first_change_and_feedback_until_a_hard_cut_is_needed(self) -> None:
        long_change = "- " + "A long line about a change. " * 4
        notes = NOTES.replace("- Fixed: The app could crash.", long_change)
        expected = (
            "Dayline build 20261211.900 (iPhone, Mac, Apple Watch)\n\nNEW IN THIS BUILD\n- Snooze a task.\n"
            + tn.CHANGELOG_POINTER + "\n\nFeedback: TestFlight screenshot feedback or https://dayline-todo.app/support\n"
        )
        self.assertEqual(tn.trim_notes(notes, tn.text_length(expected)), (expected, 5))

        text, _ = tn.trim_notes(NOTES, 40)
        self.assertLessEqual(tn.text_length(text), 40)
        self.assertTrue(text.endswith("…"))

    def test_length_counts_utf16(self) -> None:
        self.assertEqual(tn.text_length("ab"), 2)
        self.assertEqual(tn.text_length("😀"), 2)

    def test_request_bodies(self) -> None:
        self.assertEqual(tn.create_body("b1", "en-US", "Notes"), {
            "data": {
                "type": "betaBuildLocalizations",
                "attributes": {"locale": "en-US", "whatsNew": "Notes"},
                "relationships": {"build": {"data": {"type": "builds", "id": "b1"}}},
            }
        })
        self.assertEqual(tn.update_body("l1", "Notes"), {
            "data": {"type": "betaBuildLocalizations", "id": "l1", "attributes": {"whatsNew": "Notes"}}
        })
        query = tn.builds_query(APP_ID, "20261211.900", "0.1.0")
        self.assertTrue(query.startswith("/v1/builds?"))
        self.assertIn(f"filter[app]={APP_ID}", query)
        self.assertIn("filter[version]=20261211.900", query)
        self.assertIn("filter[preReleaseVersion.version]=0.1.0", query)
        self.assertIn("include=preReleaseVersion", query)


class FakeASC:
    """App Store Connect as far as the script uses it. Records every request."""

    def __init__(self, processing_rounds: int = 1, existing: Optional[dict] = None, state: str = "VALID") -> None:
        self.requests: list[tuple[str, str, Optional[dict]]] = []
        self.authorizations: set[str] = set()
        self.processing_rounds = processing_rounds
        self.existing = existing or {}  # build id -> localization
        self.state = state

    def __call__(self, method: str, url: str, headers: dict, data: Optional[bytes]) -> tuple[int, bytes]:
        self.authorizations.add(headers["Authorization"])
        path = url.removeprefix(tn.API)
        body = json.loads(data) if data else None
        self.requests.append((method, path, body))
        if path.startswith("/v1/apps?"):
            return 200, json.dumps({"data": [{"id": APP_ID, "attributes": {"bundleId": BUNDLE}}]}).encode()
        if path.startswith("/v1/builds?"):
            state = "PROCESSING" if self.processing_rounds > 0 else self.state
            self.processing_rounds -= 1
            return 200, json.dumps({
                "data": [
                    {"id": "build-ios", "attributes": {"version": "20261211.900", "processingState": state},
                     "relationships": {"preReleaseVersion": {"data": {"type": "preReleaseVersions", "id": "pre-ios"}}}},
                    {"id": "build-mac", "attributes": {"version": "20261211.900", "processingState": "VALID"},
                     "relationships": {"preReleaseVersion": {"data": {"type": "preReleaseVersions", "id": "pre-mac"}}}},
                ],
                "included": [
                    {"type": "preReleaseVersions", "id": "pre-ios", "attributes": {"platform": "IOS"}},
                    {"type": "preReleaseVersions", "id": "pre-mac", "attributes": {"platform": "MAC_OS"}},
                ],
            }).encode()
        if path.startswith("/v1/builds/") and "/betaBuildLocalizations" in path:
            build = path.split("/")[3]
            found = self.existing.get(build)
            return 200, json.dumps({"data": [found] if found else []}).encode()
        if method == "PATCH" and path.startswith("/v1/betaBuildLocalizations/"):
            return 200, json.dumps(body).encode()
        if method == "POST" and path == "/v1/betaBuildLocalizations":
            return 201, json.dumps(body).encode()
        return 404, json.dumps({"errors": [{"code": "NOT_FOUND", "detail": f"{APP_ID} secret detail"}]}).encode()


class RunTests(unittest.TestCase):
    def setUp(self) -> None:
        self.folder = tempfile.TemporaryDirectory()
        folder = Path(self.folder.name)
        self.notes = folder / "WhatToTest.en-US.txt"
        self.notes.write_text(NOTES, encoding="utf-8")
        self.key = folder / "AuthKey_FAKE.p8"
        self.key.write_text("fake key", encoding="utf-8")
        os.chmod(self.key, 0o600)
        self.environ = {
            "OPENTODO_ASC_KEY_PATH": str(self.key),
            "OPENTODO_ASC_KEY_ID": KEY_ID,
            "OPENTODO_ASC_ISSUER_ID": ISSUER,
            "OPENTODO_EXPECT_BUNDLE_ID": BUNDLE,
        }
        self.output: list[str] = []

    def tearDown(self) -> None:
        self.folder.cleanup()

    def args(self, *extra: str) -> argparse.Namespace:
        return tn.parse_args(["--build", "20261211.900", "--file", str(self.notes), *extra])

    def run_script(self, asc: FakeASC, *extra: str, environ: Optional[dict] = None) -> int:
        return tn.run(self.args(*extra), self.environ if environ is None else environ, asc,
                      sign=lambda path, data: fake_der(1, 2), sleep=lambda seconds: None, out=self.output.append)

    def assert_no_secrets(self) -> None:
        printed = "\n".join(self.output)
        for secret in (KEY_ID, ISSUER, APP_ID, BUNDLE, str(self.key), "Bearer", "eyJ"):
            self.assertNotIn(secret, printed)

    def test_dry_run_sends_nothing(self) -> None:
        asc = FakeASC()
        self.assertEqual(self.run_script(asc), 0)
        self.assertEqual(asc.requests, [])
        printed = "\n".join(self.output)
        self.assertIn("Dry run", printed)
        self.assertIn('"whatsNew": "Dayline build 20261211.900', printed)
        self.assertIn("Key: a token can be made.", printed)
        self.assert_no_secrets()

    def test_dry_run_without_a_key(self) -> None:
        self.assertEqual(self.run_script(FakeASC(), environ={}), 0)
        self.assertIn("Key: not set (see --help); needed for --upload.", self.output)

    def test_upload_creates_and_updates(self) -> None:
        asc = FakeASC(processing_rounds=1, existing={
            "build-mac": {"id": "loc-mac", "attributes": {"locale": "en-US", "whatsNew": "Old notes"}},
        })
        self.assertEqual(self.run_script(asc, "--upload", "--version", "0.1.0"), 0)
        methods = [(method, path.split("?")[0]) for method, path, _ in asc.requests]
        self.assertEqual(methods[0], ("GET", "/v1/apps"))
        self.assertEqual(methods.count(("GET", "/v1/builds")), 2, "waited once for processing")
        post = next(body for method, path, body in asc.requests if method == "POST")
        self.assertEqual(post, tn.create_body("build-ios", "en-US", NOTES.rstrip("\n")))
        patch = next((path, body) for method, path, body in asc.requests if method == "PATCH")
        self.assertEqual(patch, ("/v1/betaBuildLocalizations/loc-mac", tn.update_body("loc-mac", NOTES.rstrip("\n"))))
        self.assertIn("Build 20261211.900, iPhone (with the Watch app): What to Test (en-US) created.", self.output)
        self.assertIn("Build 20261211.900, Mac: What to Test (en-US) updated.", self.output)
        self.assertEqual(len(asc.authorizations), 1, "one token for the whole run")
        self.assert_no_secrets()

    def test_upload_with_app_id_and_unchanged_notes(self) -> None:
        same = {"attributes": {"locale": "en-US", "whatsNew": NOTES.rstrip("\n")}}
        asc = FakeASC(processing_rounds=0, existing={"build-ios": {"id": "a", **same}, "build-mac": {"id": "b", **same}})
        self.assertEqual(self.run_script(asc, "--upload", "--app-id", APP_ID), 0)
        self.assertFalse(any(path.startswith("/v1/apps") for _, path, _ in asc.requests))
        self.assertFalse(any(method in ("PATCH", "POST") for method, _, _ in asc.requests))
        self.assert_no_secrets()

    def test_failed_processing_and_timeout(self) -> None:
        with self.assertRaisesRegex(tn.NotesError, "failed processing"):
            self.run_script(FakeASC(processing_rounds=0, state="INVALID"), "--upload")
        with self.assertRaisesRegex(tn.NotesError, "not ready after 0 minutes"):
            self.run_script(FakeASC(processing_rounds=99), "--upload", "--wait-minutes", "0")

    def test_api_errors_carry_no_ids(self) -> None:
        client = tn.Client(lambda: "token", FakeASC())
        with self.assertRaises(tn.APIError) as raised:
            client.request("DELETE", f"/v1/apps/{APP_ID}", what="/v1/apps/{id}")
        self.assertEqual(str(raised.exception), "DELETE /v1/apps/{id} answered 404 (NOT_FOUND).")

    def test_token_is_renewed(self) -> None:
        now = [0.0]
        made: list[int] = []

        def token() -> str:
            made.append(1)
            return f"t{len(made)}"

        asc = FakeASC()
        client = tn.Client(token, asc, clock=lambda: now[0])
        client.request("GET", "/v1/apps?x")
        now[0] = 11 * 60
        client.request("GET", "/v1/apps?x")
        self.assertEqual(asc.authorizations, {"Bearer t1", "Bearer t2"})

    def test_key_checks(self) -> None:
        partial = {"OPENTODO_ASC_KEY_ID": KEY_ID}
        with self.assertRaisesRegex(tn.NotesError, "all three"):
            self.run_script(FakeASC(), environ=partial)
        inside = dict(self.environ, OPENTODO_ASC_KEY_PATH=str(Path(tn.__file__)))
        with self.assertRaisesRegex(tn.NotesError, "outside the repository"):
            self.run_script(FakeASC(), environ=inside)
        issuer_file = Path(self.folder.name) / "issuer_id"
        issuer_file.write_text(f" {ISSUER}\n", encoding="utf-8")
        by_file = {k: v for k, v in self.environ.items() if k != "OPENTODO_ASC_ISSUER_ID"}
        by_file["OPENTODO_ASC_ISSUER_ID_FILE"] = str(issuer_file)
        args = self.args()
        keys = tn.credentials(args, by_file, self.output.append)
        self.assertEqual(keys.issuer_id, ISSUER)
        with self.assertRaisesRegex(tn.NotesError, "not both"):
            tn.credentials(args, dict(by_file, OPENTODO_ASC_ISSUER_ID=ISSUER), self.output.append)
        os.chmod(self.key, 0o644)
        tn.credentials(args, self.environ, self.output.append)
        self.assertIn("the key file can be read by others; chmod 600 it.", self.output)

    def test_bad_input(self) -> None:
        with self.assertRaisesRegex(tn.NotesError, "build number"):
            tn.run(tn.parse_args(["--build", "1;x", "--file", str(self.notes)]), {}, FakeASC(), out=self.output.append)
        with self.assertRaisesRegex(tn.NotesError, "platforms"):
            self.run_script(FakeASC(), "--platforms", "WATCH_OS")
        with self.assertRaisesRegex(tn.NotesError, "needs the App Store Connect key"):
            self.run_script(FakeASC(), "--upload", environ={})
        self.notes.write_text("  \n", encoding="utf-8")
        with self.assertRaisesRegex(tn.NotesError, "empty"):
            self.run_script(FakeASC())


if __name__ == "__main__":
    unittest.main()
