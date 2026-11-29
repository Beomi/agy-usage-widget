# Agy Usage Viewer

Minimal native macOS widget app displaying Antigravity (`agy`) remaining usage quota via the official **`agy` CLI** (`agy -p '/usage' --output-format json`), with zero external dependencies and ultra-low resource usage.

## Features

- **Official `agy` CLI Integration (Zero Internal API Calls, Zero Token Scraping)**:
  - Runs the locally installed official `agy` binary via `agy -p '/usage' --output-format json` (`num_turns: 0`, `total_tokens: 0`).
  - Does **not** read or extract OAuth tokens from `~/.gemini`, Keychain, or IDE databases, and does **not** call private `v1internal` endpoints directly.
  - Auto-detects `agy` in `~/.local/bin/agy`, `/opt/homebrew/bin/agy`, `/usr/local/bin/agy`, `/usr/bin/agy`, or `PATH` (with optional custom path override in Settings).
- **Three Native Surfaces**:
  1. **Menu Bar Widget (`NSStatusItem`)**: Always-on dual circular gauge (5h & Weekly) + tabular remaining percentages, refreshed on your chosen interval (default **5 minutes**, or **Manual**). Popover views are lazily instantiated on click and released on close.
  2. **Floating Desktop Widget (`NSPanel`)**: Optional translucent HUD panel (`232×116pt`) on your desktop.
  3. **macOS WidgetKit Extension (`AgyUsageWidgetExtension.appex`)**: Native `.systemSmall` and `.systemMedium` widgets for Desktop & Notification Center backed by an App Group atomic snapshot (`quota_snapshot.json`).

## Prerequisites

- Official [Google Antigravity CLI (`agy`)](https://antigravity.google) installed and signed in on your Mac.
- Verify in Terminal:
  ```bash
  agy -p '/usage' --output-format json
  ```

## Install from GitHub Release (DMG)

1. Download `AgyUsageWidget-<version>-arm64.dmg` (or `.zip`) from the GitHub Releases page.
2. Open the DMG and drag `AgyUsageWidget.app` into `Applications`.
3. **First launch on another Mac (if Gatekeeper warns)**:
   - Builds signed with a personal `Apple Development` certificate are not Apple-notarized. If macOS Gatekeeper blocks opening an un-notarized download from GitHub, clear the quarantine attribute or use **System Settings → Privacy & Security → Open Anyway**:
     ```bash
     xattr -cr /Applications/AgyUsageWidget.app
     ```
   - *(If you have a paid `Developer ID Application` certificate and notarization keychain profile, pass `SIGN_IDENTITY="Developer ID Application: ..."` and `NOTARY_PROFILE="<profile>"` when running `make dmg`.)*

## Build, Sign & Publish DMG

Requirements: macOS 14.0+, Xcode 15+, `xcodegen`.

```bash
# Run unit tests
make test

# Build Release .app + .appex (ad-hoc signed by default)
make build

# Build, Apple-sign (auto-detects Developer ID or Apple Development cert), and package DMG + ZIP + SHA256SUMS
make dmg

# Launch locally built app
make run
```

The built bundle is written to `build/Release/AgyUsageWidget.app`, and distributable release artifacts are written to `dist/`.
