import AppKit
import SwiftUI
import QuotaCore

struct ProviderCardView: View {
    let providerID: ProviderID
    let displayTitle: String
    let state: ProviderLoadState
    let settings: AppSettings
    let configDirectoryURL: URL
    let now: Date
    let isPinnedToMenuBar: Bool
    let isAutoFollowMenuBar: Bool
    let isActiveDesktopAccount: Bool
    let isSwitchingAccount: Bool
    let disableSwitchAction: Bool
    let isLoggingIn: Bool
    let historySamplesProvider: ((QuotaWindow) -> [QuotaSample])?
    let burnRateProvider: ((QuotaWindow) -> BurnRateEstimate?)?
    let onPinToMenuBar: (() -> Void)?
    let onSwitchAccount: (() -> Void)?
    let onLogin: (() -> Void)?
    let onRefresh: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedInstallCommand = false

    init(
        providerID: ProviderID,
        displayTitle: String? = nil,
        state: ProviderLoadState,
        settings: AppSettings,
        configDirectoryURL: URL,
        now: Date = Date(),
        isPinnedToMenuBar: Bool = false,
        isAutoFollowMenuBar: Bool = false,
        isActiveDesktopAccount: Bool = false,
        isSwitchingAccount: Bool = false,
        disableSwitchAction: Bool = false,
        isLoggingIn: Bool = false,
        historySamplesProvider: ((QuotaWindow) -> [QuotaSample])? = nil,
        burnRateProvider: ((QuotaWindow) -> BurnRateEstimate?)? = nil,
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
        self.now = now
        self.isPinnedToMenuBar = isPinnedToMenuBar
        self.isAutoFollowMenuBar = isAutoFollowMenuBar
        self.isActiveDesktopAccount = isActiveDesktopAccount
        self.isSwitchingAccount = isSwitchingAccount
        self.disableSwitchAction = disableSwitchAction
        self.isLoggingIn = isLoggingIn
        self.historySamplesProvider = historySamplesProvider
        self.burnRateProvider = burnRateProvider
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
                        QuotaWindowRow(
                            window: window,
                            settings: settings,
                            now: now,
                            historySamples: historySamplesProvider?(window) ?? [],
                            burnRate: settings.showSparklines ? burnRateProvider?(window) : nil
                        )
                    }
                }

                if let error = state.error {
                    warningStrip(text: error.localizedDescription, isError: true)
                }

                footerRow(snapshot: snapshot)
            } else if isLoggingIn {
                let lang = settings.resolvedLanguage
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("请在弹出的浏览器中完成登录…", en: "Complete sign-in in your browser…", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if state.isLoading {
                let lang = settings.resolvedLanguage
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.text("正在读取 \(displayTitle) 额度…", en: "Fetching \(displayTitle) quota…", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
            } else if let error = state.error {
                errorPlaceholder(error: error)
            } else {
                Text(L10n.text("等待刷新…", en: "Waiting to refresh…", language: settings.resolvedLanguage))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 12)
        .padding(.trailing, 12)
        .padding(.leading, isActiveDesktopAccount ? 14 : 12)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(cardBackgroundStyle)
        )
        .overlay(alignment: .leading) {
            if isActiveDesktopAccount {
                Rectangle()
                    .fill(activeHighlightColor.gradient)
                    .frame(width: 3.5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    isActiveDesktopAccount
                        ? activeHighlightColor.opacity(colorScheme == .dark ? 0.85 : 0.75)
                        : Color.primary.opacity(0.08),
                    lineWidth: isActiveDesktopAccount ? 1.6 : 1
                )
        )
        .shadow(
            color: isActiveDesktopAccount ? activeHighlightColor.opacity(colorScheme == .dark ? 0.24 : 0.14) : .clear,
            radius: 6,
            x: 0,
            y: 2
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
                        HStack(spacing: 4) {
                            Circle()
                                .fill(.white)
                                .frame(width: 5, height: 5)
                            Text(L10n.text("当前登录", en: "Active", language: settings.resolvedLanguage))
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(activeHighlightColor.gradient))
                        .foregroundStyle(.white)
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
                let lang = settings.resolvedLanguage
                Button(action: onPinToMenuBar) {
                    Image(systemName: isPinnedToMenuBar ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isPinnedToMenuBar ? accentColor : .secondary.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPinnedToMenuBar
                      ? (isAutoFollowMenuBar
                         ? L10n.text("菜单栏已设为自动跟随当前登录账号（上5h / 下7d）", en: "Menu bar auto-follows active account (5h / 7d)", language: lang)
                         : L10n.text("当前在菜单栏显示此账号（上5h / 下7d）", en: "Pinned to menu bar (5h top / 7d bottom)", language: lang))
                      : L10n.text("固定到菜单栏显示（上5h / 下7d）", en: "Pin to menu bar (5h top / 7d bottom)", language: lang))
            }

            Button(action: onRefresh) {
                ZStack {
                    if state.isLoading || isLoggingIn {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("刷新 \(displayTitle)", en: "Refresh \(displayTitle)", language: settings.resolvedLanguage))
            .disabled(state.isLoading || isLoggingIn)
        }
    }

    private var providerBadge: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isActiveDesktopAccount
                        ? AnyShapeStyle(activeHighlightColor.gradient)
                        : AnyShapeStyle(accentColor.opacity(0.14))
                )
                .frame(width: 26, height: 26)
            Image(systemName: providerID == .codex ? "terminal.fill" : "sparkles")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isActiveDesktopAccount ? .white : accentColor)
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
                let lang = settings.resolvedLanguage
                if let installCmd = error.suggestedInstallCommand {
                    Button(copiedInstallCommand
                           ? L10n.text("已复制命令 ✓", en: "Copied ✓", language: lang)
                           : L10n.text("复制安装命令", en: "Copy Install Command", language: lang)) {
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
                    Button(L10n.text("浏览器登录", en: "Sign In", language: lang)) {
                        onLogin()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else {
                    Button(desktopAppExists
                           ? L10n.text("打开桌面端", en: "Open App", language: lang)
                           : L10n.text("打开配置目录", en: "Open Folder", language: lang)) {
                        openDesktopAppOrConfig()
                    }
                    .font(.system(size: 11))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button(L10n.text("重试", en: "Retry", language: lang)) {
                    onRefresh()
                }
                .font(.system(size: 11))
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(L10n.text("复制报错", en: "Copy Error", language: lang)) {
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
        let lang = settings.resolvedLanguage
        return HStack(spacing: 6) {
            Label(snapshot.source.badgeText, systemImage: sourceIcon(snapshot.source))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            if let usage = snapshot.tokenUsage {
                Text("·")
                    .foregroundStyle(.quaternary)
                Text(L10n.text(
                    "最近会话 \(TimeFormatting.compactTokenCount(usage.totalTokens, language: .zhHans))",
                    en: "Last session \(TimeFormatting.compactTokenCount(usage.totalTokens, language: .en)) tok",
                    language: lang
                ))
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
                            Text(L10n.text("切换中…", en: "Switching…", language: lang))
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L10n.text("切换账号", en: "Switch", language: lang))
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(disableSwitchAction)
                .help(L10n.text("将 Codex 桌面端切换到此账号并自动重启生效", en: "Switch Codex Desktop to this account and restart", language: lang))
            } else {
                Text(TimeFormatting.relativeUpdatedString(for: snapshot.fetchedAt, now: now, language: lang))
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

    private var activeHighlightColor: Color {
        Color.blue
    }

    private var cardBackgroundStyle: AnyShapeStyle {
        if isActiveDesktopAccount {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [
                        activeHighlightColor.opacity(colorScheme == .dark ? 0.24 : 0.15),
                        activeHighlightColor.opacity(colorScheme == .dark ? 0.11 : 0.06)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        return AnyShapeStyle(Color.primary.opacity(0.04))
    }
}

private struct QuotaWindowRow: View {
    let window: QuotaWindow
    let settings: AppSettings
    let now: Date
    let historySamples: [QuotaSample]
    let burnRate: BurnRateEstimate?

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
        let lang = settings.resolvedLanguage
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                Text(window.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)

                if let detail = window.remainingDetail {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                if settings.showSparklines && historySamples.count >= 3 {
                    MiniSparklineView(samples: historySamples, color: barColor)
                        .frame(width: 46, height: 13)
                        .help(L10n.text(
                            "近期剩余额度变化趋势（共 \(historySamples.count) 个采样点）",
                            en: "Recent remaining quota trend (\(historySamples.count) samples)",
                            language: lang
                        ))
                }

                Spacer()

                Text(L10n.text(
                    "剩余 \(Int(window.remainingPercent.rounded()))%",
                    en: "\(Int(window.remainingPercent.rounded()))% left",
                    language: lang
                ))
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
                Text(L10n.text(
                    "已用 \(Int(window.usedPercent.rounded()))%",
                    en: "\(Int(window.usedPercent.rounded()))% used",
                    language: lang
                ))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)

                Spacer()

                if let resetsAt = window.resetsAt {
                    let countdown = TimeFormatting.countdown(until: resetsAt, from: now, language: lang)
                    let clock = TimeFormatting.resetClockString(for: resetsAt, now: now, language: lang)
                    Text(L10n.text(
                        "\(countdown) 后重置 · \(clock)",
                        en: "Resets in \(countdown) · \(clock)",
                        language: lang
                    ))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                } else if window.usedPercent <= 0.5 {
                    Text(L10n.text("满额未使用", en: "Full quota", language: lang))
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            if let burnRate {
                let etaText = TimeFormatting.duration(seconds: burnRate.estimatedSecondsToDepletion, language: lang)
                let rateInt = Int(burnRate.percentPerHour.rounded())
                HStack(spacing: 4) {
                    Image(systemName: burnRate.depletesBeforeReset ? "flame.fill" : "gauge.medium")
                        .font(.system(size: 9))
                    if burnRate.depletesBeforeReset {
                        Text(L10n.text(
                            "按当前速率约 \(etaText) 后耗尽（早于重置 · ~\(rateInt)%/h）",
                            en: "~\(etaText) to empty at ~\(rateInt)%/h (before reset)",
                            language: lang
                        ))
                    } else {
                        Text(L10n.text(
                            "当前消耗 ~\(rateInt)%/h · 预计可撑到重置",
                            en: "Pace ~\(rateInt)%/h · on track until reset",
                            language: lang
                        ))
                    }
                }
                .font(.system(size: 9.5, weight: burnRate.depletesBeforeReset ? .medium : .regular))
                .foregroundStyle(burnRate.depletesBeforeReset ? Color.orange : Color.secondary)
                .lineLimit(1)
            }
        }
    }
}

/// Compact Retina vector sparkline showing recent remaining-quota percentage trajectory [0..100].
private struct MiniSparklineView: View {
    let samples: [QuotaSample]
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pts = normalizedPoints(width: w, height: h)

            ZStack {
                if pts.count >= 2 {
                    Path { path in
                        path.move(to: CGPoint(x: pts[0].x, y: h))
                        for pt in pts {
                            path.addLine(to: pt)
                        }
                        path.addLine(to: CGPoint(x: pts[pts.count - 1].x, y: h))
                        path.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.26), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { path in
                        path.move(to: pts[0])
                        for pt in pts.dropFirst() {
                            path.addLine(to: pt)
                        }
                    }
                    .stroke(color.opacity(0.92), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))

                    if let last = pts.last {
                        Circle()
                            .fill(color)
                            .frame(width: 3, height: 3)
                            .position(last)
                    }
                }
            }
        }
    }

    private func normalizedPoints(width: CGFloat, height: CGFloat) -> [CGPoint] {
        guard samples.count >= 2, width > 2, height > 2 else { return [] }
        let sorted = samples.sorted { $0.timestamp < $1.timestamp }
        let minT = sorted.first!.timestamp.timeIntervalSince1970
        let maxT = sorted.last!.timestamp.timeIntervalSince1970
        let span = maxT - minT
        let padY: CGFloat = 1.5
        let usableH = max(1, height - padY * 2)

        return sorted.enumerated().map { idx, sample in
            let xFraction: CGFloat
            if span > 1 {
                xFraction = CGFloat((sample.timestamp.timeIntervalSince1970 - minT) / span)
            } else {
                xFraction = CGFloat(idx) / CGFloat(max(1, sorted.count - 1))
            }
            let x = 1 + xFraction * (width - 2)
            let yFraction = CGFloat(max(0, min(100, sample.remainingPercent)) / 100.0)
            let y = padY + (1.0 - yFraction) * usableH
            return CGPoint(x: x, y: y)
        }
    }
}
