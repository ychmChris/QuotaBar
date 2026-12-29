import AppKit
import SwiftUI
import QuotaCore

private struct PopoverContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 280
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct PopoverView: View {
    let store: QuotaStore
    @Environment(\.openWindow) private var openWindow
    @State private var contentHeight: CGFloat = 280
    @State private var showingTokenStats = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let now = context.date
            VStack(spacing: 0) {
                topBar
                Divider()

                if !showingTokenStats {
                    if let banner = store.switchBannerMessage {
                        HStack(spacing: 6) {
                            Image(systemName: store.switchBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(store.switchBannerIsError ? .red : .green)
                            Text(banner)
                                .font(.system(size: 11))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background((store.switchBannerIsError ? Color.red : Color.green).opacity(0.11))
                        Divider()
                    } else if let rec = store.smartSwitchRecommendation {
                        smartSwitchBanner(rec)
                        Divider()
                    } else if let recovery = store.allDepletedRecoveryInfo(now: now) {
                        allDepletedRecoveryBanner(recovery, now: now)
                        Divider()
                    }
                }

                ScrollView(.vertical) {
                    Group {
                        if showingTokenStats {
                            TokenUsageView(
                                report: store.tokenUsageReport,
                                now: now,
                                lang: store.settings.resolvedLanguage,
                                isScanning: store.isScanningTokenUsage,
                                onBack: { showingTokenStats = false },
                                onRefresh: {
                                    Task<Void, Never> { await store.refreshTokenUsage(silent: false) }
                                }
                            )
                        } else {
                            cardsStack(now: now)
                        }
                    }
                    .padding(12)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: PopoverContentHeightKey.self, value: geo.size.height)
                        }
                    )
                }
                .frame(height: min(max(contentHeight, 140), 560))
                .onPreferenceChange(PopoverContentHeightKey.self) { measured in
                    if measured > 0, abs(contentHeight - measured) > 1 {
                        contentHeight = measured
                    }
                }

                if !showingTokenStats {
                    Divider()
                    tokenSummaryStrip
                }

                Divider()
                bottomBar(now: now)
            }
        }
        .frame(width: 376)
        .onAppear {
            store.startIfNeeded()
            store.refreshActiveCodexAccountID()
            Task<Void, Never> { await store.refreshTokenUsage(silent: true) }
        }
    }

    private var tokenSummaryStrip: some View {
        let lang = store.settings.resolvedLanguage
        let report = store.tokenUsageReport
        return Button {
            showingTokenStats = true
            Task<Void, Never> { await store.refreshTokenUsage(silent: true) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.teal)

                Text(L10n.text("Token 消耗", en: "Tokens", language: lang))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                if report.allTime.totalTokens > 0 {
                    let todayStr = TimeFormatting.compactTokenCount(report.today.totalTokens, language: lang)
                    let weekStr = TimeFormatting.compactTokenCount(report.last7Days.totalTokens, language: lang)
                    let monthCost = CodexModelPricing.formatUSD(report.last30DaysSummary.estimatedAPICostUSD)
                    Text(L10n.text(
                        "今日 \(todayStr) · 7天 \(weekStr) · ≈\(monthCost)",
                        en: "Today \(todayStr) · 7d \(weekStr) · ≈\(monthCost)",
                        language: lang
                    ))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                    Text(L10n.text("查看详情", en: "Details", language: lang))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text("展开查看今日 / 7天 / 30天 Token 消耗详情与趋势图", en: "View Today / 7d / 30d token consumption breakdown", language: lang))
    }

    @ViewBuilder
    private func smartSwitchBanner(_ rec: SmartSwitchRecommendation) -> some View {
        let lang = store.settings.resolvedLanguage
        let tint: Color = rec.isDepleted ? .red : .orange
        let currentInt = Int(rec.currentRemainingPercent.rounded())
        let targetInt = Int(rec.targetRemainingPercent.rounded())

        HStack(spacing: 8) {
            Image(systemName: rec.isDepleted ? "exclamationmark.circle.fill" : "flame.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)

            Text(rec.isDepleted
                 ? L10n.text("「\(rec.currentAccountName)」5h 已耗尽", en: "\(rec.currentAccountName) 5h depleted", language: lang)
                 : L10n.text("「\(rec.currentAccountName)」仅剩 \(currentInt)%", en: "\(rec.currentAccountName) at \(currentInt)%", language: lang))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Spacer(minLength: 4)

            Button {
                Task<Void, Never> { await store.switchCodexAccount(to: rec.targetProfileID) }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9.5, weight: .semibold))
                    Text(L10n.text(
                        "切「\(rec.targetAccountName)」\(targetInt)%",
                        en: "Switch \(rec.targetAccountName) (\(targetInt)%)",
                        language: lang
                    ))
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .controlSize(.mini)
            .disabled(store.switchingCodexAccountID != nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(tint.opacity(0.11))
    }

    @ViewBuilder
    private func allDepletedRecoveryBanner(_ info: AllDepletedRecoveryInfo, now: Date) -> some View {
        let lang = store.settings.resolvedLanguage
        let countdown = TimeFormatting.countdown(until: info.resetsAt, from: now, language: lang)
        let clock = TimeFormatting.resetClockString(for: info.resetsAt, now: now, language: lang)

        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.red)

            VStack(alignment: .leading, spacing: 1.5) {
                if info.accountCount > 1 {
                    Text(L10n.text(
                        "所有账号 5h 均已耗尽",
                        en: "All accounts 5h depleted",
                        language: lang
                    ))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.primary)

                    Text(L10n.text(
                        "最快恢复：「\(info.nextAccountName)」\(countdown) 后重置（\(clock)）",
                        en: "Next ready: \(info.nextAccountName) in \(countdown) (\(clock))",
                        language: lang
                    ))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                } else {
                    Text(L10n.text(
                        "「\(info.nextAccountName)」5h 已耗尽 · \(countdown) 后重置（\(clock)）",
                        en: "\(info.nextAccountName) 5h depleted · resets in \(countdown) (\(clock))",
                        language: lang
                    ))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.red.opacity(0.11))
    }

    @ViewBuilder
    private func cardsStack(now: Date) -> some View {
        let lang = store.settings.resolvedLanguage
        let codexAccounts = store.displayedCodexAccounts
        let showGemini = store.settings.geminiEnabled

        VStack(spacing: 10) {
            if codexAccounts.isEmpty && !showGemini {
                VStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("未启用任何监控数据源", en: "No providers enabled", language: lang))
                        .font(.callout.weight(.medium))
                    Button(L10n.text("打开设置", en: "Open Settings", language: lang)) {
                        openSettingsWindow()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ForEach(codexAccounts) { profile in
                    let title: String = {
                        if codexAccounts.count <= 1 && profile.isDefaultDesktop && profile.name == CodexAccountProfile.defaultDesktop.name {
                            return "Codex"
                        }
                        if profile.name.localizedCaseInsensitiveContains("codex") {
                            return profile.name
                        }
                        return "Codex · \(profile.name)"
                    }()
                    let isActive = store.activeCodexAccountID == profile.id
                    let canSwitch = codexAccounts.count > 1 && !isActive
                    let accountKey = "codex:\(profile.id)"
                    let isAutoFollow = store.effectiveMenuBarTarget == .activeCodexAccount
                    ProviderCardView(
                        providerID: .codex,
                        displayTitle: title,
                        state: store.state(for: profile.id),
                        settings: store.settings,
                        configDirectoryURL: profile.resolvedHomeURL,
                        now: now,
                        isPinnedToMenuBar: store.isAccountPinnedToMenuBar(profile.id),
                        isAutoFollowMenuBar: isAutoFollow,
                        isActiveDesktopAccount: isActive,
                        isSwitchingAccount: store.switchingCodexAccountID == profile.id,
                        disableSwitchAction: store.switchingCodexAccountID != nil,
                        isLoggingIn: store.loggingInAccountID == profile.id,
                        historySamplesProvider: { window in
                            store.sparklineSamples(accountKey: accountKey, window: window, now: now)
                        },
                        burnRateProvider: { window in
                            store.burnRateEstimate(accountKey: accountKey, window: window, now: now)
                        },
                        onPinToMenuBar: {
                            if isActive {
                                store.pinToMenuBar(.activeCodexAccount)
                            } else {
                                store.pinToMenuBar(.codexAccount(id: profile.id))
                            }
                        },
                        onSwitchAccount: canSwitch ? {
                            Task<Void, Never> { await store.switchCodexAccount(to: profile.id) }
                        } : nil,
                        onLogin: profile.isDefaultDesktop ? nil : {
                            Task<Void, Never> { await store.loginCodexAccount(id: profile.id) }
                        },
                        onRefresh: {
                            Task { await store.refreshCodexAccount(id: profile.id) }
                        }
                    )
                }

                if showGemini {
                    ProviderCardView(
                        providerID: .gemini,
                        displayTitle: ProviderID.gemini.displayName,
                        state: store.geminiState,
                        settings: store.settings,
                        configDirectoryURL: store.settings.resolvedGeminiHomeURL,
                        now: now,
                        isPinnedToMenuBar: store.effectiveMenuBarTarget == .gemini,
                        historySamplesProvider: { window in
                            store.sparklineSamples(accountKey: "gemini", window: window, now: now)
                        },
                        burnRateProvider: { window in
                            store.burnRateEstimate(accountKey: "gemini", window: window, now: now)
                        },
                        onPinToMenuBar: {
                            store.pinToMenuBar(.gemini)
                        },
                        onRefresh: {
                            Task { await store.refreshGemini() }
                        }
                    )
                }
            }
        }
    }

    private var topBar: some View {
        let lang = store.settings.resolvedLanguage
        return HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)

            Text("QuotaBar")
                .font(.system(size: 14, weight: .semibold))

            if store.settings.demoMode {
                Text(L10n.text("演示模式", en: "Demo", language: lang))
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.purple.opacity(0.16)))
                    .foregroundStyle(.purple)
            } else if store.backoffMultiplier > 1 {
                Text(L10n.text("限流退避 ×\(store.backoffMultiplier)", en: "Backoff ×\(store.backoffMultiplier)", language: lang))
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                    .foregroundStyle(.orange)
            }

            Spacer()

            HStack(spacing: 4) {
                if store.settings.isBarkReady {
                    Button {
                        Task<Void, Never> { await store.sendBarkSummaryToPhone() }
                    } label: {
                        Image(systemName: "iphone.radiowaves.left.and.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.primary.opacity(0.85))
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.text("立刻推送当前额度摘要到 iPhone（Bark）", en: "Push quota summary to iPhone (Bark)", language: lang))
                    .disabled(store.isSendingBark)
                }

                Button {
                    showingTokenStats.toggle()
                    if showingTokenStats {
                        Task<Void, Never> { await store.refreshTokenUsage(silent: true) }
                    }
                } label: {
                    Image(systemName: showingTokenStats ? "chart.bar.fill" : "chart.bar")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(showingTokenStats ? Color.blue : Color.primary.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("查看 Token 消耗统计", en: "Token usage stats", language: lang))

                Button {
                    openSettingsWindow()
                } label: {
                    Image(systemName: "person.badge.plus")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("管理多个 Codex 账号", en: "Manage Codex accounts", language: lang))

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    ZStack {
                        if store.isRefreshingAny {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary.opacity(0.85))
                        }
                    }
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("立即刷新全部", en: "Refresh all", language: lang))
                .disabled(store.isRefreshingAny)

                Button {
                    openSettingsWindow()
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary.opacity(0.85))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.text("偏好设置", en: "Settings", language: lang))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func bottomBar(now: Date) -> some View {
        let lang = store.settings.resolvedLanguage
        return HStack(spacing: 8) {
            if let update = store.availableUpdate {
                Button {
                    NSWorkspace.shared.open(update.htmlURL)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 10))
                        Text(L10n.text("新版 \(update.tagName)", en: "Update \(update.tagName)", language: lang))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help(L10n.text("打开 GitHub Release 页面下载更新", en: "Open GitHub Releases to download update", language: lang))
            } else if let lastRefresh = store.lastRefreshDate {
                Text(L10n.text(
                    "更新于 \(TimeFormatting.relativeUpdatedString(for: lastRefresh, now: now, language: lang))",
                    en: "Updated \(TimeFormatting.relativeUpdatedString(for: lastRefresh, now: now, language: lang))",
                    language: lang
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            } else {
                Text(L10n.text(
                    "每 \(store.settings.refreshIntervalSeconds / 60) 分钟自动刷新",
                    en: "Auto refresh every \(store.settings.refreshIntervalSeconds / 60)m",
                    language: lang
                ))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }

            Spacer()

            Button(store.settings.demoMode
                   ? L10n.text("退出模拟", en: "Exit Demo", language: lang)
                   : L10n.text("模拟预览", en: "Demo", language: lang)) {
                store.toggleDemoMode()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(store.settings.demoMode ? .purple : .secondary)

            Text("·")
                .foregroundStyle(.quaternary)

            Button(L10n.text("退出", en: "Quit", language: lang)) {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func openSettingsWindow() {
        openWindow(id: "settings")
        NSApp.activate(ignoringOtherApps: true)
    }
}
