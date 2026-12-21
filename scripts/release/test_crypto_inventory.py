#!/usr/bin/env python3
"""Tests that the export-compliance record still matches the sources (issue #356).

docs/release.md, "Export compliance", lists every use of cryptography in what ships and gives
the reason why `ITSAppUsesNonExemptEncryption` is `NO`. These tests fail when the sources gain
or lose a use, so the record (and, if needed, the answer) is updated in the same change. What
to do then: the module docstring of crypto_inventory.py.

Run: python3 -m unittest discover -s scripts/release -p 'test_*.py'
"""

from __future__ import annotations

import plistlib
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import crypto_inventory  # noqa: E402

ROOT = crypto_inventory.REPO_ROOT
RECORD = "update docs/release.md, \"Export compliance\", then scripts/release/crypto_inventory.py"


class RepositoryMatchesTheRecord(unittest.TestCase):
    def test_shipped_sources_use_cryptography_only_as_recorded(self) -> None:
        problems = crypto_inventory.differences(crypto_inventory.scan(), crypto_inventory.RECORDED)
        self.assertEqual(problems, [], f"cryptography use changed; {RECORD}")

    def test_only_recorded_system_apis_for_encrypted_accounts(self) -> None:
        users = {
            path: crypto_inventory.crypto_apis(ROOT / path)
            for path, kinds in crypto_inventory.scan().items() if "crypto-library" in kinds
        }
        self.assertEqual(users, crypto_inventory.SYSTEM_CRYPTO, RECORD)

    def test_bundled_box_is_exactly_the_recorded_files(self) -> None:
        self.assertEqual(crypto_inventory.nacl_files(), crypto_inventory.NACL_FILES, RECORD)

    def test_only_the_access_handover_uses_the_box(self) -> None:
        self.assertEqual(crypto_inventory.nacl_callers(), {crypto_inventory.NACL_CALLER}, RECORD)

    def test_the_app_cannot_encrypt_with_the_box(self) -> None:
        self.assertFalse(
            crypto_inventory.seal_is_public(),
            f"NaClBox.seal became callable from the app: the record says the app only opens boxes; {RECORD}")

    def test_third_party_packages_are_the_recorded_ones(self) -> None:
        self.assertEqual(crypto_inventory.package_dependencies(), crypto_inventory.PACKAGE_DEPENDENCIES, RECORD)

    def test_release_notes_name_every_recorded_file(self) -> None:
        text = (ROOT / "docs/release.md").read_text(encoding="utf-8")
        missing = [path for path in crypto_inventory.RECORDED if Path(path).name not in text]
        self.assertEqual(missing, [], "docs/release.md, \"Export compliance\", does not name these files")

    def test_release_notes_do_not_claim_system_only_encryption(self) -> None:
        text = (ROOT / "docs/release.md").read_text(encoding="utf-8")
        for claim in ("only encryption is the operating system", "no cryptographic code of its own"):
            self.assertNotIn(claim, text)
        self.assertIn("XSalsa20-Poly1305", text)

    def test_only_the_app_declares_the_answer_and_it_is_no(self) -> None:
        declaring = sorted(
            path.relative_to(ROOT).as_posix()
            for folder in ("Config", "App", "Watch", "Extensions")
            for path in (ROOT / folder).rglob("*.plist")
            if b"ITSAppUsesNonExemptEncryption" in path.read_bytes())
        self.assertEqual(declaring, ["Config/OpenTodo-Info.plist"])
        raw = (ROOT / "Config/OpenTodo-Info.plist").read_text(encoding="utf-8")
        self.assertIs(plistlib.loads(raw.encode())["ITSAppUsesNonExemptEncryption"], False)
        self.assertNotIn("no encryption of its own", raw)
        self.assertIn("docs/release.md", raw)


