#!/usr/bin/env python3
"""Which shipped source files use cryptography, for the export-compliance record.

The 1.1 archives leave export compliance questions to App Store Connect.
The "Export compliance" section in docs/release.md records the uses of
cryptography in the app, the extensions and the Watch app. This script finds those uses in
the sources so that a new one cannot ship unnoticed: `test_crypto_inventory.py` compares what
`scan()` finds with `RECORDED` below and fails on any difference.

When the test fails:

1. Decide whether the new use changes the export-compliance answer. Anything that encrypts
   or decrypts with code the app brings itself, other than the sign-in handover, needs the
   owner's decision first.
2. Update the inventory and the reasoning in docs/release.md, "Export compliance".
3. Update `RECORDED` (and `SYSTEM_CRYPTO`, `DATABASE_ENCRYPTION`, `NACL_FILES`,
   `PACKAGE_DEPENDENCIES`, `VENDORED_PACKAGES`) here to match.

The 1.0 decision does not cover the 1.1 development tree. 1.1 adds encrypted accounts, and with
them SQLCipher: cryptography that is neither the operating system's nor the sign-in handover.
Its use is recorded separately (`DATABASE_ENCRYPTION`, docs/release.md "1.1 development
update") and still needs the owner's export review. This file records what the sources
contain; it changes no App Store answer and is not legal advice.

Run: python3 scripts/release/crypto_inventory.py   (prints what the sources contain)

The scan reads Swift source text, not the built binary: it shows where to look, and it cannot
prove what a Release build links. Comment lines are skipped.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path
from typing import NamedTuple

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
        r"\b(NaClBox|Salsa20|hsalsa20|xsalsa20\w*|Poly1305|(?<!CryptoKit\.)Curve25519|EphemeralKeyPair)\b"),
    "own-hash": re.compile(r"\benum SHA256\b|(?<!CryptoKit\.)\bSHA256\.hash\b"),
    # A cryptographic library or a system cryptography API beyond TLS, the Keychain and
    # data protection. Check the exact APIs in the E2EE files below.
    "crypto-library": re.compile(
        r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:CryptoKit|CommonCrypto|Crypto|_CryptoExtras|CryptoSwift|"
        r"Sodium|Clibsodium|OpenSSL|BoringSSL|CNIOBoringSSL|SwiftASN1|X509)\b"
        r"|\b(?:SecKey\w*|CCCrypt\w*|CCHmac\w*|CC_(?:SHA|MD)\w+|SymmetricKey|ChaChaPoly|AES\.\w+|HMAC|HKDF|"
        r"CCKeyDerivation\w*|CryptoKit\.SHA256\.hash|Curve25519\.KeyAgreement|HPKE\.\w+|Curve25519_\w+|"
        r"P256|P384|P521|SecureEnclave|SecTrust\w*|SecCertificate\w*|SecIdentity\w*|"
        r"URLAuthenticationChallenge|serverTrust|NWProtocolTLS|sec_protocol_\w+|SecPKCS12\w*)\b"),
    # Encryption of the database file by a bundled SQLite build (SQLCipher), not by the system.
    # Recorded apart from the system's APIs: it is third-party cryptographic code that ships.
    "database-encryption": re.compile(
        r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:SQLCipher|SQLCipherSQLite|sqlcipher)\b"
        r"|\b(?:usePassphrase|changePassphrase|sqlite3_(?:re)?key\w*|sqlcipher_\w+|"
        r"cipher_\w+|SQLITE_HAS_CODEC)\b|\bPRAGMA\s+(?:re)?key\b"),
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

# Apple APIs used by the 1.1 development tree. A new match inside an existing file also
# needs review, especially a new import or a trust override.
SYSTEM_CRYPTO = {
    "App/iOS/Push/RelayEnrollment.swift": {"import CryptoKit", "SymmetricKey"},
    "App/iOS/Push/RelayEnrollmentStorage.swift": {"import CryptoKit", "SymmetricKey", "HMAC"},
    "Packages/OpenTodoKit/Sources/OpenTodoAPI/EncryptedContent.swift": {
        "import CryptoKit", "SymmetricKey", "AES.GCM"},
    "Packages/OpenTodoKit/Sources/OpenTodoAPI/UnlockEncryption.swift": {
        "import CommonCrypto", "import CryptoKit", "SymmetricKey", "CCKeyDerivationPBKDF",
        "AES.KeyWrap", "CryptoKit.SHA256.hash", "HKDF"},
    "Packages/OpenTodoKit/Sources/OpenTodoExtensionBridge/SealedShare.swift": {
        "import CryptoKit", "Curve25519.KeyAgreement", "HPKE.Sender", "HPKE.Recipient",
        "Curve25519_SHA256_ChachaPoly"},
    "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/EncryptedAccountTransport.swift": {
        "import CryptoKit", "SymmetricKey"},
    "Packages/OpenTodoKit/Sources/OpenTodoPersistence/SealedSQLiteStore.swift": {
        "import CryptoKit", "SymmetricKey", "AES.GCM", "CryptoKit.SHA256.hash", "HKDF"},
    "Packages/OpenTodoKit/Sources/OpenTodoSync/BlockedTextDiscard.swift": {
        "import CryptoKit", "SymmetricKey", "HMAC"},
    "Packages/OpenTodoKit/Sources/OpenTodoSync/EncryptedSharedIntent.swift": {
        "import CryptoKit", "CryptoKit.SHA256.hash"},
}

# SQLCipher use in the 1.1 development tree (Apple builds; Linux keeps the system SQLite). A
# new marker, or a new file, needs review. SealedSQLiteStore derives an account-bound raw
# database key with CryptoKit HKDF (in SYSTEM_CRYPTO) and hands it to GRDB's usePassphrase.
DATABASE_ENCRYPTION = {
    "Packages/OpenTodoKit/Sources/OpenTodoPersistence/LegacySQLiteImport.swift": {"import SQLCipher"},
    "Packages/OpenTodoKit/Sources/OpenTodoPersistence/SealedSQLiteStore.swift": {
        "import SQLCipher", "usePassphrase", "cipher_version", "sqlcipher_export"},
}

# Every recorded marker per file: the system's APIs and SQLCipher's together.
RECORDED_APIS: dict[str, set[str]] = {
    path: SYSTEM_CRYPTO.get(path, set()) | DATABASE_ENCRYPTION.get(path, set())
    for path in SYSTEM_CRYPTO.keys() | DATABASE_ENCRYPTION.keys()
}

# What the sources contain, as recorded in docs/release.md through 2026-12-21. Path → kinds.
RECORDED: dict[str, frozenset[str]] = {
    path: frozenset(kinds)
    for path, kinds in {
        **{path: {"crypto-library"} for path in SYSTEM_CRYPTO},
        "Packages/OpenTodoKit/Sources/OpenTodoPersistence/LegacySQLiteImport.swift": {"database-encryption"},
        "Packages/OpenTodoKit/Sources/OpenTodoPersistence/SealedSQLiteStore.swift": {
            "crypto-library", "database-encryption"},
        "App/Shared/SignIn/AccessLoginWebView.swift": {"system-tls"},
        "App/Shared/SignIn/WebAuthenticationBrowser.swift": {"system-tls"},
        "App/iOS/Push/RelayClientTransport.swift": {"system-tls"},
        "App/iOS/Push/RelayEnrollmentStorage.swift": {"crypto-library", "keychain"},
        "App/iOS/Push/RelaySignInWebView.swift": {"system-tls"},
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
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Reminders/HeldSnoozeFiles.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/SignIn/Accounts.swift": {"data-protection"},
        "Packages/OpenTodoKit/Sources/OpenTodoFeatures/Workspaces/ServerFavorites.swift": {"data-protection"},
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
NACL_USE = re.compile(r"\bNaClBox\.(?:open|seal)\b|\bSalsa20\.|\bPoly1305\.|(?<!CryptoKit\.)\bCurve25519\.")

ROOT_MANIFEST = "Packages/OpenTodoKit/Package.swift"
VENDOR_FOLDER = "Packages/OpenTodoKit/Vendor"


class Dependency(NamedTuple):
    """One `.package(...)` declaration: where it is declared, what it names, how it is pinned."""

    manifest: str      # repository-relative Package.swift that declares it
    location: str      # "url:<url>" or "path:<path as written>"
    requirement: str   # the version requirement as written, whitespace collapsed ("" for a path)
    condition: str     # the enclosing `#if` conditions, joined with " && " ("" if none)


# Every package dependency, followed through local `path:` packages. 1.1 development: GRDB
# 7.12.1 is vendored (Vendor/GRDB.swift) so that Apple builds link SQLCipher 4.22.0 in place of
# the system SQLite; a Linux host keeps GRDB's system SQLite (GRDBSQLite). The SQLCipher
# requirement in the vendored manifest is evaluated on the host that builds, hence
# `os(macOS)`. swift-snapshot-testing is linked by test targets only.
PACKAGE_DEPENDENCIES = frozenset({
    Dependency(ROOT_MANIFEST, "path:Vendor/GRDB.swift", "", ""),
    Dependency(ROOT_MANIFEST, "url:https://github.com/pointfreeco/swift-snapshot-testing",
               'exact: "1.19.7"', ""),
    Dependency(f"{VENDOR_FOLDER}/GRDB.swift/Package.swift", "url:https://github.com/sqlcipher/SQLCipher.swift.git",
               'exact: "4.22.0"', "os(macOS)"),
})

# Exactly these folders are vendored third-party packages.
VENDORED_PACKAGES = frozenset({"GRDB.swift"})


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
        for kind in ("crypto-library", "database-encryption")
        for match in KINDS[kind].finditer(line)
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


PACKAGE_DECLARATION = re.compile(r'\.package\(\s*(?:name:\s*"[^"]*"\s*,\s*)?(url|path):\s*"([^"]+)"([^)]*)\)')


def manifest_dependencies(text: str) -> list[tuple[str, str, str, str]]:
    """(kind, location, requirement, condition) for each `.package(...)` in one manifest.

    The condition is the `#if`/`#elseif`/`#else` branch the declaration sits in. A declaration
    may span lines; it is read from where it starts to its closing parenthesis.
    """
    found = []
    # Per open `#if`: the conditions of the branches seen so far, and the active branch's.
    stack: list[tuple[list[str], str]] = []
    lines = code_lines(text)
    for index, line in enumerate(lines):
        directive = re.match(r"\s*#(if|elseif|else|endif)\b\s*(.*)", line)
        if directive:
            word, rest = directive.group(1), directive.group(2).strip()
            earlier = stack[-1][0] if stack else []
            negated = "!(" + " || ".join(earlier) + ")" if earlier else ""
            if word == "if":
                stack.append(([rest], rest))
            elif word == "elseif" and stack:
                stack[-1] = (earlier + [rest], f"{negated} && {rest}")
            elif word == "else" and stack:
                stack[-1] = (earlier, negated)
            elif word == "endif" and stack:
                stack.pop()
            continue
        if ".package(" not in line:
            continue
        chunk = "\n".join(lines[index:index + 8])
        match = PACKAGE_DECLARATION.match(chunk, chunk.index(".package("))
        if match is None:
            # A declaration this parser cannot read is reported rather than skipped.
            found.append(("unreadable", line.strip(), "", ""))
            continue
        requirement = " ".join(match.group(3).strip().lstrip(",").split())
        found.append((match.group(1), match.group(2), requirement, " && ".join(active for _, active in stack)))
    return found


def package_dependencies(root: Path = REPO_ROOT) -> frozenset[Dependency]:
    """Every dependency of the package and, through `path:` packages, of the packages it vendors."""
    found: set[Dependency] = set()
    pending, seen = [ROOT_MANIFEST], set()
    while pending:
        relative = pending.pop()
        manifest = root / relative
        if relative in seen or not manifest.is_file():
            continue
        seen.add(relative)
        for kind, location, requirement, condition in manifest_dependencies(manifest.read_text(encoding="utf-8")):
            found.add(Dependency(relative, f"{kind}:{location}", requirement, condition))
            if kind == "path":
                target = (manifest.parent / location / "Package.swift").resolve()
                pending.append(target.relative_to(root.resolve()).as_posix())
    return frozenset(found)


def vendored_packages(root: Path = REPO_ROOT) -> frozenset[str]:
    folder = root / VENDOR_FOLDER
    return frozenset(path.name for path in folder.iterdir() if path.is_dir()) if folder.is_dir() else frozenset()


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
    for path, markers in RECORDED_APIS.items():
        if path in found and crypto_apis(REPO_ROOT / path) != markers:
            problems.append(f"{path}: cryptography APIs changed")
    for dependency in sorted(package_dependencies() ^ PACKAGE_DEPENDENCIES):
        state = "recorded, not found" if dependency in PACKAGE_DEPENDENCIES else "new or changed"
        problems.append(f"{dependency.manifest}: package dependency {state}: {dependency.location} "
                        f"{dependency.requirement or '(no version)'} {dependency.condition or ''}".rstrip())
    if vendored_packages() != VENDORED_PACKAGES:
        problems.append(f"{VENDOR_FOLDER}: vendored packages changed")
    if problems:
        print("\nDiffers from the record (docs/release.md, \"Export compliance\"):", file=sys.stderr)
        for line in problems:
            print(f"  {line}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
