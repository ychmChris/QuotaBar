# Contributing to QuotaBar

Contributions, bug reports, and new provider implementations are warmly welcome!

## Development Setup

Requirements: **macOS 14+** and **Xcode 16+ / Swift 6**.

```bash
git clone https://github.com/ychmChris/QuotaBar.git
cd QuotaBar

# Run unit tests
swift test

# Build & sign local .app bundle
./scripts/build_app.sh
open dist/QuotaBar.app
```

You can also open `Package.swift` directly in Xcode.

## Adding a New Quota Provider

1. Add a new case to `ProviderID` in `Sources/QuotaCore/Models/QuotaModels.swift`.
2. Implement `QuotaProvider` in `Sources/QuotaCore/Providers/` using injectable `HTTPClient` / `SubprocessRunner` protocols so all parsing and fallback logic is unit-testable without live credentials.
3. Add unit tests under `Tests/QuotaCoreTests/` using `Swift Testing` (`@Suite` / `@Test`), ensuring tests are deterministic across both English and Chinese macOS locales.
4. Keep UI strings bilingual via `L10n.text("中文", en: "English")`.

## Pull Request Checklist

- [ ] `swift test` passes locally with zero Swift 6 concurrency warnings.
- [ ] No hardcoded personal paths, real tokens, or `._*` metadata files.
- [ ] Both `en` and `zh-Hans` strings added for any new UI text.
