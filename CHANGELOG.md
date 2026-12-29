# Changelog

All notable changes to **QuotaBar** are documented in this file.

## [0.3.0] - 2026-12-30

### Added
- **Codex Token Usage Analytics Dashboard**:
  - High-performance incremental local scanner (`CodexTokenUsageScanner`) aggregating `~/.codex/sessions/**/*.jsonl` and isolated profile sessions with per-file size/mtime caching (`~/.quotabar/token-usage-cache.json`) and zero double-counting across multi-day rollouts.
  - Popover one-line summary strip (`Today / 7d / ≈ API Value`) plus full interactive dashboard supporting **Today / 7d / 30d / All** ranges, uncached input / cached input / output (including reasoning tokens) breakdown, prompt cache hit rate, interactive 7-day daily bar chart, and recent sessions list.
  - **Project & Model Usage Rankings + API Equivalent Value**: Tabbed Top-5 breakdown by project directory and model (accurately handling mid-session model switches) with published OpenAI API rate estimates (honoring prompt-cache discounts) and estimated cache savings.
  - Localized compact token units: **万 / 亿** in Simplified Chinese and **K / M / B** in English.
- **Smart Spare-Account Switch & All-Depleted Fastest Recovery Banner**:
  - Automatically suggests a one-click switch to the healthiest spare Codex account when the active account drops to/below the warning threshold or hits `0%`.
  - When all Codex accounts are depleted (`0%`), displays a live-ticking countdown pointing to whichever account will reset earliest.
- **Prominent Active Account Highlight & Auto-Sort**:
  - Distinct blue-tinted card styling (`● Active` / `● 当前登录` badge, leading accent strip, glowing border, solid icon badge) so the currently signed-in Codex Desktop account stands out immediately in both Light and Dark modes, synced on every popover open.
  - Smart sorting pins the active logged-in account to the top and orders spare accounts by highest remaining `5h` (then `7d`) quota; Settings → Accounts supports drag-and-drop manual reordering.
- **Menu Bar "Follow Active Account" Mode**:
  - New `Follow Active Codex Account (5h / 7d)` menu bar target automatically tracks whichever account is currently logged in to Codex Desktop.
- **Live Ticking Countdowns, Mini Sparklines & Burn-Rate ETA**:
  - `TimelineView` refreshes reset countdowns and relative timestamps automatically while the popover is open.
  - Local history tracker (`QuotaHistoryTracker`) renders compact Retina trend sparklines and reset-aware consumption pace / exhaustion ETA warnings (`before reset` alerts).

### Fixed
- Eliminated top-right refresh button jitter/wobble on macOS by replacing `.rotationEffect` + `.repeatForever` with a fixed-frame native `ProgressView`, adding silent background refresh mode, deduplicating concurrent fetches, and removing spurious `.attrib` file-watcher triggers.
- Simplified `loadDemoSnapshots()` expressions in `QuotaStore.swift` to fix Swift 6.0 CI type-checker timeouts on GitHub Actions `macos-15` runners.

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
