#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Building Skydive.app / Skydive.dmg requires macOS (run locally on your Mac or via GitHub Actions macos-15)." >&2
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

APP_NAME="${APP_NAME:-Skydive}"
SCHEME="${SCHEME:-Skydive}"
VERSION="${VERSION:-1.0.0}"
BUILD_DIR="${BUILD_DIR:-$ROOT_DIR/build}"
DIST_DIR="${DIST_DIR:-$ROOT_DIR/dist}"
ARCHIVE_PATH="$BUILD_DIR/$APP_NAME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
APP_BUNDLE="$EXPORT_DIR/$APP_NAME.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"

DEVELOPER_ID_APP="${DEVELOPER_ID_APP:-}"
DEVELOPMENT_TEAM="${DEVELOPMENT_TEAM:-}"
NOTARY_KEYCHAIN_PROFILE="${NOTARY_KEYCHAIN_PROFILE:-}"

rm -rf "$BUILD_DIR" "$DIST_DIR"
mkdir -p "$BUILD_DIR" "$EXPORT_DIR" "$DIST_DIR"

echo "==> Generating Skydive.xcodeproj with XcodeGen..."
xcodegen generate

echo "==> Running SkydiveCore unit tests..."
swift test

echo "==> Archiving Release universal build (arm64 + x86_64)..."
XCODEBUILD_ARGS=(
  -project "${APP_NAME}.xcodeproj"
  -scheme "$SCHEME"
  -configuration Release
  -archivePath "$ARCHIVE_PATH"
  MARKETING_VERSION="$VERSION"
  ENABLE_HARDENED_RUNTIME=YES
)

if [[ -n "$DEVELOPER_ID_APP" ]]; then
  XCODEBUILD_ARGS+=(
    CODE_SIGN_STYLE=Manual
    CODE_SIGN_IDENTITY="$DEVELOPER_ID_APP"
    OTHER_CODE_SIGN_FLAGS="--timestamp"
  )
  if [[ -n "$DEVELOPMENT_TEAM" ]]; then
    XCODEBUILD_ARGS+=(DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
  fi
else
  echo "Note: DEVELOPER_ID_APP not set. Signing ad-hoc for direct local Mac installation."
  XCODEBUILD_ARGS+=(
    CODE_SIGN_IDENTITY="-"
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGNING_ALLOWED=YES
  )
fi

xcodebuild archive "${XCODEBUILD_ARGS[@]}"

cp -R "$ARCHIVE_PATH/Products/Applications/${APP_NAME}.app" "$APP_BUNDLE"

if [[ -n "$DEVELOPER_ID_APP" ]]; then
  echo "==> Verifying app bundle signature..."
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
else
  # Ad-hoc sign with entitlements so macOS TCC preserves Accessibility/Screen Recording permissions cleanly
  codesign --force --deep --sign - --entitlements "$ROOT_DIR/App/Skydive.entitlements" "$APP_BUNDLE"
fi

echo "==> Creating drag-to-Applications DMG..."
if command -v create-dmg >/dev/null 2>&1; then
  create-dmg \
    --volname "$APP_NAME" \
    --window-pos 200 120 \
    --window-size 600 400 \
    --icon-size 100 \
    --icon "${APP_NAME}.app" 175 190 \
    --hide-extension "${APP_NAME}.app" \
    --app-drop-link 425 190 \
    --no-internet-enable \
    "$DMG_PATH" \
    "$APP_BUNDLE"
else
  STAGING_DIR="$BUILD_DIR/dmg-staging"
  mkdir -p "$STAGING_DIR"
  cp -R "$APP_BUNDLE" "$STAGING_DIR/"
  ln -s /Applications "$STAGING_DIR/Applications"
  hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov -format UDZO \
    "$DMG_PATH"
fi

if [[ -n "$DEVELOPER_ID_APP" ]]; then
  echo "==> Signing DMG..."
  codesign --force --timestamp --sign "$DEVELOPER_ID_APP" "$DMG_PATH"
  codesign --verify --verbose=2 "$DMG_PATH"

  if [[ -n "$NOTARY_KEYCHAIN_PROFILE" ]]; then
    echo "==> Notarizing DMG (keychain profile: $NOTARY_KEYCHAIN_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
  elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
    echo "==> Notarizing DMG..."
    xcrun notarytool submit "$DMG_PATH" \
      --apple-id "$APPLE_ID" \
      --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_SPECIFIC_PASSWORD" \
      --wait
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
  fi
fi

shasum -a 256 "$DMG_PATH" | tee "${DMG_PATH}.sha256"
echo "==> Built installer: $DMG_PATH"
