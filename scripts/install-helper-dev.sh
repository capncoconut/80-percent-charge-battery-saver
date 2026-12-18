#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Please run with sudo: sudo $0" >&2
    exit 1
fi

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
HELPER_SRC="$ROOT_DIR/dist/80Percent.app/Contents/MacOS/EightyPercentHelper"
HELPER_DST="/Library/PrivilegedHelperTools/com.eightypercent.helper"
PLIST_DST="/Library/LaunchDaemons/com.eightypercent.helper.plist"

if [[ ! -x "$HELPER_SRC" ]]; then
    echo "Helper binary not found at $HELPER_SRC. Run ./scripts/build-app.sh first." >&2
    exit 1
fi

echo "==> Installing privileged helper to $HELPER_DST..."
mkdir -p /Library/PrivilegedHelperTools
cp "$HELPER_SRC" "$HELPER_DST"
chown root:wheel "$HELPER_DST"
chmod 755 "$HELPER_DST"

cat > "$PLIST_DST" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.eightypercent.helper</string>
    <key>ProgramArguments</key>
    <array>
        <string>/Library/PrivilegedHelperTools/com.eightypercent.helper</string>
    </array>
    <key>MachServices</key>
    <dict>
        <key>com.eightypercent.helper</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

chown root:wheel "$PLIST_DST"
chmod 644 "$PLIST_DST"

echo "==> Reloading launchd daemon..."
launchctl bootout system/com.eightypercent.helper 2>/dev/null || true
launchctl bootstrap system "$PLIST_DST"

echo "==> Helper daemon installed and running as root!"
