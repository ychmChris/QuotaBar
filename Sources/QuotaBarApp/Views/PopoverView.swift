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
        }
    }

    @ViewBuilder
    private var cardsStack: some View {
        let codexAccounts = store.displayedCodexAccounts
        let showGemini = store.settings.geminiEnabled

        VStack(spacing: 10) {
            if codexAccounts.isEmpty && !showGemini {
                VStack(spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("未启用任何监控数据源")
                        .font(.callout.weight(.medium))
                    Button("打开设置") {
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
                        isActiveDesktopAccount: codexAccounts.count > 1 && isActive,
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
        HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)

            Text("QuotaBar")
                .font(.system(size: 14, weight: .semibold))

            if store.settings.demoMode {
                Text("演示模式")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.purple.opacity(0.16)))
                    .foregroundStyle(.purple)
            } else if store.backoffMultiplier > 1 {
                Text("限流退避 ×\(store.backoffMultiplier)")
                    .font(.system(size: 10, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.16)))
                    .foregroundStyle(.orange)
            }

            Spacer()

            if store.settings.isBarkReady {
                Button {
                    Task<Void, Never> { await store.sendBarkSummaryToPhone() }
                } label: {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("立刻推送当前额度摘要到 iPhone（Bark）")
                .disabled(store.isSendingBark)
            }

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "person.badge.plus")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("管理多个 Codex 账号")

            Button {
                Task { await store.refreshAll() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .medium))
                    .rotationEffect(.degrees(store.isRefreshingAny ? 360 : 0))
                    .animation(
                        store.isRefreshingAny ? .linear(duration: 0.9).repeatForever(autoreverses: false) : .default,
                        value: store.isRefreshingAny
                    )
            }
            .buttonStyle(.borderless)
            .help("立即刷新全部")
            .disabled(store.isRefreshingAny)

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12.5, weight: .medium))
            }
            .buttonStyle(.borderless)
            .help("偏好设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var bottomBar: some View {
        HStack(spacing: 10) {
            if let lastRefresh = store.lastRefreshDate {
                Text("更新于 \(TimeFormatting.relativeUpdatedString(for: lastRefresh))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                Text("每 \(store.settings.refreshIntervalSeconds / 60) 分钟自动刷新")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(store.settings.demoMode ? "退出模拟" : "模拟预览") {
                store.toggleDemoMode()
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(store.settings.demoMode ? .purple : .secondary)

            Text("·")
                .foregroundStyle(.quaternary)

            Button("退出") {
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
