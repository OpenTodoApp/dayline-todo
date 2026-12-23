#!/usr/bin/env python3
"""Check SQLCipher inside a Dayline bundle, without Xcode's build folder on the search path."""

import argparse
import plistlib
import subprocess
import sys
from pathlib import Path


def check_manifest(path: Path) -> None:
    with path.open("rb") as file:
        data = plistlib.load(file)
    if (not isinstance(data, dict) or data.get("NSPrivacyTracking") is not False
            or data.get("NSPrivacyTrackingDomains") != [] or data.get("NSPrivacyCollectedDataTypes") != []):
        raise ValueError("unexpected tracking or data collection in the SQLCipher privacy manifest")
    # Match the dependency shipped by SwiftPM. Revisit these declarations on upgrades.
    required = {"DiskSpace": {"E174.1"}, "FileTimestamp": {"C617.1", "3B52.1"}}
    entries = data.get("NSPrivacyAccessedAPITypes")
    if not isinstance(entries, list):
        raise ValueError("missing SQLCipher API declarations")
    for api, reasons in required.items():
        if not any(isinstance(entry, dict)
                   and entry.get("NSPrivacyAccessedAPIType") == "NSPrivacyAccessedAPICategory" + api
                   and isinstance(values := entry.get("NSPrivacyAccessedAPITypeReasons"), list)
                   and reasons.issubset(values) for entry in entries):
            raise ValueError(f"missing SQLCipher {api} reasons")


def check_bundle(app: Path, platform: str) -> None:
    if platform == "macos":
        binary = app / "Contents/MacOS/Dayline"
        framework = app / "Contents/Frameworks/SQLCipher.framework/Versions/A"
        manifest = framework / "Resources/PrivacyInfo.xcprivacy"
        runpath = "@executable_path/../Frameworks"
        name = "macOS"
    else:
        binary = app / "Dayline"
        framework = app / "Frameworks/SQLCipher.framework"
        manifest = framework / "PrivacyInfo.xcprivacy"
        runpath = "@executable_path/Frameworks"
        name = "iOS"
    library = framework / "SQLCipher"
    if not library.is_file():
        raise ValueError("Dayline.app is missing the embedded SQLCipher framework.")
    check_manifest(manifest)
    architectures = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
    if not architectures:
        raise ValueError("no architectures found for Dayline")
    for arch in architectures:
        subprocess.run(["lipo", library, "-verify_arch", arch], check=True)
        commands = subprocess.check_output(["otool", "-arch", arch, "-l", binary], text=True)
        in_rpath = False
        for line in commands.splitlines():
            fields = line.split()
            if fields[:1] == ["cmd"]:
                in_rpath = fields == ["cmd", "LC_RPATH"]
            if in_rpath and fields[:2] == ["path", runpath]:
                break
        else:
            raise ValueError(f"Dayline ({arch}) lacks the {name} runpath {runpath} for SQLCipher.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("platform", choices=("ios", "macos"))
    args = parser.parse_args()
    try:
        check_bundle(args.app, args.platform)
    except (ValueError, OSError, subprocess.CalledProcessError, plistlib.InvalidFileException) as error:
        sys.exit(f"FAIL  {args.platform}: SQLCipher bundle check failed. {error}")
    print(f"ok    {args.platform}: embedded SQLCipher, privacy manifest and framework runpath")
