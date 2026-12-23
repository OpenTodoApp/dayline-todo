"""Verify the bundled database framework separately from the app's privacy manifest."""

import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from check_sqlcipher import check_bundle, check_manifest
from sqlcipher_fixture import embed


class SQLCipherTests(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.app = Path(temp.name) / "Dayline.app"
        embed(self.app, mac=False)
        self.library = self.app / "Frameworks/SQLCipher.framework/SQLCipher"
        self.manifest = self.library.with_name("PrivacyInfo.xcprivacy")

    def test_collection_or_tracking_requires_review(self) -> None:
        original = plistlib.loads(self.manifest.read_bytes())
        for key, value in (("NSPrivacyTracking", True), ("NSPrivacyTrackingDomains", ["example.org"]),
                           ("NSPrivacyCollectedDataTypes", [{}])):
            with self.subTest(key=key):
                self.manifest.write_bytes(plistlib.dumps({**original, key: value}))
                with self.assertRaisesRegex(ValueError, "tracking or data collection"):
                    check_manifest(self.manifest)

    def test_missing_reason_requires_review(self) -> None:
        for index, api in enumerate(("DiskSpace", "FileTimestamp")):
            with self.subTest(api=api):
                embed(self.app, mac=False)
                data = plistlib.loads(self.manifest.read_bytes())
                data["NSPrivacyAccessedAPITypes"][index]["NSPrivacyAccessedAPITypeReasons"].pop()
                self.manifest.write_bytes(plistlib.dumps(data))
                with self.assertRaisesRegex(ValueError, api):
                    check_manifest(self.manifest)

    def test_a_missing_architecture_is_fatal(self) -> None:
        with patch("check_sqlcipher.subprocess.check_output", return_value="arm64"), patch(
                "check_sqlcipher.subprocess.run", side_effect=subprocess.CalledProcessError(1, "lipo")) as verify:
            with self.assertRaises(subprocess.CalledProcessError):
                check_bundle(self.app, "ios")
            verify.assert_called_once_with(["lipo", self.library, "-verify_arch", "arm64"], check=True)

    def test_only_a_runpath_load_command_counts(self) -> None:
        output = "cmd LC_RPATH\npath @loader_path\ncmd LC_LOAD_DYLIB\npath @executable_path/Frameworks\n"
        with patch("check_sqlcipher.subprocess.check_output", side_effect=["arm64", output]), patch(
                "check_sqlcipher.subprocess.run"):
            with self.assertRaisesRegex(ValueError, "lacks the iOS runpath"):
                check_bundle(self.app, "ios")
