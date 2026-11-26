#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

VERSION="${VERSION:-$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Config/App-Info.plist 2>/dev/null || echo "1.0.0")}"
ARCH="${ARCH:-arm64}"

resolve_signing_identity() {
  if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    echo "$SIGN_IDENTITY"
    return 0
  fi

  local dev_id
  dev_id="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
  if [[ -n "$dev_id" ]]; then
    echo "$dev_id"
    return 0
  fi

  local apple_dev
  apple_dev="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1 || true)"
  if [[ -n "$apple_dev" ]]; then
    echo "$apple_dev"
    return 0
  fi

  if [[ "${ALLOW_ADHOC:-0}" == "1" ]]; then
    echo "-"
    return 0
  fi

  echo "ERROR: No 'Developer ID Application' or 'Apple Development' signing identity found in Keychain." >&2
  echo "Sign in with your Apple ID in Xcode Settings -> Accounts, or pass SIGN_IDENTITY=... / ALLOW_ADHOC=1." >&2
  exit 1
}

SIGN_IDENTITY="$(resolve_signing_identity)"
export SIGN_IDENTITY

echo "==> Packaging AgyUsageWidget v${VERSION} (${ARCH}) with identity: ${SIGN_IDENTITY}"
./scripts/build.sh

APP_PATH="build/Release/AgyUsageWidget.app"
APP_BIN="$APP_PATH/Contents/MacOS/AgyUsageWidget"

echo "==> Smoke-testing signed binary under macOS AMFI..."
"$APP_BIN" --benchmark-seconds 2 >/dev/null 2>&1

DIST_DIR="$ROOT_DIR/dist"
STAGING_DIR="$DIST_DIR/dmg-staging"
DMG_NAME="AgyUsageWidget-${VERSION}-${ARCH}.dmg"
ZIP_NAME="AgyUsageWidget-${VERSION}-${ARCH}.zip"
DMG_PATH="$DIST_DIR/$DMG_NAME"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

rm -rf "$STAGING_DIR" "$DMG_PATH" "$ZIP_PATH" "$DIST_DIR/SHA256SUMS.txt"
mkdir -p "$STAGING_DIR"

ditto "$APP_PATH" "$STAGING_DIR/AgyUsageWidget.app"
ln -s /Applications "$STAGING_DIR/Applications"

echo "==> Creating compressed DMG: $DMG_PATH"
hdiutil create \
  -volname "Agy Usage" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  -imagekey zlib-level=9 \
  "$DMG_PATH"

rm -rf "$STAGING_DIR"

if [[ "$SIGN_IDENTITY" != "-" ]]; then
  echo "==> Signing DMG..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  if [[ "$SIGN_IDENTITY" == Developer\ ID\ Application:* ]]; then
    echo "==> Submitting DMG for Apple notarization (profile: $NOTARY_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
  else
    echo "==> Skipping notarization: NOTARY_PROFILE requires a 'Developer ID Application' certificate (current: $SIGN_IDENTITY)."
  fi
fi

echo "==> Creating ZIP archive: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> Generating SHA256SUMS.txt..."
(cd "$DIST_DIR" && shasum -a 256 "$DMG_NAME" "$ZIP_NAME" > SHA256SUMS.txt)

echo ""
echo "==> Release artifacts ready in $DIST_DIR:"
ls -lh "$DMG_PATH" "$ZIP_PATH" "$DIST_DIR/SHA256SUMS.txt"
echo ""
cat "$DIST_DIR/SHA256SUMS.txt"
echo ""
echo "==> To publish to GitHub Releases:"
echo "    gh release create v${VERSION} dist/${DMG_NAME} dist/${ZIP_NAME} dist/SHA256SUMS.txt --title \"Agy Usage v${VERSION}\" --generate-notes"
