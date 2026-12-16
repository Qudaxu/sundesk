#!/usr/bin/env python3
"""Validate the Mac Host's packaged Ed25519 verification key."""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAC_FILE = ROOT / "apps/mac-companion/Core/License/Ed25519LicenseVerifier.swift"
FIXTURES = ROOT / "apps/mac-companion/Tests/SunDeckCoreTests/LicenseVerifierTests.swift"


def main() -> int:
    source = MAC_FILE.read_text(encoding="utf-8")
    match = re.search(r'\bdefaultPublicKeyHex\s*=\s*"([0-9a-fA-F]{64})"', source)
    if not match:
        print("ERROR: Mac Host requires a 32-byte Ed25519 public key in hexadecimal.", file=sys.stderr)
        return 1

    key = match.group(1).lower()
    fixtures = FIXTURES.read_text(encoding="utf-8")
    test_keys = {value.lower() for value in re.findall(r'\b\w*[Tt]estPublicKeyHex\s*=\s*"([0-9a-fA-F]{64})"', fixtures)}
    if key == "0" * 64 or key in test_keys:
        print("ERROR: The Mac Host cannot be packaged with a placeholder or test key.", file=sys.stderr)
        return 1

    print("OK: Mac Host Ed25519 public key passed the format and fixture checks")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
