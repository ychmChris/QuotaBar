import AppKit
import SwiftUI
import QuotaCore

struct ProviderCardView: View {
    let providerID: ProviderID
    let displayTitle: String
    let state: ProviderLoadState
    let settings: AppSettings
    let configDirectoryURL: URL
    let isPinnedToMenuBar: Bool
    let isActiveDesktopAccount: Bool
    let isSwitchingAccount: Bool
    let disableSwitchAction: Bool
    let isLoggingIn: Bool
    let onPinToMenuBar: (() -> Void)?
    let onSwitchAccount: (() -> Void)?
    let onLogin: (() -> Void)?
    let onRefresh: () -> Void

    @State private var copiedInstallCommand = false

    init(
        providerID: ProviderID,
        displayTitle: String? = nil,
        state: ProviderLoadState,
        settings: AppSettings,
        configDirectoryURL: URL,
        isPinnedToMenuBar: Bool = false,
        isActiveDesktopAccount: Bool = false,
        isSwitchingAccount: Bool = false,
        disableSwitchAction: Bool = false,
        isLoggingIn: Bool = false,
        onPinToMenuBar: (() -> Void)? = nil,
        onSwitchAccount: (() -> Void)? = nil,
        onLogin: (() -> Void)? = nil,
        onRefresh: @escaping () -> Void
    ) {
        self.providerID = providerID
        self.displayTitle = displayTitle ?? providerID.displayName
        self.state = state
        self.settings = settings
        self.configDirectoryURL = configDirectoryURL
        self.isPinnedToMenuBar = isPinnedToMenuBar
        self.isActiveDesktopAccount = isActiveDesktopAccount
        self.isSwitchingAccount = isSwitchingAccount
        self.disableSwitchAction = disableSwitchAction
        self.isLoggingIn = isLoggingIn
        self.onPinToMenuBar = onPinToMenuBar
        self.onSwitchAccount = onSwitchAccount
        self.onLogin = onLogin
        self.onRefresh = onRefresh
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if let snapshot = state.snapshot {
                if let banner = snapshot.warningBanner {
                    warningStrip(text: banner, isError: false)
                }

                VStack(spacing: 9) {
                    ForEach(snapshot.windows) { window in
                        QuotaWindowRow(window: window, settings: settings)
                    }
                }

                if let error = state.error {
                    warningStrip(text: error.localizedDescription, isError: true)
                }

                footerRow(snapshot: snapshot)
            } else if isLoggingIn {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("请在弹出的浏览器中完成登录…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if state.isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在读取 \(displayTitle) 额度…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if let error = state.error {
                errorPlaceholder(error: error)
            } else {
                Text("等待刷新…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.primary.opacity(0.045))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isActiveDesktopAccount ? accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                    lineWidth: isActiveDesktopAccount ? 1.25 : 1
                )
        )
    }

    // MARK: - Subviews

    private var headerRow: some View {
        HStack(spacing: 8) {
            providerBadge

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(displayTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1)

                    if let plan = state.snapshot?.account.planName, !plan.isEmpty {
                        Text(plan)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(accentColor.opacity(0.15)))
                            .foregroundStyle(accentColor)
                    }

                    if isActiveDesktopAccount {
                        Text("使用中")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.green.opacity(0.18)))
                            .foregroundStyle(.green)
                    }
                }

                if let formattedEmail = EmailPrivacyFormatter.format(
                    state.snapshot?.account.email,
                    mode: settings.emailDisplayMode
                ) {
                    Text(formattedEmail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Spacer()

            if let onPinToMenuBar {
                Button(action: onPinToMenuBar) {
                    Image(systemName: isPinnedToMenuBar ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isPinnedToMenuBar ? accentColor : .secondary.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPinnedToMenuBar ? "当前在菜单栏显示此账号（上5h / 下7d）" : "固定到菜单栏显示（上5h / 下7d）")
            }

            Button(action: onRefresh) {
                if state.isLoading || isLoggingIn {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .help("刷新 \(displayTitle)")
            .disabled(state.isLoading || isLoggingIn)
        }
    }

    private var providerBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(accentColor.opacity(0.16))
                .frame(width: 26, height: 26)
            Image(systemName: providerID == .codex ? "terminal.fill" : "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(accentColor)
        }
    }

    private func warningStrip(text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(isError ? .red : .orange)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill((isError ? Color.red : Color.orange).opacity(0.09))
        )
    }

    private func errorPlaceholder(error: QuotaError) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            warningStrip(text: error.localizedDescription, isError: true)

            if let installCmd = error.suggestedInstallCommand {
                Text(installCmd)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.85))
                    .textSelection(.enabled)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                    )
            }

            HStack(spacing: 8) {
                if let installCmd = error.suggestedInstallCommand {
                    Button(copiedInstallCommand ? "已复制命令 ✓" : "复制安装命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(installCmd, forType: .string)
                        copiedInstallCommand = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedInstallCommand = false
                        }
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if let onLogin {
                    Button("浏览器登录") {
                        onLogin()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button(desktopAppExists ? "打开桌面端" : "打开配置目录") {
                        openDesktopAppOrConfig()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button("重试") {
                    onRefresh()
                }
                .font(.system(size: 11))
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("复制报错") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(error.localizedDescription, forType: .string)
                }
                .font(.system(size: 11))
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var desktopAppURL: URL {
        switch providerID {
        case .codex: URL(fileURLWithPath: "/Applications/Codex.app")
        case .gemini: URL(fileURLWithPath: "/Applications/Antigravity.app")
        }
    }

    private var desktopAppExists: Bool {
        FileManager.default.fileExists(atPath: desktopAppURL.path)
    }

    private func openDesktopAppOrConfig() {
        if desktopAppExists {
            NSWorkspace.shared.open(desktopAppURL)
            return
        }
        if FileManager.default.fileExists(atPath: configDirectoryURL.path) {
            NSWorkspace.shared.open(configDirectoryURL)
        } else {
            NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser)
        }
    }

    private func footerRow(snapshot: QuotaSnapshot) -> some View {
        HStack(spacing: 6) {
            Label(snapshot.source.badgeText, systemImage: sourceIcon(snapshot.source))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            if let usage = snapshot.tokenUsage {
                Text("·")
                    .foregroundStyle(.quaternary)
                Text("最近会话 \(TimeFormatting.compactTokenCount(usage.totalTokens)) tok")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if let onSwitchAccount, !isActiveDesktopAccount {
                Button(action: onSwitchAccount) {
                    HStack(spacing: 4) {
                        if isSwitchingAccount {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.75)
                            Text("切换中…")
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("切换账号")
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(disableSwitchAction)
                .help("将 Codex 桌面端切换到此账号并自动重启生效")
            } else {
                Text(TimeFormatting.relativeUpdatedString(for: snapshot.fetchedAt))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.top, 2)
    }

    private func sourceIcon(_ kind: DataSourceKind) -> String {
        switch kind {
        case .desktopApp: "macwindow"
        case .liveAPI: "bolt.horizontal.fill"
        case .localLogs: "doc.text"
        case .demo: "wand.and.stars"
        }
    }

    private var accentColor: Color {
        providerID == .codex ? .teal : .indigo
    }
}

private struct QuotaWindowRow: View {
    let window: QuotaWindow
    let settings: AppSettings

    private var health: QuotaHealth {
        QuotaHealth.evaluate(
            remainingPercent: window.remainingPercent,
            warningThreshold: settings.warningThresholdPercent,
            criticalThreshold: settings.criticalThresholdPercent
        )
    }

    private var barColor: Color {
        switch health {
        case .healthy: .green
        case .warning: .orange
        case .critical, .depleted: .red
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                if let detail = window.remainingDetail {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("剩余 \(Int(window.remainingPercent.rounded()))%")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(barColor)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.09))
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(0, geo.size.width * CGFloat(window.remainingPercent / 100.0)))
                }
            }
            .frame(height: 6)

            HStack {
                Text("已用 \(Int(window.usedPercent.rounded()))%")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Spacer()

                if let resetsAt = window.resetsAt {
                    Text("\(TimeFormatting.countdown(until: resetsAt)) 后重置 · \(TimeFormatting.resetClockString(for: resetsAt))")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else if window.usedPercent <= 0.5 {
                    Text("满额未使用")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}
