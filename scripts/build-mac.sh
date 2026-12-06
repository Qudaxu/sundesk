#!/usr/bin/env bash
set -euo pipefail

# SunDeck macOS Companion & CLI Release build, verification, and DMG packaging script.
# Distribution path: Website DMG + Apple Developer ID + Hardened Runtime + Notarization.
# NEVER target the Mac App Store due to CGVirtualDisplay private API usage.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MAC_COMPANION_DIR="$ROOT_DIR/apps/mac-companion"
MAC_CLI_DIR="$ROOT_DIR/apps/mac-cli"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/SunDeck.app"

SKIP_TESTS=0
CREATE_DMG=0

for arg in "$@"; do
  case "$arg" in
    --skip-tests) SKIP_TESTS=1 ;;
    --dmg) CREATE_DMG=1 ;;
    *)
      echo "Unknown option: $arg" >&2
      echo "Usage: $0 [--skip-tests] [--dmg]" >&2
      exit 2
      ;;
  esac
done

if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "==> Running Swift XCTest suite (SunDeckMacCompanion)"
  (cd "$MAC_COMPANION_DIR" && swift test)
  echo "==> Running Swift XCTest suite (sundeck-cli)"
  (cd "$MAC_CLI_DIR" && swift test)
fi

echo "==> Building SunDeckMacCompanion (release)"
(cd "$MAC_COMPANION_DIR" && swift build -c release)
COMPANION_BIN_DIR="$(cd "$MAC_COMPANION_DIR" && swift build -c release --show-bin-path)"

echo "==> Building sundeck-cli (release)"
(cd "$MAC_CLI_DIR" && swift build -c release)
CLI_BIN_DIR="$(cd "$MAC_CLI_DIR" && swift build -c release --show-bin-path)"

echo "==> Assembling $APP_BUNDLE"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$COMPANION_BIN_DIR/SunDeckMacCompanion" "$APP_BUNDLE/Contents/MacOS/SunDeckMacCompanion"
cp "$CLI_BIN_DIR/sundeck-cli" "$APP_BUNDLE/Contents/MacOS/sundeck-cli"
chmod +x "$APP_BUNDLE/Contents/MacOS/SunDeckMacCompanion" "$APP_BUNDLE/Contents/MacOS/sundeck-cli"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>SunDeck</string>
  <key>CFBundleExecutable</key>
  <string>SunDeckMacCompanion</string>
  <key>CFBundleIdentifier</key>
  <string>com.sundeck.mac-companion</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>SunDeck</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSScreenCaptureUsageDescription</key>
  <string>SunDeck checks screen recording readiness alongside Sunshine for remote desktop streaming.</string>
</dict>
</plist>
PLIST

if [[ -n "${APPLE_DEVELOPER_IDENTITY:-}" ]]; then
  echo "==> Signing SunDeck.app with Developer ID: $APPLE_DEVELOPER_IDENTITY"
  codesign --force --options runtime --timestamp --sign "$APPLE_DEVELOPER_IDENTITY" \
    --identifier "com.sundeck.cli" \
    "$APP_BUNDLE/Contents/MacOS/sundeck-cli"
  codesign --force --options runtime --timestamp --sign "$APPLE_DEVELOPER_IDENTITY" \
    --identifier "com.sundeck.mac-companion" \
    "$APP_BUNDLE"
else
  LOCAL_SIGN_IDENTITY="${SUNDECK_LOCAL_SIGN_IDENTITY:-}"
  if [[ -z "$LOCAL_SIGN_IDENTITY" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q '"SunDeck Local Dev"'; then
    LOCAL_SIGN_IDENTITY="SunDeck Local Dev"
  fi

  if [[ -n "$LOCAL_SIGN_IDENTITY" ]]; then
    echo "==> Signing SunDeck.app with local identity: $LOCAL_SIGN_IDENTITY"
    codesign --force --sign "$LOCAL_SIGN_IDENTITY" \
      --identifier "com.sundeck.cli" \
      "$APP_BUNDLE/Contents/MacOS/sundeck-cli"
    codesign --force --sign "$LOCAL_SIGN_IDENTITY" \
      --identifier "com.sundeck.mac-companion" \
      "$APP_BUNDLE"
  else
    echo "==> Ad-hoc signing SunDeck.app (binding Info.plist and bundle identifier com.sundeck.mac-companion)"
    codesign --force --sign - \
      --identifier "com.sundeck.cli" \
      "$APP_BUNDLE/Contents/MacOS/sundeck-cli"
    codesign --force --sign - \
      --identifier "com.sundeck.mac-companion" \
      "$APP_BUNDLE"
    echo "    Note: Ad-hoc signatures change CDHash on every rebuild, which resets macOS TCC grants."
    echo "    To keep Accessibility/Screen Recording permissions across local rebuilds, create a"
    echo "    self-signed Code Signing certificate named \"SunDeck Local Dev\" in Keychain Access"
    echo "    (or pass SUNDECK_LOCAL_SIGN_IDENTITY / APPLE_DEVELOPER_IDENTITY)."
  fi
fi

echo "==> Verifying bundle signature"
codesign --verify --deep --strict "$APP_BUNDLE"

if [[ "$CREATE_DMG" -eq 1 ]]; then
  DMG_PATH="$DIST_DIR/SunDeck-macOS.dmg"
  rm -f "$DMG_PATH"
  echo "==> Creating DMG at $DMG_PATH"
  hdiutil create -volname "SunDeck" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$DMG_PATH"
  if [[ -n "${APPLE_NOTARY_PROFILE:-}" && -n "${APPLE_DEVELOPER_IDENTITY:-}" ]]; then
    echo "==> Submitting DMG for Apple Notarization (profile: $APPLE_NOTARY_PROFILE)"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$APPLE_NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  fi
fi

if pgrep -f "$APP_BUNDLE/Contents/MacOS/SunDeckMacCompanion" >/dev/null 2>&1; then
  echo "WARNING: An older SunDeckMacCompanion process is still running from $APP_BUNDLE."
  echo "         Quit the running SunDeck instance before running 'open \"$APP_BUNDLE\"' so macOS launches the updated build."
fi

echo "==> macOS build complete: $APP_BUNDLE"
