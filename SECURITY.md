# Security Policy

## Local-First & Credential Handling

QuotaBar is designed to inspect local AI CLI/desktop quotas with minimal privileges and full transparency:

- **Zero Telemetry / Zero Third-Party Backend**: QuotaBar never sends tokens, emails, or usage metrics to any third-party analytics or relay server. Network calls only contact:
  - Official provider endpoints (`chatgpt.com`, `cloudcode-pa.googleapis.com`, `oauth2.googleapis.com`)
  - GitHub public Releases API (`api.github.com/repos/ychmChris/QuotaBar/releases/latest`) for optional update checks
  - Your explicitly configured Bark server (only when Bark push is enabled by you)
- **Keychain Storage**: Bark push URLs/keys and optional Gemini OAuth client secrets are stored in the native **macOS Keychain** (`kSecClassGenericPassword`), never in plaintext `UserDefaults`.
- **Isolated Multi-Account Permissions**:
  - Additional Codex profiles created by QuotaBar live under `~/.quotabar/codex-profiles/` with `0700` directory permissions.
  - Credential files (`auth.json`) written or synced during login/switching are strictly set to `0600` (owner read/write only).
- **Email Masking by Default**: Account emails are masked in the UI by default (`a***@domain.com`) to reduce accidental exposure during screen sharing or screenshots.

## Reporting a Vulnerability

If you discover a security issue (such as unintended credential leakage, command injection, or unsafe file permissions), please do **not** open a public issue with sensitive details. Instead:

1. Use GitHub's private **Security Advisories** ("Report a vulnerability") tab on https://github.com/ychmChris/QuotaBar/security, or
2. Contact the maintainer directly with reproduction steps so we can fix and release a patch promptly.
