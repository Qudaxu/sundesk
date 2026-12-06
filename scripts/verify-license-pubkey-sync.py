#!/usr/bin/env python3
"""Verify that macOS and Windows Ed25519 default public keys are valid and identical."""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAC_FILE = ROOT / "apps/mac-companion/Core/License/Ed25519LicenseVerifier.swift"
WIN_FILE = ROOT / "apps/win-companion/src/license/LicenseVerifier.hpp"

MAC_RE = re.compile(r'defaultPublicKeyHex\s*=\s*"([0-9a-fA-F]{64})"')
WIN_RE = re.compile(r'kDefaultPublicKeyHex\s*=\s*\n?\s*"([0-9a-fA-F]{64})"')


def main() -> int:
    mac_text = MAC_FILE.read_text(encoding="utf-8")
    win_text = WIN_FILE.read_text(encoding="utf-8")

    mac_match = MAC_RE.search(mac_text)
    win_match = WIN_RE.search(win_text)
    if not mac_match:
        print(f"ERROR: Could not find defaultPublicKeyHex in {MAC_FILE}", file=sys.stderr)
        return 1
    if not win_match:
        print(f"ERROR: Could not find kDefaultPublicKeyHex in {WIN_FILE}", file=sys.stderr)
        return 1

    mac_key = mac_match.group(1).lower()
    win_key = win_match.group(1).lower()
    if mac_key != win_key:
        print("ERROR: Mac and Windows Ed25519 public keys DO NOT MATCH!", file=sys.stderr)
        print(f"  Mac: {mac_key}", file=sys.stderr)
        print(f"  Win: {win_key}", file=sys.stderr)
        return 1

    print(f"OK: Mac and Windows Ed25519 default public keys match ({mac_key[:12]}...{mac_key[-8:]})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
