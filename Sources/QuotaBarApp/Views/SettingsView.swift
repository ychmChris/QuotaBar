import AppKit
import SwiftUI
import QuotaCore

struct SettingsView: View {
    let store: QuotaStore

    @State private var newAccountName = ""
    @State private var newAccountHomePath = ""
    @State private var formError: String?

    var body: some View {
        @Bindable var settings = store.settings
        let lang = settings.resolvedLanguage

        TabView {
            codexAccountsTab(settings: settings, lang: lang)
                .tabItem {
                    Label(L10n.text("Codex 多账号", en: "Accounts", language: lang), systemImage: "person.2")
                }

            providersTab(settings: settings, lang: lang)
                .tabItem {
                    Label(L10n.text("数据源", en: "Providers", language: lang), systemImage: "externaldrive.connected.to.line.below")
                }

            generalTab(settings: settings, lang: lang)
                .tabItem {
                    Label(L10n.text("通用", en: "General", language: lang), systemImage: "gearshape")
                }

            notificationsTab(settings: settings, lang: lang)
                .tabItem {
                    Label(L10n.text("通知", en: "Alerts", language: lang), systemImage: "bell.badge")
                }
        }
        .frame(width: 630, height: 520)
        .padding(16)
    }

    // MARK: - Codex Multi-Account Tab

