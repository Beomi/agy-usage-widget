#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "==> Generating Xcode project via XcodeGen..."
xcodegen generate

echo "==> Building Release bundle..."
xcodebuild \
  -project AgyUsageWidget.xcodeproj \
  -scheme AgyUsageWidget \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  build

mkdir -p build/Release
rm -rf build/Release/AgyUsageWidget.app
ditto build/DerivedData/Build/Products/Release/AgyUsageWidget.app build/Release/AgyUsageWidget.app

APP_PATH="build/Release/AgyUsageWidget.app"
APPEX_PATH="$APP_PATH/Contents/PlugIns/AgyUsageWidgetExtension.appex"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  APP_ENTITLEMENTS="Config/MainApp.entitlements"
  APPEX_ENTITLEMENTS="Config/WidgetExtension.entitlements"
  SIGN_ARGS=(--force --sign "-")
  echo "==> Signing with ad-hoc identity (-)..."
else
  APP_ENTITLEMENTS="Config/MainApp-Signed.entitlements"
  APPEX_ENTITLEMENTS="Config/WidgetExtension-Signed.entitlements"
  SIGN_ARGS=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
  echo "==> Signing with Apple identity: $SIGN_IDENTITY"
fi

if [[ -d "$APPEX_PATH" ]]; then
  echo "==> Signing WidgetKit extension..."
  codesign "${SIGN_ARGS[@]}" --entitlements "$APPEX_ENTITLEMENTS" "$APPEX_PATH"
fi

echo "==> Signing main app..."
codesign "${SIGN_ARGS[@]}" --entitlements "$APP_ENTITLEMENTS" "$APP_PATH"

echo "==> Verifying code signature..."
codesign --verify --deep --strict "$APP_PATH"
codesign -dv --verbose=2 "$APP_PATH" 2>&1 | grep -E "Identifier=|Format=|Authority=|TeamIdentifier=|Timestamp=|Runtime Version|flags=" || true

echo "==> Build succeeded: $APP_PATH"
