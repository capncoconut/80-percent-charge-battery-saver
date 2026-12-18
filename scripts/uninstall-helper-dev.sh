#!/usr/bin/env bash
set -euo pipefail

if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
    echo "Please run with sudo: sudo $0" >&2
    exit 1
fi

echo "==> Unloading and removing com.eightypercent.helper..."
launchctl bootout system/com.eightypercent.helper 2>/dev/null || true
rm -f /Library/LaunchDaemons/com.eightypercent.helper.plist
rm -f /Library/PrivilegedHelperTools/com.eightypercent.helper

echo "==> Helper daemon removed."
