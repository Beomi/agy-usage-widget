# Agy Usage Viewer

Minimal native macOS widget app displaying Antigravity (`agy`) / Gemini remaining usage quota with **1-minute automatic updates**, zero external dependencies, and ultra-low resource usage (**< 50 MB RAM**, **< 5% CPU**).

## Features

- **Three Native Surfaces**:
  1. **Menu Bar Widget (`NSStatusItem`)**: Always-on circular gauge + tabular remaining percentage (`e.g. 83%`), refreshed every **60 seconds**. Popover views are lazily instantiated on click and released on close.
  2. **Floating Desktop Widget (`NSPanel`)**: Optional translucent HUD panel (`232×116pt`) with **live 60-second updates** on your desktop (bypasses macOS WidgetKit's 15–30 minute timeline budget).
  3. **macOS WidgetKit Extension (`AgyUsageWidgetExtension.appex`)**: Native `.systemSmall` and `.systemMedium` widgets for Desktop & Notification Center backed by an App Group atomic snapshot (`quota_snapshot.json`).
- **Dual Authentication Modes**:
  1. **Computer Auth Mode (Read-Only)**: Automatically discovers local credentials from:
     - `~/.gemini/antigravity-cli/antigravity-oauth-token` (JSON, Base64 JSON, or Protobuf)
     - `~/.gemini/oauth_creds.json` (Gemini CLI)
     - `~/Library/Application Support/Antigravity/User/globalStorage/state.vscdb` / `~/.config/Antigravity IDE/User/globalStorage/state.vscdb` (`antigravityUnifiedStateSync.oauthToken`)
     - `~/.config/gcloud/application_default_credentials.json` (gcloud ADC)
     - Optional opt-in macOS Keychain lookup (`service: "gemini"`, `account: "antigravity"`)
  2. **Independent Google OAuth 2.0 (PKCE) Flow**:
     - Enter a Google Cloud OAuth Desktop Client ID (or import `client_secret.json`) in **Settings → Google OAuth**.
     - Authenticates via `127.0.0.1:<ephemeral-port>` loopback server with `S256` PKCE and stores tokens securely in the app's own macOS Keychain entry (`com.beomi.AgyUsageWidget.oauth`).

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

Requirements: macOS 14.0+, Xcode 15+ (tested on macOS 27.2 / Xcode 27.2), `xcodegen`.

```bash
# Run unit tests
make test

# Build Release .app + .appex (ad-hoc signed by default)
make build

# Build, Apple-sign (auto-detects Developer ID or Apple Development cert), and package DMG + ZIP + SHA256SUMS
make dmg

# Publish to GitHub Releases via gh CLI
gh release create v1.0.0 \
  dist/AgyUsageWidget-1.0.0-arm64.dmg \
  dist/AgyUsageWidget-1.0.0-arm64.zip \
  dist/SHA256SUMS.txt \
  --title "Agy Usage v1.0.0" \
  --generate-notes

# Launch locally built app
make run

# Measure live RAM and CPU over a 65-second cycle (including 60s refresh tick)
make bench
```

The built bundle is written to `build/Release/AgyUsageWidget.app`, and distributable release artifacts are written to `dist/`.

## Verified Resource Footprint & Checks

- **Unit Tests (`swift test --disable-sandbox`)**: 16/16 passing (`OAuthAndPKCETests`, `ProtobufAndCredentialTests`, `QuotaAPIParsingTests`, `SnapshotAndMonitorTests`).
- **Release Build & Signature (`./scripts/build.sh`)**: Builds `AgyUsageWidget.app` + embedded `AgyUsageWidgetExtension.appex`, ad-hoc signed and verified with `codesign --verify --deep --strict`.
- **65-Second Live Benchmark (`./scripts/measure_resources.sh`, 13 samples across 60s refresh cycle)**:
  - **Peak Physical Memory Footprint** (`footprint`, matching Activity Monitor): **18.00 MB** (Avg **17.08 MB**, target `< 50.00 MB`)
  - **Average CPU**: **0.00%** (Peak **0.00%**, target `< 5.00%`)
  - *Note*: `ps -o rss` reports ~69.70 MB on macOS because it includes ~52 MB of clean shared dyld cache frameworks (`AppKit`, `SwiftUI`, `WidgetKit`) shared across all macOS GUI apps.
