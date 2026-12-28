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

        TabView {
            codexAccountsTab(settings: settings)
                .tabItem {
                    Label("Codex 多账号", systemImage: "person.2")
                }

            providersTab(settings: settings)
                .tabItem {
                    Label("数据源", systemImage: "externaldrive.connected.to.line.below")
                }

            generalTab(settings: settings)
                .tabItem {
                    Label("通用", systemImage: "gearshape")
                }

            notificationsTab(settings: settings)
                .tabItem {
                    Label("通知", systemImage: "bell.badge")
                }
        }
        .frame(width: 620, height: 480)
        .padding(16)
    }

    // MARK: - Codex Multi-Account Tab

    @ViewBuilder
    private func codexAccountsTab(settings: AppSettings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("每个新增 Codex 账号使用独立的 CODEX_HOME 目录（文件凭证隔离），通过浏览器登录后单独监测额度，不会覆盖 Codex 桌面端当前登录的主账号。")
                .font(.caption)
                .foregroundStyle(.secondary)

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
                            Task { await store.loginCodexAccount(id: profile.id) }
                        },
                        onImportCurrentAuth: {
                            Task { await store.importCurrentAuth(intoAccountID: profile.id) }
                        },
                        onRefresh: {
                            Task { await store.refreshCodexAccount(id: profile.id) }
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
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )

            GroupBox("添加新 Codex 账号") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("备注名（如：工作号 / Plus 小号）", text: $newAccountName)
                            .textFieldStyle(.roundedBorder)
                        TextField("已有 CODEX_HOME 路径（留空自动隔离创建）", text: $newAccountHomePath)
                            .textFieldStyle(.roundedBorder)
                    }

                    if let formError {
                        Text(formError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    HStack(spacing: 8) {
                        Button("创建并浏览器登录") {
                            addAccount(andLogin: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.loggingInAccountID != nil)

                        Button("仅添加到列表") {
                            addAccount(andLogin: false)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.loggingInAccountID != nil)

                        Spacer()

                        Text("目录默认存于 ~/.quotabar/codex-profiles/")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.top, 4)
    }

    private func addAccount(andLogin: Bool) {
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
                Task { await store.loginCodexAccount(id: created.id) }
            }
        } catch {
            formError = "创建账号目录失败：\(error.localizedDescription)"
        }
    }

    // MARK: - General Tab

    @ViewBuilder
    private func generalTab(settings: AppSettings) -> some View {
        @Bindable var bindable = settings
        Form {
            Picker("自动刷新间隔", selection: $bindable.refreshIntervalSeconds) {
                Text("1 分钟").tag(60)
                Text("2 分钟").tag(120)
                Text("3 分钟（推荐）").tag(180)
                Text("5 分钟").tag(300)
                Text("10 分钟").tag(600)
            }
            .onChange(of: bindable.refreshIntervalSeconds) { _, _ in
                store.applyConfigurationChanges()
            }

            Picker("菜单栏显示账号", selection: $bindable.menuBarTarget) {
                ForEach(settings.codexAccounts) { profile in
                    Text("Codex · \(profile.name)（上5h / 下7d）")
                        .tag(MenuBarTarget.codexAccount(id: profile.id))
                }
                Text("Antigravity / Gemini（上5h / 下7d）")
                    .tag(MenuBarTarget.gemini)
                Text("双平台总览（上 Codex / 下 Gemini）")
                    .tag(MenuBarTarget.overview)
            }

            Picker("菜单栏样式", selection: $bindable.menuBarStyle) {
                ForEach(MenuBarDisplayStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }

            Picker("邮箱显示方式", selection: $bindable.emailDisplayMode) {
                ForEach(EmailDisplayMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }

            Toggle("切换 Codex 账号时自动重启 Codex 桌面端", isOn: $bindable.autoRestartCodexOnSwitch)

            Toggle("切换账号后自动在菜单栏显示该账号", isOn: $bindable.pinSwitchedAccountToMenuBar)

            Toggle("开机自动启动", isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.launchAtLogin = $0 }
            ))
            .disabled(!settings.isBundledApp)

            if let error = settings.launchAtLoginError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            } else if !settings.isBundledApp {
                Text("通过 `scripts/build_app.sh` 打包为 QuotaBar.app 运行后即可启用开机自启。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("演示预览模式（使用模拟多账号数据）", isOn: Binding(
                get: { settings.demoMode },
                set: { newValue in
                    if newValue != settings.demoMode {
                        store.toggleDemoMode()
                    }
                }
            ))
        }
        .formStyle(.grouped)
    }

    // MARK: - Providers Tab

    @ViewBuilder
    private func providersTab(settings: AppSettings) -> some View {
        @Bindable var bindable = settings
        Form {
            Section("Codex（支持 Codex 桌面端 / 多账号）") {
                Toggle("启用 Codex 监控", isOn: $bindable.codexEnabled)
                    .onChange(of: bindable.codexEnabled) { _, _ in
                        store.applyConfigurationChanges()
                    }

                Picker("采集模式", selection: $bindable.codexSourceMode) {
                    ForEach(CodexSourceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!bindable.codexEnabled)
                .onChange(of: bindable.codexSourceMode) { _, _ in
                    store.applyConfigurationChanges()
                }

                TextField(
                    "codex 可执行路径（留空自动查找 Codex.app）",
                    text: $bindable.codexCustomBinaryPath
                )
                .disabled(!bindable.codexEnabled)
                .onSubmit { store.applyConfigurationChanges() }
            }

            Section("Antigravity / Gemini（支持桌面端共享登录态）") {
                Toggle("启用 Antigravity / Gemini 监控", isOn: $bindable.geminiEnabled)
                    .onChange(of: bindable.geminiEnabled) { _, _ in
                        store.applyConfigurationChanges()
                    }

                Picker("采集模式", selection: $bindable.geminiSourceMode) {
                    ForEach(GeminiSourceMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(!bindable.geminiEnabled)
                .onChange(of: bindable.geminiSourceMode) { _, _ in
                    store.applyConfigurationChanges()
                }

                TextField(
                    "agy 路径（留空自动查找 ~/.local/bin/agy）",
                    text: $bindable.agyCustomBinaryPath
                )
                .disabled(!bindable.geminiEnabled)
                .onSubmit { store.applyConfigurationChanges() }

                if bindable.geminiSourceMode != .antigravityCLI {
                    TextField("Gemini CLI 目录（默认 ~/.gemini）", text: $bindable.geminiCustomHomePath)
                        .disabled(!bindable.geminiEnabled)
                        .onSubmit { store.applyConfigurationChanges() }
                }
            }

            Section("网络代理（供 agy / codex 子进程使用）") {
                TextField(
                    "代理地址（留空自动读取 macOS 系统代理，如 http://127.0.0.1:7890）",
                    text: $bindable.customProxyURL
                )
                .onSubmit { store.applyConfigurationChanges() }

                if let detected = SystemProxyDetector.detectSystemProxy().summary {
                    Text("已自动检测到 macOS 系统代理：\(detected)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("当前未开启 macOS 系统代理（若使用 TUN 模式可直接留空）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Spacer()
                    Button("应用并立即刷新") {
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
    private func notificationsTab(settings: AppSettings) -> some View {
        @Bindable var bindable = settings
        Form {
            Section("iPhone 手机推送提醒（Bark）") {
                Toggle("启用 Bark 手机推送", isOn: $bindable.barkEnabled)

                SecureField("Bark 推送链接（如 https://api.day.app/你的Key/）", text: $bindable.barkURL)
                    .disabled(!bindable.barkEnabled)

                Toggle("严重不足 / 耗尽时使用 iOS 时效性通知（可穿透专注模式）", isOn: $bindable.barkTimeSensitiveForCritical)
                    .disabled(!bindable.barkEnabled)

                Picker("iPhone 提示音", selection: $bindable.barkSound) {
                    Text("系统默认").tag("")
                    Text("清脆铃声 (bell)").tag("bell")
                    Text("玻璃清音 (glass)").tag("glass")
                    Text("电报提示 (telegraph)").tag("telegraph")
                    Text("柔和琴音 (minuet)").tag("minuet")
                    Text("静音 (silence)").tag("silence")
                }
                .disabled(!bindable.barkEnabled)

                HStack(spacing: 8) {
                    Button(store.isSendingBark ? "发送中…" : "发送测试推送") {
                        Task<Void, Never> { await store.sendBarkTest() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!bindable.isBarkReady || store.isSendingBark)

                    Button("推送当前额度摘要") {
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

                Text("用法：在 iPhone App Store 免费安装 Bark，打开后复制页面顶部的推送链接粘贴到上方即可（链接安全存于 macOS Keychain）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("预警触发规则（Mac 与 iPhone 共用）") {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("预警阈值（橙色）")
                        Spacer()
                        Text("剩余 ≤ \(Int(bindable.warningThresholdPercent))%")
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
                        Text("严重阈值（红色）")
                        Spacer()
                        Text("剩余 ≤ \(Int(bindable.criticalThresholdPercent))%")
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

                Toggle("窗口重置恢复时推送提醒", isOn: $bindable.notifyOnReset)
            }

            Section("macOS 本地通知") {
                Toggle("启用 macOS 系统通知", isOn: $bindable.notificationsEnabled)
                    .onChange(of: bindable.notificationsEnabled) { _, enabled in
                        if enabled {
                            store.notifications.requestAuthorizationIfNeeded()
                        }
                    }

                HStack {
                    if !store.notifications.isSupported {
                        Text("需运行打包后的 QuotaBar.app 才能发送 macOS 系统通知。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("发送 Mac 本地测试") {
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
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { profile.isEnabled },
                set: { onToggle($0) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if isEditingName {
                        TextField("输入账号名称", text: $draftName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))
                            .frame(maxWidth: 160)
                            .focused($isNameFieldFocused)
                            .onSubmit { commitRename() }

                        Button("保存") {
                            commitRename()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)

                        Button("取消") {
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
                        .help("自定义账号名称")

                        if profile.isDefaultDesktop {
                            badge("桌面端默认", color: .teal)
                        } else if CodexProfileManager.hasAuthFile(for: profile) || state.snapshot != nil {
                            badge("已登录", color: .green)
                        } else {
                            badge("待登录", color: .orange)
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
                Button(isLoggingIn ? "登录中…" : (CodexProfileManager.hasAuthFile(for: profile) ? "重登" : "浏览器登录")) {
                    onLogin()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(disableLoginActions)

                Button("导入当前凭证") {
                    onImportCurrentAuth()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("复制当前 Codex 桌面端的 ~/.codex/auth.json 到此隔离目录（无需 codex 命令）")
                .disabled(disableLoginActions)
            }

            Button(action: onRevealFolder) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("在 Finder 中查看目录")

            Button(action: onRefresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11))
            }
            .buttonStyle(.borderless)
            .help("立即刷新此账号")

            if let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.borderless)
                .help("移除此账号")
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
