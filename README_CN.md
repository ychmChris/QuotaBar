<div align="center">
  <img src="Resources/AppIcon.png" alt="QuotaBar App Icon" width="128" height="128" />
  <h1>QuotaBar</h1>
  <p>轻量级原生 macOS 菜单栏工具（Swift 6 + SwiftUI），实时监测多账号 <strong>Codex</strong> 与 <strong>Antigravity / Gemini</strong> 额度，支持一键无损切换 Codex 桌面端账号、本地 <strong>Token 消耗与折合 API 价值统计</strong>，以及 <strong>Bark</strong> iPhone 手机推送提醒。</p>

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

- **多账号 Codex 并行监测、高亮与智能排序**
  - 主账号自动直连 Codex 桌面端内置 `codex app-server`（JSON-RPC 2.0 `account/rateLimits/read` & `account/read`），并自动兜底 `~/.codex/auth.json` 与 `~/.codex/sessions/**/*.jsonl` 本地会话日志。
  - 在「设置 → Codex 多账号」中创建独立 `CODEX_HOME` 隔离账号（`cli_auth_credentials_store = "file"`，权限 `0700`/`0600`），浏览器一键登录互不覆盖，支持随时自定义名称与**拖拽排序**。
  - **当前登录蓝卡高亮 + 自动置顶**：正在使用的 Codex 桌面端账号以醒目蓝色卡片（`● 当前登录` + 左侧高亮竖条）置顶展示，其余账号自动按 `5h`（次优先 `7d`）剩余额度从高到低排序。
- **一键无损切号、耗尽推荐与最快恢复倒计时**
  - **智能推荐切号条**：当前登录账号 `5h` 额度耗尽或跌破预警阈值时，弹窗顶部自动弹出快捷切换条，推荐余量最充裕的备用号，一键秒切。
  - **全耗尽最快恢复提示**：当所有账号均已耗尽（`0%`）时，顶部自动汇总并实时倒计时提示「最快哪个账号、多久后重置」。
  - 点击 **「切换账号」** 自动完成：首次无损归档原主账号凭证 → 温和退出 `Codex.app` 并回写最新轮换 `refresh_token` → 原子替换 `~/.codex/auth.json`（`chmod 600`）→ 自动重启 `Codex.app`。
- **实时倒计时、趋势折线图与耗尽速率预测（Burn Rate / ETA）**
  - 弹窗展开期间通过 `TimelineView` 自动推进重置倒计时与更新时间。
  - 本地轻量记录近期剩余额度轨迹（`~/.quotabar/quota-history.json`），在额度条旁渲染 Retina 微缩趋势折线图，并自动识别窗口重置边界、估算按当前消耗速率是否会在重置前提前耗尽。
- **Codex Token 消耗与等效 API 价值统计面板**
  - 弹窗底部常驻一行摘要（`今日 / 7天 / 折合 API 费用`），点开即可进入完整本地分析面板（后台增量扫描 `~/.codex/sessions/**/*.jsonl`，跨午夜精准按天分摊、零重复计算，并缓存历史文件实现毫秒级刷新）。
  - 支持 **今日 / 7 天 / 30 天 / 全部** 切换，展示总消耗（中文自动使用 **万 / 亿** 单位）、**缓存命中率 & 缓存省钱估算**、新输入/缓存命中/输出（含推理 Token）拆分、交互式近 7 天柱状图，以及 **按项目 / 按模型 Top 5 消耗排行**与等效 OpenAI API 费用估算。
- **自定义菜单栏 `5h / 7d` 双进度条**
  - 支持 **「自动跟随当前登录账号」** 模式（切号或外部重登自动联动），也可点击任意卡片右上角 **图钉图标（`📌`）** 固定指定账号：上行 `5h` 窗口、下行 `7d` 周期，支持绿/橙/红三色语义与 `0%` 耗尽红点警示。
- **隐私保护、双语界面与原生打磨**
  - 账号邮箱默认隐私脱敏（如 `a***@gmail.com`），可在设置中切换完整显示或完全隐藏。
  - 原生支持 **简体中文 / English** 双语（跟随系统或设置中实时切换）；Universal Binary（兼容 Apple Silicon 与 Intel Mac），支持开机自启（`SMAppService`）、休眠唤醒刷新、静默后台轮询、429 退避与应用内 GitHub Releases 更新检查。
- **iPhone 实时推送提醒（Bark，零苹果开发者账号成本）**
  - 接入免费开源的 iPhone **Bark** App：低额度预警、严重/耗尽时效性通知（可穿透专注模式并自动列出可用备用账号）、窗口重置恢复提醒，以及顶部一键推送实时摘要到手机。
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

# 运行单元测试（32 项）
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
- **凭证安全**：Bark 链接与可选 OAuth Secret 存储在 **macOS Keychain**；隔离账号目录权限为 `0700`，凭证文件、本地历史与 Token 统计缓存权限为 `0600`。
- 详见 [SECURITY.md](SECURITY.md)。

## 免责声明

QuotaBar 为独立开源工具，与 OpenAI 或 Google 无官方关联。额度读取依赖本地客户端/CLI 接口，可能随上游更新变化；面板中的折合 API 费用按公开参考单价估算，仅供参考。

## License

[MIT](LICENSE)
