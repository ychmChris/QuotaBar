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

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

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
            }

            ScrollView(.vertical) {
                cardsStack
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

            Divider()
            bottomBar
        }
        .frame(width: 376)
        .onAppear {
            store.startIfNeeded()
            store.refreshActiveCodexAccountID()
        }
    }

    @ViewBuilder
    private var cardsStack: some View {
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
                    let target = MenuBarTarget.codexAccount(id: profile.id)
                    let isActive = store.activeCodexAccountID == profile.id
                    let canSwitch = codexAccounts.count > 1 && !isActive
                    ProviderCardView(
                        providerID: .codex,
                        displayTitle: title,
                        state: store.state(for: profile.id),
                        settings: store.settings,
                        configDirectoryURL: profile.resolvedHomeURL,
                        isPinnedToMenuBar: store.effectiveMenuBarTarget == target,
                        isActiveDesktopAccount: isActive,
                        isSwitchingAccount: store.switchingCodexAccountID == profile.id,
                        disableSwitchAction: store.switchingCodexAccountID != nil,
                        isLoggingIn: store.loggingInAccountID == profile.id,
                        onPinToMenuBar: {
                            store.pinToMenuBar(target)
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
                        isPinnedToMenuBar: store.effectiveMenuBarTarget == .gemini,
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

    private var bottomBar: some View {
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
                    "更新于 \(TimeFormatting.relativeUpdatedString(for: lastRefresh, language: lang))",
                    en: "Updated \(TimeFormatting.relativeUpdatedString(for: lastRefresh, language: lang))",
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
