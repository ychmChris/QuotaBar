<div align="center">
  <img src="Resources/AppIcon.png" alt="QuotaBar App Icon" width="128" height="128" />
  <h1>QuotaBar</h1>
  <p>A lightweight native macOS menu bar utility (Swift 6 + SwiftUI) for real-time <strong>Codex</strong> multi-account quota monitoring, one-click Codex Desktop account switching, local <strong>Token Usage &amp; API Value</strong> analytics, optional <strong>Antigravity / Gemini</strong> tracking, and <strong>Bark</strong> iPhone push alerts.</p>

  <p>
    <strong>English</strong> · <a href="README_CN.md">简体中文</a>
  </p>

  <p>
    <a href="https://github.com/ychmChris/QuotaBar/releases"><img src="https://img.shields.io/github/v/release/ychmChris/QuotaBar?include_prereleases&label=Release" alt="Release" /></a>
    <a href="https://github.com/ychmChris/QuotaBar/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ychmChris/QuotaBar/CI?label=CI" alt="CI" /></a>
    <img src="https://img.shields.io/badge/platform-macOS%2014%2B%20(Universal)-000000?logo=apple" alt="macOS 14+ Universal" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" />
  </p>
</div>

---

## Features

- **Multi-Account Codex Monitoring & Smart Ordering**
  - Connects directly to the bundled Codex Desktop `codex app-server` (JSON-RPC 2.0 `account/rateLimits/read` & `account/read`), with automatic fallback to `~/.codex/auth.json` (`wham/usage`) and offline `~/.codex/sessions/**/*.jsonl` logs.
  - Manage multiple Codex accounts in parallel using isolated `CODEX_HOME` directories (`cli_auth_credentials_store = "file"`, `0700`/`0600` permissions) without overwriting your main desktop sign-in.
  - **Active Account Highlight & Auto-Sort**: The currently logged-in Codex Desktop account is prominently highlighted in blue and automatically pinned to the top, while spare accounts are sorted by highest remaining `5h` (then `7d`) quota. Inline-rename or drag-to-reorder accounts anytime in **Settings → Accounts**.
- **One-Click Codex Desktop Switcher & Smart Recommendations**
  - **Smart Switch Banner**: When your active account hits `0%` or falls below your warning threshold, QuotaBar automatically surfaces a one-click banner recommending the healthiest spare account.
  - **All-Depleted Recovery Banner**: If every account is depleted, the popover displays a live countdown to whichever account will reset earliest.
  - Clicking **Switch** safely snapshots your original desktop account on first switch, gracefully quits `Codex.app`, syncs back any rotated `refresh_token`, atomically swaps `~/.codex/auth.json` (`chmod 600`), and relaunches `Codex.app`.
- **Live Countdowns, Trend Sparklines & Burn-Rate ETA**
  - Reset countdowns and relative timestamps tick live while the popover is open (`TimelineView`).
  - Lightweight local history tracking (`~/.quotabar/quota-history.json`) renders crisp Retina trend sparklines and reset-aware exhaustion ETA warnings when your current pace will deplete quota before the window resets.
- **Codex Token Usage & API Value Dashboard**
  - One-line summary strip in the popover (`Today / 7d / ≈ API Value`) expands into a full local analytics dashboard scanned incrementally from `~/.codex/sessions/**/*.jsonl` (zero double-counting across multi-day sessions, cached for millisecond refreshes).
  - View **Today / 7d / 30d / All** totals, uncached input vs. prompt-cache hits vs. output (including reasoning tokens), cache hit rate, interactive 7-day daily bar chart, **Top-5 Project & Model rankings**, and estimated equivalent OpenAI API value & cache savings.
  - Adapts compact units automatically (**K / M / B** in English, **万 / 亿** in Simplified Chinese).
- **Customizable `5h / 7d` Menu Bar Bars**
  - Supports **Follow Active Codex Account** (auto-tracks whichever account is signed in to Codex Desktop), explicit per-account pinning (**📌** on any card), or Overview mode: top bar tracks **5h**, bottom bar tracks **7d**, with high-contrast green / orange / red colors and a distinct `0%` depleted alert dot.
  - Supports Dual Bars, Bars + Percentages, Lowest %, and Icon Only styles.
- **Privacy-First & Native macOS Craft**
  - Account emails are masked by default (`a***@gmail.com`) — switchable to Full or Hidden for screen sharing.
  - Bilingual UI (**English & 简体中文**), auto-following macOS language or switchable live in Settings.
  - Native SwiftUI (`LSUIElement`, no Dock icon), Universal Binary (`arm64` + `x86_64`), Launch at Login (`SMAppService`), wake-from-sleep refresh, silent background polling, HTTP 429 backoff, and in-app GitHub Releases update checks.