    @ViewBuilder
    private func codexAccountsTab(settings: AppSettings, lang: ResolvedLanguage) -> some View {
        @Bindable var bindable = settings
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(
                "每个新增 Codex 账号使用独立的 CODEX_HOME 目录（文件凭证隔离），通过浏览器登录后单独监测额度，不会覆盖 Codex 桌面端当前登录的主账号。",
                en: "Each extra Codex account uses an isolated CODEX_HOME directory with file-based credentials, monitoring quotas in parallel without overwriting your Codex Desktop sign-in.",
                language: lang
            ))
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack {
                Toggle(
                    L10n.text("当前登录账号自动置顶，其余按 5h 余量排序", en: "Pin active account to top & sort others by 5h quota", language: lang),
                    isOn: $bindable.smartSortAccounts
                )
                .toggleStyle(.checkbox)
                .font(.caption)

                Spacer()

                Text(L10n.text("支持拖拽调整顺序", en: "Drag rows to reorder", language: lang))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let message = store.accountActionMessage {
                HStack(spacing: 6) {
                    if store.loggingInAccountID != nil {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: store.accountActionIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(store.accountActionIsError ? .red : .green)
                    }
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(store.accountActionIsError ? .red : .primary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill((store.accountActionIsError ? Color.red : Color.accentColor).opacity(0.09))
                )
            }

            List {
                ForEach(settings.codexAccounts) { profile in
                    CodexAccountRowView(
                        profile: profile,
                        state: store.state(for: profile.id),
                        emailDisplayMode: settings.emailDisplayMode,
                        lang: lang,
                        isActiveDesktopAccount: store.activeCodexAccountID == profile.id,
                        isLoggingIn: store.loggingInAccountID == profile.id,
                        disableLoginActions: store.loggingInAccountID != nil,
                        onToggle: { enabled in
                            var copy = profile
                            copy.isEnabled = enabled
                            settings.updateCodexAccount(copy)
                            store.applyConfigurationChanges()
                        },
                        onRename: { newName in
                            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty, trimmed != profile.name else { return }
                            var copy = profile
                            copy.name = trimmed
                            settings.updateCodexAccount(copy)
                        },
                        onLogin: {
                            Task<Void, Never> { await store.loginCodexAccount(id: profile.id) }
                        },
                        onImportCurrentAuth: {
                            Task<Void, Never> { await store.importCurrentAuth(intoAccountID: profile.id) }
                        },
                        onRefresh: {
                            Task<Void, Never> { await store.refreshCodexAccount(id: profile.id) }
                        },
                        onRevealFolder: {
                            let url = profile.resolvedHomeURL
                            if FileManager.default.fileExists(atPath: url.path) {
                                NSWorkspace.shared.open(url)
                            }
                        },
                        onDelete: profile.isDefaultDesktop ? nil : {
                            settings.removeCodexAccount(id: profile.id)
                            store.applyConfigurationChanges()
                        }
                    )
                }
                .onMove { offsets, destination in
                    settings.moveCodexAccounts(from: offsets, to: destination)
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )

            GroupBox(L10n.text("添加新 Codex 账号", en: "Add Codex Account", language: lang)) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField(
                            L10n.text("备注名（如：工作号 / Plus 小号）", en: "Alias (e.g., Work / Backup Plus)", language: lang),
                            text: $newAccountName
                        )
                        .textFieldStyle(.roundedBorder)

                        TextField(
                            L10n.text("已有 CODEX_HOME 路径（留空自动隔离创建）", en: "Existing CODEX_HOME (leave empty to auto-create)", language: lang),
                            text: $newAccountHomePath
                        )
                        .textFieldStyle(.roundedBorder)
                    }

                    if let formError {
                        Text(formError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 8) {
                        Button(L10n.text("创建并浏览器登录", en: "Create & Sign In", language: lang)) {
                            addAccount(andLogin: true, lang: lang)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.loggingInAccountID != nil)

                        Button(L10n.text("仅添加到列表", en: "Add Only", language: lang)) {
                            addAccount(andLogin: false, lang: lang)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.loggingInAccountID != nil)

                        Spacer()

                        Text(L10n.text("目录默认存于 ~/.quotabar/codex-profiles/", en: "Stored in ~/.quotabar/codex-profiles/", language: lang))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.top, 4)
        .onAppear {
            store.refreshActiveCodexAccountID()
        }
    }

    private func addAccount(andLogin: Bool, lang: ResolvedLanguage) {
        formError = nil
        do {
            let created = try store.settings.addCodexAccount(
                name: newAccountName,
                customHomePath: newAccountHomePath
            )
            newAccountName = ""
            newAccountHomePath = ""
            store.applyConfigurationChanges()

            if andLogin {
                Task<Void, Never> { await store.loginCodexAccount(id: created.id) }
            }
        } catch {
            formError = L10n.text(
                "创建账号目录失败：\(error.localizedDescription)",
                en: "Failed to create profile directory: \(error.localizedDescription)",
                language: lang
            )
        }
    }

    // MARK: - General Tab

    @ViewBuilder
    private func generalTab(settings: AppSettings, lang: ResolvedLanguage) -> some View {
        @Bindable var bindable = settings
        Form {
            Section(L10n.text("显示与刷新", en: "Display & Refresh", language: lang)) {
                Picker(L10n.text("界面语言 / Language", en: "Language", language: lang), selection: $bindable.appLanguage) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(option.displayName(in: lang)).tag(option)
                    }
                }

                Picker(L10n.text("自动刷新间隔", en: "Refresh Interval", language: lang), selection: $bindable.refreshIntervalSeconds) {
                    Text(L10n.text("1 分钟", en: "1 min", language: lang)).tag(60)
                    Text(L10n.text("2 分钟", en: "2 min", language: lang)).tag(120)
                    Text(L10n.text("3 分钟（推荐）", en: "3 min (Recommended)", language: lang)).tag(180)
                    Text(L10n.text("5 分钟", en: "5 min", language: lang)).tag(300)
                    Text(L10n.text("10 分钟", en: "10 min", language: lang)).tag(600)
                }
                .onChange(of: bindable.refreshIntervalSeconds) { _, _ in
                    store.applyConfigurationChanges()
                }

                Picker(L10n.text("菜单栏显示账号", en: "Menu Bar Account", language: lang), selection: $bindable.menuBarTarget) {
                    Text(L10n.text("自动跟随当前登录账号（上5h / 下7d）", en: "Follow Active Codex Account (5h / 7d)", language: lang))
                        .tag(MenuBarTarget.activeCodexAccount)
                    ForEach(settings.codexAccounts) { profile in
                        Text(L10n.text(
                            "Codex · \(profile.name)（上5h / 下7d）",
                            en: "Codex · \(profile.name) (5h / 7d)",
                            language: lang
                        ))
                        .tag(MenuBarTarget.codexAccount(id: profile.id))
                    }
                    Text(L10n.text("Antigravity / Gemini（上5h / 下7d）", en: "Antigravity / Gemini (5h / 7d)", language: lang))
                        .tag(MenuBarTarget.gemini)
                    Text(L10n.text("双平台总览（上 Codex / 下 Gemini）", en: "Overview (Codex Top / Gemini Bottom)", language: lang))
                        .tag(MenuBarTarget.overview)
                }

                Picker(L10n.text("菜单栏样式", en: "Menu Bar Style", language: lang), selection: $bindable.menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }

                Picker(L10n.text("邮箱显示方式", en: "Email Privacy", language: lang), selection: $bindable.emailDisplayMode) {
                    ForEach(EmailDisplayMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle(
                    L10n.text("在卡片中显示用量趋势折线图与耗尽预测", en: "Show usage sparklines & burn-rate ETA", language: lang),
                    isOn: $bindable.showSparklines
                )
            }

            Section(L10n.text("行为与系统", en: "Behavior & System", language: lang)) {
                Toggle(
                    L10n.text("切换 Codex 账号时自动重启 Codex 桌面端", en: "Auto-restart Codex Desktop on account switch", language: lang),
                    isOn: $bindable.autoRestartCodexOnSwitch
                )

                Toggle(
                    L10n.text("切换账号后自动在菜单栏显示该账号", en: "Pin switched account to menu bar automatically", language: lang),
                    isOn: $bindable.pinSwitchedAccountToMenuBar
                )

                Toggle(L10n.text("开机自动启动", en: "Launch at Login", language: lang), isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { settings.launchAtLogin = $0 }
                ))
                .disabled(!settings.isBundledApp)

                if let error = settings.launchAtLoginError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if !settings.isBundledApp {
                    Text(L10n.text(
                        "通过 `scripts/build_app.sh` 打包为 QuotaBar.app 运行后即可启用开机自启。",
                        en: "Run from the packaged QuotaBar.app bundle to enable Launch at Login.",
                        language: lang
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                Toggle(L10n.text("演示预览模式（使用模拟多账号数据）", en: "Demo Mode (Preview mock data)", language: lang), isOn: Binding(
                    get: { settings.demoMode },
                    set: { newValue in
                        if newValue != settings.demoMode {
                            store.toggleDemoMode()
                        }
                    }
                ))
            }

            Section(L10n.text("关于与更新", en: "About & Updates", language: lang)) {
                HStack {
                    Text("QuotaBar v\(settings.currentAppVersion)")
                        .font(.callout.weight(.medium))

                    Spacer()

                    if let update = store.availableUpdate {
                        Button(L10n.text("下载 \(update.tagName)", en: "Download \(update.tagName)", language: lang)) {
                            NSWorkspace.shared.open(update.htmlURL)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }

                    Button(store.isCheckingUpdates
                           ? L10n.text("检查中…", en: "Checking…", language: lang)
                           : L10n.text("检查更新", en: "Check for Updates", language: lang)) {
                        Task<Void, Never> { await store.checkForUpdates(manual: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isCheckingUpdates)

                    Button("GitHub") {
                        if let url = URL(string: "https://github.com/\(UpdateChecker.defaultRepository)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.callout)
                }

                if let status = store.updateStatusMessage {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(store.availableUpdate != nil ? Color.accentColor : .secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Providers Tab

    @ViewBuilder
    private func providersTab(settings: AppSettings, lang: ResolvedLanguage) -> some View {
        @Bindable var bindable = settings
        Form {
            Section(L10n.text("Codex（支持 Codex 桌面端 / 多账号）", en: "Codex (Desktop App / Multi-Account)", language: lang)) {
                Toggle(L10n.text("启用 Codex 监控", en: "Enable Codex Monitoring", language: lang), isOn: $bindable.codexEnabled)
                    .onChange(of: bindable.codexEnabled) { _, _ in
                        store.applyConfigurationChanges()
                    }

                Picker(L10n.text("采集模式", en: "Source Mode", language: lang), selection: $bindable.codexSourceMode) {
                    ForEach(CodexSourceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!bindable.codexEnabled)
                .onChange(of: bindable.codexSourceMode) { _, _ in
                    store.applyConfigurationChanges()
                }

                TextField(
                    L10n.text("codex 可执行路径（留空自动查找 Codex.app）", en: "codex binary path (blank = auto-detect Codex.app)", language: lang),
                    text: $bindable.codexCustomBinaryPath
                )
                .disabled(!bindable.codexEnabled)
                .onSubmit { store.applyConfigurationChanges() }
            }

            Section(L10n.text("Antigravity / Gemini（支持桌面端共享登录态）", en: "Antigravity / Gemini (Shared Desktop Login)", language: lang)) {
                Toggle(L10n.text("启用 Antigravity / Gemini 监控", en: "Enable Antigravity / Gemini Monitoring", language: lang), isOn: $bindable.geminiEnabled)
                    .onChange(of: bindable.geminiEnabled) { _, _ in
                        store.applyConfigurationChanges()
                    }

                Picker(L10n.text("采集模式", en: "Source Mode", language: lang), selection: $bindable.geminiSourceMode) {
                    ForEach(GeminiSourceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!bindable.geminiEnabled)
                .onChange(of: bindable.geminiSourceMode) { _, _ in
                    store.applyConfigurationChanges()
                }

                TextField(
                    L10n.text("agy 路径（留空自动查找 ~/.local/bin/agy）", en: "agy binary path (blank = ~/.local/bin/agy)", language: lang),
                    text: $bindable.agyCustomBinaryPath
                )
                .disabled(!bindable.geminiEnabled)
                .onSubmit { store.applyConfigurationChanges() }

                if bindable.geminiSourceMode != .antigravityCLI {
                    TextField(
                        L10n.text("Gemini CLI 目录（默认 ~/.gemini）", en: "Gemini CLI directory (default ~/.gemini)", language: lang),
                        text: $bindable.geminiCustomHomePath
                    )
                    .disabled(!bindable.geminiEnabled)
                    .onSubmit { store.applyConfigurationChanges() }
                }
            }

            Section(L10n.text("网络代理（供 agy / codex 子进程使用）", en: "Network Proxy (for agy / codex subprocesses)", language: lang)) {
                TextField(
                    L10n.text("代理地址（留空自动读取 macOS 系统代理，如 http://127.0.0.1:7890）", en: "Proxy URL (blank = auto-detect macOS System Proxy)", language: lang),
                    text: $bindable.customProxyURL
                )
                .onSubmit { store.applyConfigurationChanges() }

                if let detected = SystemProxyDetector.detectSystemProxy().summary {
                    Text(L10n.text(
                        "已自动检测到 macOS 系统代理：\(detected)",
                        en: "Detected macOS System Proxy: \(detected)",
                        language: lang
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text(L10n.text(
                        "当前未开启 macOS 系统代理（若使用 TUN 模式可直接留空）。",
                        en: "No macOS System Proxy detected (leave empty if using direct/TUN mode).",
                        language: lang
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button(L10n.text("应用并立即刷新", en: "Apply & Refresh Now", language: lang)) {
                        store.applyConfigurationChanges()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Notifications Tab

    @ViewBuilder
    private func notificationsTab(settings: AppSettings, lang: ResolvedLanguage) -> some View {
        @Bindable var bindable = settings
        Form {
            Section(L10n.text("iPhone 手机推送提醒（Bark）", en: "iPhone Push Notifications (Bark)", language: lang)) {
                Toggle(L10n.text("启用 Bark 手机推送", en: "Enable Bark iPhone Push", language: lang), isOn: $bindable.barkEnabled)

                SecureField(
                    L10n.text("Bark 推送链接（如 https://api.day.app/你的Key/）", en: "Bark URL or Device Key (e.g., https://api.day.app/<Key>/)", language: lang),
                    text: $bindable.barkURL
                )
                .disabled(!bindable.barkEnabled)

                Toggle(
                    L10n.text("严重不足 / 耗尽时使用 iOS 时效性通知（可穿透专注模式）", en: "Use iOS Time-Sensitive alerts for critical / 0% quota", language: lang),
                    isOn: $bindable.barkTimeSensitiveForCritical
                )
                .disabled(!bindable.barkEnabled)

                Picker(L10n.text("iPhone 提示音", en: "iPhone Alert Sound", language: lang), selection: $bindable.barkSound) {
                    Text(L10n.text("系统默认", en: "System Default", language: lang)).tag("")
                    Text(L10n.text("清脆铃声 (bell)", en: "Bell (bell)", language: lang)).tag("bell")
                    Text(L10n.text("玻璃清音 (glass)", en: "Glass (glass)", language: lang)).tag("glass")
                    Text(L10n.text("电报提示 (telegraph)", en: "Telegraph (telegraph)", language: lang)).tag("telegraph")
                    Text(L10n.text("柔和琴音 (minuet)", en: "Minuet (minuet)", language: lang)).tag("minuet")
                    Text(L10n.text("静音 (silence)", en: "Silent (silence)", language: lang)).tag("silence")
                }
                .disabled(!bindable.barkEnabled)

                HStack(spacing: 8) {
                    Button(store.isSendingBark
                           ? L10n.text("发送中…", en: "Sending…", language: lang)
                           : L10n.text("发送测试推送", en: "Send Test Push", language: lang)) {
                        Task<Void, Never> { await store.sendBarkTest() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!bindable.isBarkReady || store.isSendingBark)

                    Button(L10n.text("推送当前额度摘要", en: "Push Quota Summary", language: lang)) {
                        Task<Void, Never> { await store.sendBarkSummaryToPhone() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(!bindable.isBarkReady || store.isSendingBark)
                }

                if let msg = store.barkFeedbackMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(store.barkFeedbackIsError ? .red : .green)
                }

                Text(L10n.text(
                    "用法：在 iPhone App Store 免费安装 Bark，打开后复制页面顶部的推送链接粘贴到上方即可（链接安全存于 macOS Keychain）。",
                    en: "Install free Bark from the iOS App Store, copy your push URL, and paste it above (stored securely in macOS Keychain).",
                    language: lang
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section(L10n.text("预警触发规则（Mac 与 iPhone 共用）", en: "Alert Thresholds (Mac & iPhone)", language: lang)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.text("预警阈值（橙色）", en: "Warning Threshold (Orange)", language: lang))
                        Spacer()
                        Text(L10n.text("剩余 ≤ \(Int(bindable.warningThresholdPercent))%", en: "≤ \(Int(bindable.warningThresholdPercent))% left", language: lang))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $bindable.warningThresholdPercent, in: 10...50, step: 5)
                        .onChange(of: bindable.warningThresholdPercent) { _, newValue in
                            if bindable.criticalThresholdPercent > newValue {
                                bindable.criticalThresholdPercent = newValue
                            }
                        }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L10n.text("严重阈值（红色）", en: "Critical Threshold (Red)", language: lang))
                        Spacer()
                        Text(L10n.text("剩余 ≤ \(Int(bindable.criticalThresholdPercent))%", en: "≤ \(Int(bindable.criticalThresholdPercent))% left", language: lang))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $bindable.criticalThresholdPercent, in: 1...20, step: 1)
                        .onChange(of: bindable.criticalThresholdPercent) { _, newValue in
                            if bindable.warningThresholdPercent < newValue {
                                bindable.warningThresholdPercent = newValue
                            }
                        }
                }

                Toggle(
                    L10n.text("窗口重置恢复时推送提醒", en: "Notify when quota window resets", language: lang),
                    isOn: $bindable.notifyOnReset
                )
            }

            Section(L10n.text("macOS 本地通知", en: "macOS Local Notifications", language: lang)) {
                Toggle(L10n.text("启用 macOS 系统通知", en: "Enable macOS System Notifications", language: lang), isOn: $bindable.notificationsEnabled)
                    .onChange(of: bindable.notificationsEnabled) { _, enabled in
                        if enabled {
                            store.notifications.requestAuthorizationIfNeeded()
                        }
                    }

                HStack {
                    if !store.notifications.isSupported {
                        Text(L10n.text(
                            "需运行打包后的 QuotaBar.app 才能发送 macOS 系统通知。",
                            en: "Launch the packaged QuotaBar.app bundle to enable macOS notifications.",
                            language: lang
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L10n.text("发送 Mac 本地测试", en: "Send Local Test", language: lang)) {
                        store.notifications.sendTestNotification()
                    }
                    .disabled(!store.notifications.isSupported || !bindable.notificationsEnabled)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CodexAccountRowView: View {
    let profile: CodexAccountProfile
    let state: ProviderLoadState
    let emailDisplayMode: EmailDisplayMode
    let lang: ResolvedLanguage
    let isActiveDesktopAccount: Bool
    let isLoggingIn: Bool
    let disableLoginActions: Bool
    let onToggle: (Bool) -> Void
    let onRename: (String) -> Void
    let onLogin: () -> Void
    let onImportCurrentAuth: () -> Void
    let onRefresh: () -> Void
    let onRevealFolder: () -> Void
    let onDelete: (() -> Void)?

    @State private var isEditingName = false
    @State private var draftName = ""
    @FocusState private var isNameFieldFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.tertiary)
                .help(L10n.text("按住拖拽调整顺序", en: "Drag to reorder", language: lang))

            Toggle("", isOn: Binding(
                get: { profile.isEnabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if isEditingName {
                        TextField(L10n.text("输入账号名称", en: "Account name", language: lang), text: $draftName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .frame(maxWidth: 160)
                            .focused($isNameFieldFocused)
                            .onSubmit { commitRename() }

                        Button(L10n.text("保存", en: "Save", language: lang)) {
                            commitRename()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                        Button(L10n.text("取消", en: "Cancel", language: lang)) {
                            isEditingName = false
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    } else {
                        Text(profile.name)
                            .font(.system(size: 12.5, weight: .semibold))
                            .onTapGesture { startEditing() }

                        Button(action: startEditing) {
                            Image(systemName: "pencil")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.text("自定义账号名称", en: "Rename account", language: lang))

                        if isActiveDesktopAccount {
                            HStack(spacing: 3.5) {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 4.5, height: 4.5)
                                Text(L10n.text("当前登录", en: "Active", language: lang))
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.blue.gradient))
                            .foregroundStyle(.white)
                        }

                        if profile.isDefaultDesktop {
                            badge(L10n.text("桌面端默认", en: "Desktop Default", language: lang), color: .teal)
                        } else if CodexProfileManager.hasAuthFile(for: profile) || state.snapshot != nil {
                            badge(L10n.text("已登录", en: "Signed In", language: lang), color: .green)
                        } else {
                            badge(L10n.text("待登录", en: "Sign-In Needed", language: lang), color: .orange)
                        }

                        if let plan = state.snapshot?.account.planName {
                            badge(plan, color: .blue)
                        }
                    }
                }

                HStack(spacing: 6) {
                    if let email = EmailPrivacyFormatter.format(
                        state.snapshot?.account.email,
                        mode: emailDisplayMode
                    ) {
                        Text(email)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(profile.homePath.isEmpty ? "~/.codex" : profile.homePath)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            if !profile.isDefaultDesktop {
                Button(isLoggingIn
                       ? L10n.text("登录中…", en: "Signing in…", language: lang)
                       : (CodexProfileManager.hasAuthFile(for: profile)
                          ? L10n.text("重登", en: "Re-login", language: lang)
                          : L10n.text("浏览器登录", en: "Sign In", language: lang))) {
                    onLogin()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(disableLoginActions)

                Button(L10n.text("导入当前凭证", en: "Import Current", language: lang)) {
                    onImportCurrentAuth()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help(L10n.text(
                    "复制当前 Codex 桌面端的 ~/.codex/auth.json 到此隔离目录（无需 codex 命令）",
                    en: "Copy active ~/.codex/auth.json into this isolated folder",
                    language: lang
                ))
                .disabled(disableLoginActions)
            }

            Button(action: onRevealFolder) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help(L10n.text("在 Finder 中查看目录", en: "Reveal in Finder", language: lang))

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help(L10n.text("立即刷新此账号", en: "Refresh account", language: lang))

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help(L10n.text("移除此账号", en: "Remove account", language: lang))
            }
        }
        .padding(.vertical, 3)
    }

    private func startEditing() {
        draftName = profile.name
        isEditingName = true
        isNameFieldFocused = true
    }

    private func commitRename() {
        onRename(draftName)
        isEditingName = false
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .medium))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(color.opacity(0.15)))
            .foregroundStyle(color)
    }
}
