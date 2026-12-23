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

    def test_only_recorded_apis_for_encrypted_accounts(self) -> None:
        users = {
            path: crypto_inventory.crypto_apis(ROOT / path)
            for path, kinds in crypto_inventory.scan().items()
            if kinds & {"crypto-library", "database-encryption"}
        }
        self.assertEqual(users, crypto_inventory.RECORDED_APIS, RECORD)

    def test_sqlcipher_is_used_only_where_recorded(self) -> None:
        users = {path for path, kinds in crypto_inventory.scan().items() if "database-encryption" in kinds}
        self.assertEqual(users, set(crypto_inventory.DATABASE_ENCRYPTION), RECORD)

    def test_bundled_box_is_exactly_the_recorded_files(self) -> None:
        self.assertEqual(crypto_inventory.nacl_files(), crypto_inventory.NACL_FILES, RECORD)

    def test_only_the_access_handover_uses_the_box(self) -> None:
        self.assertEqual(crypto_inventory.nacl_callers(), {crypto_inventory.NACL_CALLER}, RECORD)

    def test_the_app_cannot_encrypt_with_the_box(self) -> None:
        self.assertFalse(
            crypto_inventory.seal_is_public(),
            f"NaClBox.seal became callable from the app: the record says the app only opens boxes; {RECORD}")

    def test_third_party_packages_are_the_recorded_ones(self) -> None:
        # Both the package's manifest and the vendored GRDB's, with their version pins.
        self.assertEqual(crypto_inventory.package_dependencies(), crypto_inventory.PACKAGE_DEPENDENCIES, RECORD)

    def test_vendored_packages_are_the_recorded_ones(self) -> None:
        self.assertEqual(crypto_inventory.vendored_packages(), crypto_inventory.VENDORED_PACKAGES, RECORD)

    def test_every_recorded_dependency_is_pinned_exactly_or_vendored(self) -> None:
        for dependency in crypto_inventory.PACKAGE_DEPENDENCIES:
            with self.subTest(dependency.location):
                if dependency.location.startswith("path:"):
                    self.assertIn(dependency.location.removeprefix("path:Vendor/"), crypto_inventory.VENDORED_PACKAGES)
                else:
                    self.assertRegex(dependency.requirement, r'^exact: "\d+\.\d+\.\d+"$')

    def test_release_notes_name_every_recorded_file(self) -> None:
        text = (ROOT / "docs/release.md").read_text(encoding="utf-8")
        missing = [path for path in crypto_inventory.RECORDED if Path(path).name not in text]
        self.assertEqual(missing, [], "docs/release.md, \"Export compliance\", does not name these files")

    def test_release_notes_do_not_claim_system_only_encryption(self) -> None:
        text = (ROOT / "docs/release.md").read_text(encoding="utf-8")
        for claim in ("only encryption is the operating system", "no cryptographic code of its own"):
            self.assertNotIn(claim, text)
        self.assertIn("XSalsa20-Poly1305", text)

    def test_release_notes_record_sqlcipher_apart_from_1_0(self) -> None:
        text = (ROOT / "docs/release.md").read_text(encoding="utf-8")
        update = text[text.index("### 1.1 development update"):text.index("### What ships in 1.0")]
        for fact in ("SQLCipher 4.22.0", "GRDB 7.12.1", "usePassphrase", "HKDF", "export review",
                     "not legal advice", "unchanged"):
            self.assertIn(fact, update)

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

    def test_distinguishes_the_share_apis_from_the_bundled_curve(self) -> None:
        self.assertEqual(self.kinds("let value = Curve25519.scalarMult(a, b)\n"), {"own-encryption"})
        path = "App/Shared/Envelope.swift"
        code = ("let key = CryptoKit.Curve25519.KeyAgreement.PrivateKey()\n"
                "let receiver = try HPKE.Recipient(privateKey: key, ciphersuite: .Curve25519_SHA256_ChachaPoly)\n")
        self.assertTrue(crypto_inventory.NACL_USE.search("Curve25519.scalarMult(a, b)"))
        self.assertEqual(self.kinds(code), {"crypto-library"})
        self.write(path, code)
        self.assertEqual(crypto_inventory.nacl_callers(self.root), frozenset())
        self.assertEqual(crypto_inventory.crypto_apis(self.root / path),
                         {"Curve25519.KeyAgreement", "HPKE.Recipient", "Curve25519_SHA256_ChachaPoly"})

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

    def test_finds_sqlcipher_apart_from_the_system_apis(self) -> None:
        self.assertEqual(self.kinds("import SQLCipher\n"), {"database-encryption"})
        self.assertEqual(self.kinds("@_implementationOnly import SQLCipher\n"), {"database-encryption"})
        self.assertEqual(self.kinds("#if canImport(SQLCipher)\nimport SQLCipher\n#else\nimport SQLite3\n#endif\n"),
                         {"database-encryption"})
        self.assertEqual(self.kinds("try db.usePassphrase(key)\n"), {"database-encryption"})
        self.assertEqual(self.kinds("try db.changePassphrase(key)\n"), {"database-encryption"})
        self.assertEqual(self.kinds("sqlite3_key_v2(db, \"main\", raw, 32)\n"), {"database-encryption"})
        self.assertEqual(self.kinds("try db.execute(sql: \"PRAGMA key = \\(hex)\")\n"), {"database-encryption"})
        self.assertEqual(self.kinds("try db.execute(sql: \"PRAGMA cipher_page_size = 4096\")\n"),
                         {"database-encryption"})
        self.assertEqual(self.kinds("import SQLite3\nimport GRDB\nsqlite3_serialize(db, \"main\", &n, 0)\n"), set())

    def test_records_the_markers_of_an_hkdf_key_for_the_database(self) -> None:
        path = "App/Shared/Sample.swift"
        self.write(path, (
            "import CryptoKit\nimport SQLCipher\n"
            "let raw = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, info: account, outputByteCount: 32)\n"
            "config.prepareDatabase { db in try db.usePassphrase(raw) }\n"))
        self.assertEqual(crypto_inventory.crypto_apis(self.root / path),
                         {"import CryptoKit", "HKDF", "import SQLCipher", "usePassphrase"})
        self.assertEqual(set(crypto_inventory.scan(self.root)[path]), {"crypto-library", "database-encryption"})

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

    def locations(self) -> set[str]:
        return {dependency.location for dependency in crypto_inventory.package_dependencies(self.root)}

    def test_package_dependencies_skip_comments(self) -> None:
        self.write(
            "Packages/OpenTodoKit/Package.swift",
            '// .package(url: "https://example.org/old", from: "1.0.0"),\n'
            '.package(url: "https://example.org/new", from: "1.0.0"),\n')
        self.assertEqual(self.locations(), {"url:https://example.org/new"})

    def write_planned_manifests(self, vendored: str = "") -> None:
        """A synthetic copy of the planned 1.1 manifests: GRDB vendored, SQLCipher pinned for Apple hosts."""
        self.write(crypto_inventory.ROOT_MANIFEST, (
            "dependencies: [\n"
            '    // .package(url: "https://github.com/groue/GRDB.swift", "7.12.1"..<"8.0.0"),\n'
            '    .package(path: "Vendor/GRDB.swift"),\n'
            '    .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),\n'
            "],\n"))
        self.write(f"{crypto_inventory.VENDOR_FOLDER}/GRDB.swift/Package.swift", vendored or (
            "var dependencies: [Package.Dependency] = []\n"
            "#if os(macOS)\n"
            "dependencies.append(\n"
            '    .package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0"))\n'
            "#endif\n"))

    def test_planned_manifests_match_the_record(self) -> None:
        self.write_planned_manifests()
        self.assertEqual(crypto_inventory.package_dependencies(self.root), crypto_inventory.PACKAGE_DEPENDENCIES)
        self.assertEqual(crypto_inventory.vendored_packages(self.root), crypto_inventory.VENDORED_PACKAGES)

    def test_catches_a_changed_pin_or_condition_of_sqlcipher(self) -> None:
        for changed in (
            '#if os(macOS)\n.package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.23.0")\n#endif\n',
            '#if os(macOS)\n.package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", from: "4.22.0")\n#endif\n',
            '.package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0")\n',
            '#if os(Linux)\n#else\n.package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0")\n#endif\n',
        ):
            with self.subTest(changed):
                self.write_planned_manifests(changed)
                self.assertNotEqual(
                    crypto_inventory.package_dependencies(self.root), crypto_inventory.PACKAGE_DEPENDENCIES)

    def test_catches_a_new_dependency_in_either_manifest(self) -> None:
        self.write_planned_manifests(
            '#if os(macOS)\n.package(url: "https://github.com/sqlcipher/SQLCipher.swift.git", exact: "4.22.0")\n'
            '#endif\n.package(url: "https://github.com/apple/swift-docc-plugin", from: "1.0.0")\n')
        self.assertEqual(
            crypto_inventory.package_dependencies(self.root) - crypto_inventory.PACKAGE_DEPENDENCIES,
            {crypto_inventory.Dependency(f"{crypto_inventory.VENDOR_FOLDER}/GRDB.swift/Package.swift",
                                         "url:https://github.com/apple/swift-docc-plugin", 'from: "1.0.0"', "")})
        self.write_planned_manifests()
        manifest = self.root / crypto_inventory.ROOT_MANIFEST
        manifest.write_text(manifest.read_text() + '.package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0")\n')
        self.assertIn("url:https://github.com/groue/GRDB.swift", self.locations())

    def test_follows_nested_paths_and_reports_unreadable_declarations(self) -> None:
        self.write_planned_manifests('.package(path: "../Other")\n')
        self.write(f"{crypto_inventory.VENDOR_FOLDER}/Other/Package.swift", ".package(\n  url: someVariable)\n")
        self.assertIn("unreadable:.package(", self.locations())
        self.assertEqual(crypto_inventory.vendored_packages(self.root), {"GRDB.swift", "Other"})

    def test_reads_the_branch_a_dependency_sits_in(self) -> None:
        self.assertEqual(
            crypto_inventory.manifest_dependencies(
                '#if os(macOS)\n.package(url: "a", exact: "1.0.0")\n'
                '#elseif os(Linux)\n.package(url: "b", exact: "1.0.0")\n'
                '#else\n.package(path: "c")\n#endif\n.package(url: "d", "1.0.0"..<"2.0.0")\n'),
            [("url", "a", 'exact: "1.0.0"', "os(macOS)"),
             ("url", "b", 'exact: "1.0.0"', "!(os(macOS)) && os(Linux)"),
             ("path", "c", "", "!(os(macOS) || os(Linux))"),
             ("url", "d", '"1.0.0"..<"2.0.0"', "")])


if __name__ == "__main__":
    unittest.main()
