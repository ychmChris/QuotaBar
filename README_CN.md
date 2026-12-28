<div align="center">
  <img src="Resources/AppIcon.png" alt="QuotaBar App Icon" width="128" height="128" />
  <h1>QuotaBar</h1>
  <p>轻量级原生 macOS 菜单栏工具（Swift 6 + SwiftUI），实时监测多账号 <strong>Codex</strong> 与 <strong>Antigravity / Gemini</strong> 额度，支持一键切换 Codex 桌面端账号与 <strong>Bark</strong> iPhone 手机推送提醒。</p>

  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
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

## 核心功能

- **多账号 Codex 并行监测**
  - 主账号自动直连 Codex 桌面端内置 `codex app-server`（JSON-RPC 2.0 `account/rateLimits/read` & `account/read`），并自动兜底 `~/.codex/auth.json` 与 `~/.codex/sessions/**/*.jsonl` 本地会话日志。
  - 在「设置 → Codex 多账号」中创建独立 `CODEX_HOME` 隔离账号（`cli_auth_credentials_store = "file"`，权限 `0700`/`0600`），浏览器一键登录且互不覆盖，支持随时自定义账号名称。
- **一键切换 Codex 桌面端账号**
  - 当前账号 5h 额度耗尽时，在菜单栏点击其他有余量账号右下角的 **「切换账号」**：
    1. 首次切换前自动无损归档原主账号凭证，绝不丢失；
    2. 温和退出 `Codex.app` 并回写最新轮换的 `refresh_token`；
    3. 原子替换 `~/.codex/auth.json`（`chmod 600`）并自动重启 `Codex.app`；
    4. 自动联动将该账号固定到顶部菜单栏显示。
- **自定义菜单栏 `5h / 7d` 双进度条**
  - 点击弹窗内任意卡片右上角的 **图钉图标（`📌`）**，即可将对应账号固定到菜单栏：上行展示 **5h 窗口**，下行展示 **7d 周期**，支持绿/橙/红状态着色与 `0%` 耗尽红点警示。
- **隐私保护、双语界面与原生打磨**
  - 账号邮箱默认隐私脱敏（如 `a***@gmail.com`），可在设置中切换完整显示或完全隐藏。
  - 原生支持 **简体中文 / English** 双语（默认跟随系统，也可在设置中实时切换）。
  - Universal Binary（同时兼容 Apple Silicon 与 Intel Mac），支持开机自启（`SMAppService`）、休眠唤醒刷新、429 退避与应用内 GitHub Releases 更新检查。
- **iPhone 实时推送提醒（Bark，零苹果开发者账号成本）**
  - 接入免费开源的 iPhone **Bark** App：低额度预警、严重/耗尽时效性通知（可穿透专注模式并自动提示可用备用账号）、窗口重置恢复提醒，以及顶部一键推送实时摘要到手机。
- **Antigravity / Gemini 支持（可选）**
  - 支持 `agy usage --json`（自动读取并透传 macOS 系统代理），以及 Gemini CLI `~/.gemini/oauth_creds.json` 兜底。

---

## 安装与使用

### 方式一：直接下载通用安装包（推荐）

1. 前往 [GitHub Releases](https://github.com/ychmChris/QuotaBar/releases) 下载最新版 `QuotaBar-v*-macOS-universal.zip`。
2. 解压并将 `QuotaBar.app` 拖入 `/Applications/`。
3. 由于个人开源版未购买 Apple 公证证书，首次打开前请在终端执行一行放行命令消除系统隔离标记：

```bash
xattr -cr /Applications/QuotaBar.app
open /Applications/QuotaBar.app
```

### 方式二：源码编译

环境要求：**macOS 14+**、**Xcode 16+ / Swift 6**。

```bash
git clone https://github.com/ychmChris/QuotaBar.git
cd QuotaBar

# 运行单元测试
swift test

# 编译通用架构（arm64 + x86_64）并打包 QuotaBar.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh --universal

# 安装并运行
cp -R dist/QuotaBar.app /Applications/
open /Applications/QuotaBar.app
```

---

## 隐私与安全

- **纯本地运行**：除官方服务商额度接口、GitHub Releases 检查更新与你主动配置的 Bark 推送外，不向任何第三方发送数据。
- **凭证安全**：Bark 链接与可选 OAuth Secret 存储在 **macOS Keychain**；隔离账号目录权限为 `0700`，凭证文件权限为 `0600`。
- 详见 [SECURITY.md](SECURITY.md)。

## License

[MIT](LICENSE)
