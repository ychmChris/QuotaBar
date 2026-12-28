<div align="center">
  <img src="Resources/AppIcon.png" alt="QuotaBar App Icon" width="128" height="128" />
  <h1>QuotaBar</h1>
  <p>轻量级原生 macOS 菜单栏工具（Swift 6 + SwiftUI），实时监测多账号 <strong>Codex</strong> 与 <strong>Antigravity / Gemini</strong> 额度，支持一键切换 Codex 桌面端账号与 iPhone 手机推送提醒。</p>

  <p>
    <img src="https://img.shields.io/badge/platform-macOS%2014%2B-000000?logo=apple" alt="macOS 14+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white" alt="Swift 6" />
    <img src="https://img.shields.io/badge/UI-SwiftUI%20MenuBarExtra-0A84FF" alt="SwiftUI" />
    <img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" />
  </p>
</div>

---

## 核心功能

- **多账号 Codex 并行监测**
  - 主账号自动直连 Codex 桌面端内置 `codex app-server`（JSON-RPC 2.0 `account/rateLimits/read` & `account/read`），同时兼容 `~/.codex/auth.json` 与 `~/.codex/sessions/**/*.jsonl` 本地会话日志兜底。
  - 支持在「设置 → Codex 多账号」中创建任意数量的隔离 `CODEX_HOME` 账号（独立 `cli_auth_credentials_store = "file"`，浏览器一键登录，互不覆盖），并支持随时**自定义账号别名**。
- **一键切换 Codex 桌面端账号**
  - 当前账号 5h 额度耗尽时，在菜单栏点击其他有余量账号卡片右下角的 **「切换账号」**：
    1. 自动无损归档原主账号凭证；
    2. 温和退出 `Codex.app` 并回写最新轮换的 `refresh_token`；
    3. 原子替换 `~/.codex/auth.json`（`chmod 600`）并自动重启 `Codex.app`；
    4. 自动联动将新账号固定到顶部菜单栏显示。
- **自定义菜单栏 `5h / 7d` 双进度条**
  - 支持在弹窗卡片右上角点 **图钉（`📌`）** 或在设置中选择要固定到顶部菜单栏的账号：上方显示 **5h 窗口**，下方显示 **7d 周额度**；支持双进度条、进度条 + 百分比、最低剩余、仅图标四种样式。
- **隐私脱敏与原生体验**
  - 账号邮箱默认隐私脱敏（仅展示首字符与 `@域名`，如 `a***@gmail.com`），可在设置中切换完整显示或完全隐藏。
  - 纯原生 SwiftUI（Release 二进制约 1.5 MB），无 Dock 图标（`LSUIElement`），支持开机自启（`SMAppService`）、休眠唤醒自动刷新、429 指数退避、内置演示预览模式（Demo）。
- **iPhone 实时推送提醒（Bark）**
  - 无需 Apple 开发者账号即可接入免费的 **Bark** App：低额度预警（≤ 20%）、严重/耗尽时效性提醒（≤ 5% / 0%，可穿透 iOS 专注模式并自动提示可用备用账号）、窗口重置恢复提醒，以及一键推送实时摘要到手机。
- **Antigravity / Gemini 支持（可选）**
  - 支持调用 `agy usage --json`（自动透传 macOS 系统代理）或回退读取 Gemini CLI `~/.gemini/oauth_creds.json`。

---

## 安装与构建

### 环境要求
- macOS 14.0 (Sonoma) 或更高版本
- Xcode 16+ / Swift 6 工具链

### 本地编译并安装到「应用程序」
```bash
git clone https://github.com/<你的用户名>/QuotaBar.git
cd QuotaBar

# 运行单元测试
swift test

# 编译 Release 并组装签名 QuotaBar.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# 安装到 /Applications 并启动
cp -R dist/QuotaBar.app /Applications/
open /Applications/QuotaBar.app
```

> **提示**：也可直接执行 `open Package.swift` 在 Xcode 中打开开发与调试。发布新版本时，推送 `v*` Git Tag（例如 `git tag v0.1.0 && git push origin v0.1.0`）将由 GitHub Actions 自动构建并发布 `.zip` 到 Releases。

---

## 快速配置指南

1. **多账号 Codex**：点开菜单栏 → 右上角齿轮 → **「Codex 多账号」** → 输入备注名并点 **「创建并浏览器登录」**（或点击「导入当前凭证」）。点击账号名旁的铅笔图标可随时改名。
2. **自定义菜单栏显示的账号**：点击弹窗中任意卡片右上角的 **图钉图标（`📌`）**，顶部菜单栏立即切换为该账号的 `5h`（上）/ `7d`（下）双条进度条。
3. **接入 iPhone 推送（Bark）**：在 iPhone App Store 安装免费开源的 **Bark** → 复制推送链接（如 `https://api.day.app/你的Key/`）→ 在 **「设置 → 通知」** 中开启 Bark 并粘贴 → 点「发送测试推送」验证。

---

## 项目结构

```text
QuotaBar/
├── Package.swift
├── Resources/
│   ├── AppIcon.png                      # 1024×1024 macOS Squircle 图标
│   └── AppIcon.icns                     # 10 尺寸 Retina 图标集
├── scripts/
│   ├── build_app.sh                     # 编译 Release 并打包签名 dist/QuotaBar.app
│   └── generate_icns.swift              # Squircle 裁切与 .icns 生成脚本
├── Sources/
│   ├── QuotaCore/                       # 纯 Swift 核心层（可独立单测）
│   │   ├── Models/QuotaModels.swift
│   │   ├── Providers/
│   │   │   ├── CodexAuthReader.swift
│   │   │   ├── CodexSessionParser.swift
│   │   │   ├── CodexAppServerClient.swift
│   │   │   ├── CodexProfileManager.swift
│   │   │   ├── CodexAccountSwitcher.swift
│   │   │   ├── CodexQuotaProvider.swift
│   │   │   ├── AntigravityQuotaProvider.swift
│   │   │   ├── GeminiAuthReader.swift
│   │   │   └── GeminiQuotaProvider.swift
│   │   └── Utilities/
│   │       ├── BarkPushClient.swift
│   │       ├── DirectoryWatcher.swift
│   │       ├── SubprocessRunner.swift
│   │       └── TimeFormatting.swift
│   └── QuotaBarApp/                     # SwiftUI 菜单栏应用
│       ├── QuotaBarApp.swift
│       ├── State/
│       └── Views/
└── Tests/
    └── QuotaCoreTests/                  # Swift Testing 单元测试（25 个用例）
```

---

## 隐私与安全说明

- **纯本地运行**：除官方服务商额度查询与你主动配置的 Bark 推送外，不向任何第三方服务器发送数据。
- **凭证保护**：Bark 推送链接与可选 OAuth Secret 存储在 **macOS Keychain**；多账号 Codex 隔离目录权限为 `0700`，`auth.json` 权限为 `0600`。
- **免责声明**：本项目为个人效率工具，与 OpenAI 或 Google 无任何官方隶属关系。部分额度查询依赖上游 CLI / 客户端本地协议，接口结构可能随官方版本更新而变化。

## License

[MIT](LICENSE)