- **Real-Time iPhone Alerts via Bark (Free, No $99 Developer Account Needed)**
  - Sends threshold warnings, iOS **Time-Sensitive** depleted alerts (automatically listing spare Codex accounts with available quota), reset recovery notifications, and one-click manual quota summaries to your iPhone via [Bark](https://apps.apple.com/app/bark-customed-notifications/id1403753865).
- **Antigravity / Gemini Support (Optional)**
  - Supports `agy usage --json` (automatically forwarding macOS System Proxy settings) with fallback to Gemini CLI `~/.gemini/oauth_creds.json`.

---

## Installation

### Option 1: Download Prebuilt Universal App (Recommended)

1. Download the latest `QuotaBar-v*-macOS-universal.zip` from [GitHub Releases](https://github.com/ychmChris/QuotaBar/releases).
2. Unzip and drag `QuotaBar.app` into `/Applications/`.
3. Because this open-source build uses ad-hoc code signing (not Apple notarized), clear the macOS quarantine attribute before first launch:

```bash
xattr -cr /Applications/QuotaBar.app
open /Applications/QuotaBar.app
```

### Option 2: Build from Source

Requires **macOS 14+** and **Xcode 16+ / Swift 6**.

```bash
git clone https://github.com/ychmChris/QuotaBar.git
cd QuotaBar

# Run all unit tests
swift test

# Build Universal Binary (.app bundle, arm64 + x86_64)
chmod +x scripts/build_app.sh
./scripts/build_app.sh --universal

# Install and launch
cp -R dist/QuotaBar.app /Applications/
open /Applications/QuotaBar.app
```

> For quick local development on your current architecture, omit `--universal` (`./scripts/build_app.sh`) or open the package directly in Xcode via `open Package.swift`.

---

## Quick Setup

1. **Add Extra Codex Accounts**: Open **Settings → Accounts**, enter an alias (e.g., `Work`), and click **Create & Sign In** (or **Import Current** to clone `~/.codex/auth.json`). Click any account name or pencil icon to rename it, or drag rows to reorder.
2. **Menu Bar Display**: By default, the menu bar follows your active Codex account (`5h` top / `7d` bottom). Click **📌** on any other card to pin a specific account, or switch modes in **Settings → General**.
3. **Inspect Token Usage**: Click the bottom **Tokens** bar (or top-bar chart icon) to view daily charts, project/model rankings, cache hit rates, and equivalent API cost.
4. **Enable iPhone Alerts (Bark)**: Install **Bark** from the iOS App Store, copy your push URL (`https://api.day.app/<Key>/`), paste it in **Settings → Alerts**, and click **Send Test Push**.

---

## Architecture

```text
QuotaBar/
├── Package.swift
├── Resources/
│   ├── AppIcon.png                      # 1024x1024 macOS Squircle icon
│   └── AppIcon.icns                     # 10-size Retina icon bundle
├── scripts/
│   ├── build_app.sh                     # Release & Universal Binary packager
│   └── generate_icns.swift              # Squircle mask & ICNS generator
├── Sources/
│   ├── QuotaCore/                       # Pure Swift core library (32 unit tests)
│   │   ├── Models/QuotaModels.swift
│   │   ├── Providers/                   # Codex app-server, auth/logs, token scanner & pricing, switcher, Antigravity/Gemini
│   │   └── Utilities/                   # QuotaHistoryTracker, BarkPushClient, UpdateChecker, Localization, ProxyDetector
│   └── QuotaBarApp/                     # Native SwiftUI MenuBarExtra app (Popover, TokenUsageView, Settings)
└── Tests/
    └── QuotaCoreTests/                  # Swift Testing test suite
```

---

## Security & Privacy

- **Local-first**: No third-party analytics or backend servers. Network calls go solely to official provider endpoints, GitHub Releases API (for update checks), and your self-configured Bark endpoint.
- **Credential isolation**: Bark URLs and optional OAuth secrets are stored in **macOS Keychain**. Isolated Codex profile directories use `0700` permissions, and `auth.json`, history, and token cache files use `0600`.
- See [SECURITY.md](SECURITY.md) for full details.

## Disclaimer

QuotaBar is an independent open-source utility and is not affiliated with or endorsed by OpenAI or Google. Quota reads rely on local CLI/desktop interfaces that may change across upstream releases. Equivalent API costs are estimates based on published reference pricing for informational purposes only.

## License

[MIT](LICENSE)
