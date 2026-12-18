#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_NAME="80Percent"
VERSION="${APP_VERSION:-1.0.0}"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"
DMG_PATH="$DIST_DIR/${APP_NAME}-${VERSION}.dmg"

if [[ "${SKIP_APP_BUILD:-0}" != "1" ]] || [[ ! -d "$APP_BUNDLE" ]]; then
    "$ROOT_DIR/scripts/build-app.sh"
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/eightypercent-dmg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> Staging DMG contents..."
cp -R "$APP_BUNDLE" "$STAGING_DIR/${APP_NAME}.app"
ln -s /Applications "$STAGING_DIR/Applications"

rm -f "$DMG_PATH"

echo "==> Creating compressed disk image $DMG_PATH..."
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$DMG_PATH"

if [[ -n "${CODESIGN_IDENTITY:-}" && "${CODESIGN_IDENTITY}" != "-" ]]; then
    echo "==> Signing DMG with identity: $CODESIGN_IDENTITY"
    codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG_PATH"
fi

echo "==> Verifying DMG integrity..."
hdiutil verify "$DMG_PATH"

echo "==> Done! Installer DMG ready at: $DMG_PATH"
