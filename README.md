# 80Percent — macOS Battery Charge Limiter & Auto Low Power Mode

A native Swift 6 / SwiftUI macOS menu bar utility designed to extend MacBook battery longevity by keeping charge capped around **80%** and automatically switching macOS into **Low Power Mode** at **20%**.

## Features

- **Battery Charge Limit (Default 80%):** Configurable `60%–95%` cap in 5% increments.
  - **macOS 26+ (Apple Silicon):** Uses Apple's native `PowerUIAgent` subsystem (`com.apple.smartcharging.topoffprotection` + `com.apple.smartcharging.defaultschanged`), avoiding blocked legacy SMC keys.
  - **macOS 14–25 (Fallback):** Supports legacy `AppleSMC` charge-control keys (`BCLM`, `CHTE`, `CH0B`/`CH0C`).
- **Top Up to 100% Once:** One-click temporary override for travel or long battery sessions. Automatically restores your configured limit once charge reaches `>= 99%`, when the charger is unplugged, or if cancelled.
- **Automatic Low Power Mode (Default 20%):**
  - Automatically activates macOS Low Power Mode (`pmset -a lowpowermode 1`) when on battery power at or below your threshold (configurable `10%–35%`).
  - Automatically disables Low Power Mode when plugged into AC power or once battery recovers to `threshold + 5%` (hysteresis prevents rapid toggling).
  - Respects manual user toggles: never turns off Low Power Mode you enabled manually, and won't fight you if you manually turn it off while low.
- **Live Battery Telemetry:** Menu bar percentage and status indicator with popover readouts for Battery Health `%`, Cycle Count, and Temperature `°C`.
- **Native macOS Menu Bar UX:** Runs cleanly in the menu bar (`LSUIElement = true`, no Dock icon), auto-opens its popover on launch/re-launch, and falls back to a floating top-right panel if your menu bar is full behind a MacBook Pro notch.

## Installation

### Option 1: Download the DMG Installer
1. Download `80Percent-1.0.0.dmg` from the [Latest GitHub Release](https://github.com/capncoconut/80-percent-charge-battery-saver/releases/latest).
2. Open the `.dmg` and drag **80Percent.app** into **Applications**.
3. Open **80Percent** from `/Applications`.
   > **Note:** Because the app is currently ad-hoc signed (not notarized with a paid Apple Developer ID), macOS Gatekeeper may warn on first launch. Right-click **80Percent.app** → **Open** (or allow it in *System Settings → Privacy & Security*), or remove quarantine with `xattr -dr com.apple.quarantine /Applications/80Percent.app`.

### Option 2: Build from Source
Requires macOS 14+ and Swift 6 / Xcode command-line tools.

```bash
# Run unit tests (policy engine state machine)
swift test

# Build and sign dist/80Percent.app (ad-hoc by default, or pass CODESIGN_IDENTITY)
./scripts/build-app.sh

# Package dist/80Percent-1.0.0.dmg (80Percent.app + Applications shortcut)
./scripts/build-dmg.sh
```

## Privileged Helper Setup

Both setting system charge limits and toggling Low Power Mode (`pmset`) require root privileges via the embedded `com.eightypercent.helper` XPC LaunchDaemon:

1. **In-App (`SMAppService`):** Open **80Percent** from the menu bar, click **Install Helper**, approve **80Percent** in *System Settings → General → Login Items & Extensions*, then click **Retry**.
2. **Local Dev Script (no signing certificate needed):**
   ```bash
   sudo ./scripts/install-helper-dev.sh
   ```
   To remove the helper daemon:
   ```bash
   sudo ./scripts/uninstall-helper-dev.sh
   ```

## Architecture

- **`EightyPercentCore`**: Pure-Swift models, configuration, XPC protocol, and deterministic `BatteryPolicyEngine` state machine (covered by `EightyPercentCoreTests`).
- **`EightyPercentSystem`**: `IOKit.ps` + `AppleSmartBattery` monitor, `PowerUIAgentBackend`, `SMCChargeBackend`, and `pmset` Low Power Mode controller.
- **`EightyPercentHelper`**: Root Mach XPC LaunchDaemon with `SecCode` client validation and serialized hardware execution.
- **`EightyPercentApp`**: AppKit `NSStatusItem` / `NSPopover` + SwiftUI popover UI.

## License

Licensed under the **GNU General Public License v3.0 (GPL-3.0)** — a strong copyleft license. See [LICENSE](LICENSE) for full terms.