class Scan(unittest.TestCase):
    """The scan itself, on a hand-made source tree."""

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        for source_root in crypto_inventory.SHIPPED_SOURCE_ROOTS:
            (self.root / source_root).mkdir(parents=True)

    def write(self, path: str, text: str) -> None:
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def kinds(self, text: str) -> set[str]:
        self.write("App/Shared/Sample.swift", text)
        return set(crypto_inventory.scan(self.root).get("App/Shared/Sample.swift", frozenset()))

    def test_finds_a_cryptographic_library(self) -> None:
        self.assertEqual(self.kinds("import CryptoKit\n"), {"crypto-library"})
        self.assertEqual(self.kinds("@preconcurrency import CommonCrypto\n"), {"crypto-library"})
        self.assertEqual(self.kinds("let key = SymmetricKey(size: .bits256)\n"), {"crypto-library"})
        self.assertEqual(self.kinds("let box = try AES.GCM.seal(data, using: key)\n"), {"crypto-library"})

    def test_finds_certificate_handling(self) -> None:
        self.assertEqual(
            self.kinds("func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge) {}\n"),
            {"crypto-library"})

    def test_detects_new_calls_in_an_existing_crypto_file(self) -> None:
        path = "App/Shared/Sample.swift"
        self.write(path, "import CryptoKit\nlet key = SymmetricKey(data: data), trust = serverTrust\n")
        self.assertEqual(crypto_inventory.crypto_apis(self.root / path),
                         {"import CryptoKit", "SymmetricKey", "serverTrust"})
        self.assertEqual(self.kinds("let checksum = CryptoKit.SHA256.hash(data: raw)\n"), {"crypto-library"})
        self.assertEqual(self.kinds("let digest = SHA256.hash(bytes)\n"), {"own-hash"})

    def test_finds_the_box_the_keychain_and_data_protection(self) -> None:
        self.assertEqual(self.kinds("let text = try NaClBox.open(box, nonce: n)\n"), {"own-encryption"})
        self.assertEqual(self.kinds("let status = SecItemAdd(query as CFDictionary, nil)\n"), {"keychain"})
        self.assertEqual(
            self.kinds("try data.write(to: url, options: [.completeFileProtectionUntilFirstUserAuthentication])\n"),
            {"data-protection"})

    def test_finds_system_tls_clients(self) -> None:
        self.assertEqual(self.kinds("let session = URLSession(configuration: .ephemeral)\n"), {"system-tls"})
        self.assertEqual(self.kinds("let (data, _) = try await URLSession.shared.data(from: url)\n"), {"system-tls"})

    def test_skips_comments_and_plain_code(self) -> None:
        self.assertEqual(self.kinds("/// Uses `SecItemAdd`, not CryptoKit.\n// import CryptoKit\nlet a = 1\n"), set())
        self.assertEqual(self.kinds("let a = 1 // SecKey would go here\n"), set())
        self.assertEqual(self.kinds("let site = \"https://example.org\" + SecKeyName\n"), {"crypto-library"})

    def test_reads_only_shipped_folders(self) -> None:
        self.write("Tests/OpenTodoTests/Sample.swift", "import CryptoKit\n")
        self.write("DesignLab/Sample.swift", "import CryptoKit\n")
        self.write("Watch/Sample.swift", "import CryptoKit\n")
        self.assertEqual(set(crypto_inventory.scan(self.root)), {"Watch/Sample.swift"})

    def test_differences_name_what_is_new_and_what_is_gone(self) -> None:
        found = {"A.swift": frozenset({"keychain", "crypto-library"}), "C.swift": frozenset({"system-tls"})}
        recorded = {"A.swift": frozenset({"keychain"}), "B.swift": frozenset({"own-hash"}),
                    "C.swift": frozenset({"system-tls"})}
        self.assertEqual(
            crypto_inventory.differences(found, recorded),
            ["A.swift: new: crypto-library", "B.swift: no longer found: own-hash"])

    def test_box_callers_and_public_seal(self) -> None:
        nacl = crypto_inventory.NACL_FOLDER
        self.write(f"{nacl}/NaClBox.swift", "public enum NaClBox {\n    static func seal() {}\n}\n")
        self.write(f"{nacl}/Salsa20.swift", "let s = Salsa20.block()\n")
        self.write("App/Shared/Other.swift", "let size = NaClBox.keyBytes\n")
        self.assertEqual(crypto_inventory.nacl_callers(self.root), frozenset())
        self.assertFalse(crypto_inventory.seal_is_public(self.root))
        self.write("App/Shared/Other.swift", "let sealed = try NaClBox.seal(message)\n")
        self.write(f"{nacl}/NaClBox.swift", "public enum NaClBox {\n    public static func seal() {}\n}\n")
        self.assertEqual(crypto_inventory.nacl_callers(self.root), {"App/Shared/Other.swift"})
        self.assertTrue(crypto_inventory.seal_is_public(self.root))

    def test_package_dependencies_skip_comments(self) -> None:
        self.write(
            "Packages/OpenTodoKit/Package.swift",
            '// .package(url: "https://example.org/old", from: "1.0.0"),\n'
            '.package(url: "https://example.org/new", from: "1.0.0"),\n')
        self.assertEqual(crypto_inventory.package_dependencies(self.root), {"https://example.org/new"})


if __name__ == "__main__":
    unittest.main()
