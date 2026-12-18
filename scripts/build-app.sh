#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/80Percent.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
DAEMONS_DIR="$CONTENTS_DIR/Library/LaunchDaemons"
IDENTITY="${CODESIGN_IDENTITY:--}"
EXTRA_ARGS=()
if [[ -n "${SWIFT_BUILD_ARGS:-}" ]]; then
    # shellcheck disable=SC2206
    EXTRA_ARGS=(${SWIFT_BUILD_ARGS})
fi

echo "==> Building release binaries..."
swift build --package-path "$ROOT_DIR" -c release "${EXTRA_ARGS[@]}"

BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release "${EXTRA_ARGS[@]}" --show-bin-path)"

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR" "$DAEMONS_DIR"

cp "$ROOT_DIR/Packaging/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$BIN_DIR/EightyPercentApp" "$MACOS_DIR/EightyPercentApp"
cp "$BIN_DIR/EightyPercentHelper" "$MACOS_DIR/EightyPercentHelper"
cp "$ROOT_DIR/Packaging/com.eightypercent.helper.plist" "$DAEMONS_DIR/com.eightypercent.helper.plist"

if [[ -f "$ROOT_DIR/Packaging/AppIcon.icns" ]]; then
    cp "$ROOT_DIR/Packaging/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
elif [[ -x "$ROOT_DIR/scripts/generate-icon.swift" ]]; then
    echo "==> Generating AppIcon.icns..."
    swift "$ROOT_DIR/scripts/generate-icon.swift" "$RESOURCES_DIR/AppIcon.icns"
fi

chmod 755 "$MACOS_DIR/EightyPercentApp" "$MACOS_DIR/EightyPercentHelper"

echo "==> Signing bundle with identity: $IDENTITY"
if [[ "$IDENTITY" == "-" ]]; then
    codesign --force --sign - --identifier com.eightypercent.helper "$MACOS_DIR/EightyPercentHelper"
    codesign --force --sign - --identifier com.eightypercent.app --entitlements "$ROOT_DIR/Packaging/EightyPercent.entitlements" "$APP_BUNDLE"
else
    codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier com.eightypercent.helper "$MACOS_DIR/EightyPercentHelper"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" --identifier com.eightypercent.app --entitlements "$ROOT_DIR/Packaging/EightyPercent.entitlements" "$APP_BUNDLE"
fi

echo "==> Verifying signature..."
codesign --verify --deep --strict "$APP_BUNDLE"

echo "==> Done! Launch with: open \"$APP_BUNDLE\""
