#!/usr/bin/env python3
"""Which shipped source files use cryptography, for the export-compliance record.

`ITSAppUsesNonExemptEncryption` is `NO` on the basis written down in docs/release.md,
"Export compliance" (issue #356, owner decision 2026-12-11). That record lists every use of
cryptography in the app, the extensions and the Watch app. This script finds those uses in
the sources so that a new one cannot ship unnoticed: `test_crypto_inventory.py` compares what
`scan()` finds with `RECORDED` below and fails on any difference.

When the test fails:

1. Decide whether the new use changes the export-compliance answer. Anything that encrypts
   or decrypts with code the app brings itself, other than the sign-in handover, needs the
   owner's decision first.
2. Update the inventory and the reasoning in docs/release.md, "Export compliance".
3. Update `RECORDED` (and `NACL_FILES`, `PACKAGE_DEPENDENCIES`) here to match.

Run: python3 scripts/release/crypto_inventory.py   (prints what the sources contain)

The scan reads Swift source text, not the built binary: it shows where to look, and it cannot
prove what a Release build links. Comment lines are skipped.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

# The folders whose Swift files are compiled into what ships (project.yml: the app, the Watch
# app, the widget, Share and complication extensions, and the package they link).
SHIPPED_SOURCE_ROOTS = ("App", "Watch", "Extensions", "Packages/OpenTodoKit/Sources")

NACL_FOLDER = "Packages/OpenTodoKit/Sources/OpenTodoCredentials/NaCl"

# Kinds of use, each with the patterns that reveal it. A kind is what the record in
# docs/release.md distinguishes; the patterns are deliberately broad.
KINDS: dict[str, re.Pattern[str]] = {
    # Cryptographic code the app brings itself.
    "own-encryption": re.compile(
        r"\b(NaClBox|Salsa20|hsalsa20|xsalsa20\w*|Poly1305|Curve25519|EphemeralKeyPair)\b"),
    "own-hash": re.compile(r"\benum SHA256\b|(?<!CryptoKit\.)\bSHA256\.hash\b"),
    # A cryptographic library or a system cryptography API beyond TLS, the Keychain and
    # data protection. Check the exact APIs in the E2EE files below.
    "crypto-library": re.compile(
        r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:CryptoKit|CommonCrypto|Crypto|_CryptoExtras|CryptoSwift|"
        r"Sodium|Clibsodium|OpenSSL|BoringSSL|CNIOBoringSSL|SwiftASN1|X509)\b"
        r"|\b(?:SecKey\w*|CCCrypt\w*|CCHmac\w*|CC_(?:SHA|MD)\w+|SymmetricKey|ChaChaPoly|AES\.\w+|HMAC|HKDF|"
        r"CCKeyDerivation\w*|CryptoKit\.SHA256\.hash|"
        r"P256|P384|P521|SecureEnclave|sqlite3_(?:re)?key\w*|SecTrust\w*|SecCertificate\w*|SecIdentity\w*|"
        r"URLAuthenticationChallenge|serverTrust|NWProtocolTLS|sec_protocol_\w+|SecPKCS12\w*)\b"),
    # The system's random numbers.
    "system-random": re.compile(r"\bSecRandomCopyBytes\b"),
    # The system's Keychain.
    "keychain": re.compile(r"\b(?:SecItem(?:Add|Update|Delete|CopyMatching)|kSecAttrAccessible\w*)\b"),
    # File data protection classes.
    "data-protection": re.compile(r"\bFileProtectionType\b|\.completeFileProtection\w*|\.protectionKey\b"),
    # Clients of the system's TLS.
    "system-tls": re.compile(
        r"\b(?:URLSession(?:Configuration)?\s*[.(]|WKWebView\s*\(|ASWebAuthenticationSession\s*\()"),
    # Apple's encrypted link between the iPhone and its Watch.
    "watch-link": re.compile(r"\bWCSession\b"),
}

# Apple APIs used by the 1.1 development transport. A new match inside an existing
# file also needs review, especially a new import or a trust override.
SYSTEM_CRYPTO = {
    "Packages/OpenTodoKit/Sources/OpenTodoAPI/EncryptedContent.swift": {
        "import CryptoKit", "SymmetricKey", "AES.GCM"},
    "Packages/OpenTodoKit/Sources/OpenTodoAPI/UnlockEncryption.swift": {
        "import CommonCrypto", "import CryptoKit", "SymmetricKey", "CCKeyDerivationPBKDF",
        "AES.KeyWrap", "CryptoKit.SHA256.hash", "HKDF"},
    "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/EncryptedAccountTransport.swift": {
        "import CryptoKit", "SymmetricKey"},
    "Packages/OpenTodoKit/Sources/OpenTodoPersistence/SealedSQLiteStore.swift": {
        "import CryptoKit", "SymmetricKey", "AES.GCM", "CryptoKit.SHA256.hash"},
    "Packages/OpenTodoKit/Sources/OpenTodoSync/OversizedTextDiscard.swift": {
        "import CryptoKit", "SymmetricKey", "HMAC"},
    "Packages/OpenTodoKit/Sources/OpenTodoSync/EncryptedSharedIntent.swift": {
        "import CryptoKit", "CryptoKit.SHA256.hash"},
}

# What the sources contain, as recorded in docs/release.md through 2026-12-21. Path → kinds.
RECORDED: dict[str, frozenset[str]] = {
    path: frozenset(kinds)
    for path, kinds in {
        **{path: {"crypto-library"} for path in SYSTEM_CRYPTO},
        "App/Shared/SignIn/AccessLoginWebView.swift": {"system-tls"},
        "App/Shared/SignIn/WebAuthenticationBrowser.swift": {"system-tls"},
        "App/iOS/WatchLink/PhoneWatchLink.swift": {"watch-link"},
        "Watch/Connectivity/WatchConnectivityLink.swift": {"watch-link"},
        "Packages/OpenTodoKit/Sources/OpenTodoAPI/HTTPTransport.swift": {"system-tls"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/KeychainCredentialStore.swift": {"keychain"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/RetiredLabsCredentials.swift": {"keychain"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/NaCl/Curve25519.swift": {"own-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/NaCl/NaClBox.swift": {"own-encryption", "system-random"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/NaCl/Poly1305.swift": {"own-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoCredentials/NaCl/Salsa20.swift": {"own-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoExtensionBridge/SharedContainer.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/Accounts.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/EncryptedSessionStorage.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/BrowserLogin/AccessHandover.swift": {"own-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/BrowserLogin/BrowserAccessLogin.swift": {
            "own-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoRepository/Live/AvatarStore.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoRepository/Live/LiveRepository+SQLite.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoRepository/Live/NameID.swift": {"own-hash"},
        "Packages/OpenTodoKit/Sources/OpenTodoWatchBridge/WatchTransport.swift": {"data-protection"},
    }.items()
}

# Exactly these files make up the bundled NaCl box.
NACL_FILES = frozenset({"Curve25519.swift", "NaClBox.swift", "Poly1305.swift", "Salsa20.swift"})

# The only shipped file that opens a box, and the box's only entry points the app can reach:
# `NaClBox.open` (public) to decrypt the handover; `seal` stays internal, for the tests.
NACL_CALLER = "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/BrowserLogin/AccessHandover.swift"
NACL_USE = re.compile(r"\bNaClBox\.(?:open|seal)\b|\bSalsa20\.|\bPoly1305\.|\bCurve25519\.")

# Third-party packages (Packages/OpenTodoKit/Package.swift). GRDB is SQLite without
# encryption; swift-snapshot-testing is linked by test targets only.
PACKAGE_DEPENDENCIES = frozenset({
    "https://github.com/groue/GRDB.swift",
    "https://github.com/pointfreeco/swift-snapshot-testing",
})


def code_lines(text: str) -> list[str]:
    """The lines of `text` without `//` comment lines and trailing `//` comments."""
    lines = []
    for line in text.splitlines():
        stripped = line.lstrip()
        if stripped.startswith("//"):
            continue
        # A trailing comment; "//" inside a string literal (a URL) is left alone.
        cut = re.search(r"(?<![:\"/])//(?!/)", line)
        lines.append(line[: cut.start()] if cut and '"' not in line[cut.start():] else line)
    return lines


def crypto_apis(path: Path) -> set[str]:
    """Every library or API marker in one file, including multiple matches on a line."""
    return {
        match.group().strip()
        for line in code_lines(path.read_text(encoding="utf-8"))
        for match in KINDS["crypto-library"].finditer(line)
    }


def scan(root: Path = REPO_ROOT) -> dict[str, frozenset[str]]:
    """Path (relative to `root`, POSIX) → kinds of use found in that shipped Swift file."""
    found: dict[str, frozenset[str]] = {}
    for source_root in SHIPPED_SOURCE_ROOTS:
        for path in sorted((root / source_root).rglob("*.swift")):
            lines = code_lines(path.read_text(encoding="utf-8"))
            kinds = frozenset(
                kind for kind, pattern in KINDS.items() if any(pattern.search(line) for line in lines))
            if kinds:
                found[path.relative_to(root).as_posix()] = kinds
    return found


def nacl_files(root: Path = REPO_ROOT) -> frozenset[str]:
    return frozenset(path.name for path in (root / NACL_FOLDER).iterdir())


def nacl_callers(root: Path = REPO_ROOT) -> frozenset[str]:
    """Shipped files outside the NaCl folder that encrypt, decrypt or use its primitives."""
    callers = set()
    for source_root in SHIPPED_SOURCE_ROOTS:
        for path in (root / source_root).rglob("*.swift"):
            relative = path.relative_to(root).as_posix()
            if relative.startswith(NACL_FOLDER + "/"):
                continue
            if any(NACL_USE.search(line) for line in code_lines(path.read_text(encoding="utf-8"))):
                callers.add(relative)
    return frozenset(callers)


def seal_is_public(root: Path = REPO_ROOT) -> bool:
    """Whether the box's `seal` (encryption) can be called from outside its module."""
    source = (root / NACL_FOLDER / "NaClBox.swift").read_text(encoding="utf-8")
    return re.search(r"\b(?:public|open|package)\s+(?:static\s+)?func\s+seal\b", source) is not None


