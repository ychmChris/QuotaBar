# Changelog

All notable changes to **QuotaBar** are documented in this file.

## [0.2.0] - 2026-12-28

### Added
- **Bilingual UI (`en` + `zh-Hans`)**: Automatic system language detection plus live language switching in Settings → General.
- **In-App Update Checker**: Checks GitHub Releases API (throttled to once every 24h) with a manual "Check for Updates" button and non-intrusive update pill in the popover.
- **Universal Binary Releases**: `scripts/build_app.sh --universal --zip` and GitHub Actions release workflow now ship Universal macOS builds (`arm64` + `x86_64`) with SHA-256 checksums.
- **Bark iPhone Push Notifications**: Threshold warnings, iOS Time-Sensitive depleted alerts with spare Codex account hints, reset recovery notifications, and one-click manual summary push (Keychain-backed URL storage).
- **One-Click Codex Desktop Account Switcher**: Lossless first-switch promotion of the default desktop account, graceful `Codex.app` restart, rotated `refresh_token` sync-back, and automatic menu bar re-pinning.
- **Custom Account Pinning & Renaming**: Pin any account to show `5h` (top) and `7d` (bottom) bars in the menu bar; inline rename any Codex account.
- **Default Email Privacy Masking**: Masks account emails (`a***@domain.com`) by default with Full/Hidden options.
- **Native macOS App Icon**: Custom Liquid Glass dual-bar squircle icon (`AppIcon.icns`, 10 Retina sizes).

## [0.1.0] - 2026-12-28

### Added
- Initial native Swift 6 + SwiftUI macOS `MenuBarExtra` application (`QuotaCore` + `QuotaBarApp`).
- Codex Desktop `app-server` JSON-RPC + `~/.codex/auth.json` + `~/.codex/sessions/*.jsonl` fallback.
- Antigravity `agy usage --json` (with macOS System Proxy forwarding) and Gemini CLI OAuth fallback.
- macOS local notifications, Launch at Login (`SMAppService`), wake refresh, and Demo Preview mode.
