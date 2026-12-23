"""Stand-in for the SQLCipher binary and its own privacy declaration."""

import plistlib
from pathlib import Path


def embed(app: Path, mac: bool) -> None:
    if mac:
        root = app / "Contents/Frameworks/SQLCipher.framework/Versions/A"
        resources = root / "Resources"
    else:
        root = resources = app / "Frameworks/SQLCipher.framework"
    resources.mkdir(parents=True, exist_ok=True)
    (root / "SQLCipher").touch()
    (resources / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps({
        "NSPrivacyTracking": False, "NSPrivacyTrackingDomains": [], "NSPrivacyCollectedDataTypes": [],
        "NSPrivacyAccessedAPITypes": [
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryDiskSpace",
             "NSPrivacyAccessedAPITypeReasons": ["E174.1"]},
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
             "NSPrivacyAccessedAPITypeReasons": ["C617.1", "3B52.1"]},
        ],
    }))