def package_dependencies(root: Path = REPO_ROOT) -> frozenset[str]:
    manifest = (root / "Packages/OpenTodoKit/Package.swift").read_text(encoding="utf-8")
    return frozenset(re.findall(r'\.package\(\s*url:\s*"([^"]+)"', "\n".join(code_lines(manifest))))


def differences(found: dict[str, frozenset[str]], recorded: dict[str, frozenset[str]]) -> list[str]:
    """One line per file whose kinds differ between the sources and the record."""
    lines = []
    for path in sorted(set(found) | set(recorded)):
        now, then = found.get(path, frozenset()), recorded.get(path, frozenset())
        if now == then:
            continue
        added, removed = sorted(now - then), sorted(then - now)
        parts = ([f"new: {', '.join(added)}"] if added else []) + (
            [f"no longer found: {', '.join(removed)}"] if removed else [])
        lines.append(f"{path}: {'; '.join(parts)}")
    return lines


def main() -> int:
    found = scan()
    for path, kinds in found.items():
        print(f"{path}: {', '.join(sorted(kinds))}")
    problems = differences(found, RECORDED)
    for path, markers in SYSTEM_CRYPTO.items():
        if path in found and crypto_apis(REPO_ROOT / path) != markers:
            problems.append(f"{path}: system cryptography APIs changed")
    if problems:
        print("\nDiffers from the record (docs/release.md, \"Export compliance\"):", file=sys.stderr)
        for line in problems:
            print(f"  {line}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
