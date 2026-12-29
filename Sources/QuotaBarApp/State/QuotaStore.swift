import AppKit
import Foundation
import Observation
import QuotaCore

struct MenuBarReading: Equatable {
    let topLabel: String
    let bottomLabel: String
    let topPercent: Double?
    let bottomPercent: Double?
    let isSingleAccountMode: Bool
}

@Observable
@MainActor
final class QuotaStore {
    let settings: AppSettings
    let notifications = NotificationManager()

    /// Load state per Codex account profile ID.
    var codexStates: [String: ProviderLoadState] = [:]
    /// Load state for Antigravity / Gemini.
    var geminiState: ProviderLoadState = .idle

    var lastRefreshDate: Date?
    var backoffMultiplier: Int = 1

    /// Live status while running interactive `codex login` for a specific Codex account profile.
    var loggingInAccountID: String?
    var accountActionMessage: String?
    var accountActionIsError: Bool = false

    /// Active Codex account currently loaded in `~/.codex/auth.json` + one-click switching state.
    var activeCodexAccountID: String?
    var switchingCodexAccountID: String?
    var switchBannerMessage: String?
    var switchBannerIsError: Bool = false
    private var switchBannerDismissTask: Task<Void, Never>?

    /// Live status for manual Bark push test / summary sends.
    var isSendingBark: Bool = false
    var barkFeedbackMessage: String?
    var barkFeedbackIsError: Bool = false

    /// GitHub Releases update check state.
    var availableUpdate: ReleaseInfo?
    var isCheckingUpdates: Bool = false
    var updateStatusMessage: String?

    private let httpClient: HTTPClient
    private let subprocessRunner: SubprocessRunner
    private let updateChecker: UpdateChecker
    private var codexProviders: [String: CodexQuotaProvider] = [:]
    private var antigravityProvider: AntigravityQuotaProvider
    private var geminiOAuthProvider: GeminiQuotaProvider
    private var pollingTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var codexWatchers: [String: DirectoryWatcher] = [:]
    private var inFlightCodexRefreshIDs: Set<String> = []
    private var isGeminiRefreshInFlight = false
    private var hasStarted = false

    init(
        settings: AppSettings = AppSettings(),
        httpClient: HTTPClient = URLSessionHTTPClient(),
        subprocessRunner: SubprocessRunner = DefaultSubprocessRunner()
    ) {
        self.settings = settings
        self.httpClient = httpClient
        self.subprocessRunner = subprocessRunner
        self.updateChecker = UpdateChecker(httpClient: httpClient)
        self.antigravityProvider = AntigravityQuotaProvider(
            customBinaryPath: settings.agyCustomBinaryPath,
            customProxyURL: settings.customProxyURL,
            subprocessRunner: subprocessRunner
        )
        self.geminiOAuthProvider = GeminiQuotaProvider(
            homeURL: settings.resolvedGeminiHomeURL,
            clientCredentialsOverride: settings.resolvedGeminiClientOverride,
            httpClient: httpClient
        )
        rebuildProviders()
        refreshActiveCodexAccountID()
    }

    var isRefreshingAny: Bool {
        let activeCodexRefreshing = settings.enabledCodexAccounts.contains { codexStates[$0.id]?.isLoading == true }
        let activeGeminiRefreshing = settings.geminiEnabled && geminiState.isLoading
        return activeCodexRefreshing || activeGeminiRefreshing
    }

    /// Displayed accounts in the popover (shows 2 demo accounts in Demo mode when user only configured 1).
    var displayedCodexAccounts: [CodexAccountProfile] {
        if settings.demoMode && settings.enabledCodexAccounts.count <= 1 && settings.codexEnabled {
            return [
                settings.enabledCodexAccounts.first ?? .defaultDesktop,
                CodexAccountProfile(
                    id: "demo-backup",
                    name: "备用号（Pro）",
                    homePath: "~/.quotabar/codex-profiles/demo-backup",
                    isEnabled: true,
                    isDefaultDesktop: false
                )
            ]
        }
        return settings.enabledCodexAccounts
    }

    func state(for codexProfileID: String) -> ProviderLoadState {
        codexStates[codexProfileID] ?? .idle
    }

    /// Per-account lowest remaining percentage for menu bar multi-account readout.
    var codexMenuBarEntries: [(shortTag: String, remaining: Double?)] {
        let accounts = displayedCodexAccounts
        if accounts.count <= 1 {
            guard let first = accounts.first else { return [] }
            return [("C", codexStates[first.id]?.snapshot?.lowestRemainingPercent)]
        }
        return accounts.enumerated().map { idx, acct in
            ("C\(idx + 1)", codexStates[acct.id]?.snapshot?.lowestRemainingPercent)
        }
    }

    /// Top bar value for Codex in dual-bar mode:
    /// When multiple Codex accounts exist, shows the best available headroom across accounts;
    /// when a single account exists, shows that account's tightest remaining percentage.
    var codexBarRemaining: Double? {
        let values = displayedCodexAccounts.compactMap { codexStates[$0.id]?.snapshot?.lowestRemainingPercent }
        return values.max()
    }

    var geminiBarRemaining: Double? {
        guard settings.geminiEnabled else { return nil }
        return geminiState.snapshot?.lowestRemainingPercent
    }

    var overallLowestRemaining: Double? {
        let reading = menuBarReading
        let values = [reading.topPercent, reading.bottomPercent].compactMap { $0 }
        return values.min()
    }

    /// Resolves the active `MenuBarTarget` safely (falls back if the pinned account was removed or disabled).
    var effectiveMenuBarTarget: MenuBarTarget {
        switch settings.menuBarTarget {
        case .codexAccount(let id):
            if displayedCodexAccounts.contains(where: { $0.id == id }) {
                return .codexAccount(id: id)
            }
            if let first = displayedCodexAccounts.first {
                return .codexAccount(id: first.id)
            }
            return settings.geminiEnabled ? .gemini : .overview
        case .gemini:
            if settings.geminiEnabled {
                return .gemini
            }
            if let first = displayedCodexAccounts.first {
                return .codexAccount(id: first.id)
            }
            return .overview
        case .overview:
            return .overview
        }
    }

    /// Computes top/bottom bar data for the macOS menu bar icon according to `effectiveMenuBarTarget`.
    /// Single-account targets render `5h` on the top row and `7d` (weekly) on the bottom row.
    var menuBarReading: MenuBarReading {
        switch effectiveMenuBarTarget {
        case .codexAccount(let id):
            let snapshot = codexStates[id]?.snapshot
            let pair = extractFiveHourAndWeekly(from: snapshot)
            return MenuBarReading(
                topLabel: "5h",
                bottomLabel: "7d",
                topPercent: pair.fiveHour,
                bottomPercent: pair.weekly,
                isSingleAccountMode: true
            )
        case .gemini:
            let pair = extractFiveHourAndWeekly(from: geminiState.snapshot)
            return MenuBarReading(
                topLabel: "5h",
                bottomLabel: "7d",
                topPercent: pair.fiveHour,
                bottomPercent: pair.weekly,
                isSingleAccountMode: true
            )
        case .overview:
            return MenuBarReading(
                topLabel: "C",
                bottomLabel: "G",
                topPercent: codexBarRemaining,
                bottomPercent: geminiBarRemaining,
                isSingleAccountMode: false
            )
        }
    }

    func pinToMenuBar(_ target: MenuBarTarget) {
        settings.menuBarTarget = target
    }

    private func extractFiveHourAndWeekly(from snapshot: QuotaSnapshot?) -> (fiveHour: Double?, weekly: Double?) {
        guard let windows = snapshot?.windows, !windows.isEmpty else {
            return (nil, nil)
        }

        let fiveHourWindow = windows.first(where: { w in
            let id = w.id.lowercased()
            let title = w.title.lowercased()
            return id == "codex-primary"
                || id.contains("gemini-5h")
                || id.contains("5h")
                || title.contains("5h")
                || (w.windowSeconds != nil && (w.windowSeconds ?? 0) <= 86_400)
        }) ?? windows.first

        let weeklyWindow = windows.first(where: { w in
            if w.id == fiveHourWindow?.id { return false }
            let id = w.id.lowercased()
            let title = w.title.lowercased()
            return id == "codex-secondary"
                || id.contains("gemini-weekly")
                || id.contains("weekly")
                || title.contains("7d")
                || title.contains("周")
                || (w.windowSeconds != nil && (w.windowSeconds ?? 0) > 86_400)
        }) ?? windows.first(where: { $0.id != fiveHourWindow?.id })

        return (fiveHourWindow?.remainingPercent, weeklyWindow?.remainingPercent)
    }

    func health(for remainingPercent: Double?) -> QuotaHealth {
        guard let remainingPercent else { return .healthy }
        return QuotaHealth.evaluate(
            remainingPercent: remainingPercent,
            warningThreshold: settings.warningThresholdPercent,
            criticalThreshold: settings.criticalThresholdPercent
        )
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        hasStarted = true

        if settings.notificationsEnabled {
            notifications.requestAuthorizationIfNeeded()
        }

        setupWakeObserver()
        setupCodexFileWatchers()
        restartPollingLoop()

        Task {
            await refreshAll()
        }
        Task {
            await checkForUpdatesIfDue()
        }
    }

    func checkForUpdatesIfDue() async {
        if let lastCheck = settings.lastUpdateCheckDate,
           Date().timeIntervalSince(lastCheck) < 24 * 3600 {
            return
        }
        await checkForUpdates(manual: false)
    }

    func checkForUpdates(manual: Bool) async {
        guard !isCheckingUpdates else { return }
        isCheckingUpdates = true
        if manual {
            updateStatusMessage = nil
        }
        defer { isCheckingUpdates = false }

        do {
            let result = try await updateChecker.checkForUpdate(currentVersionString: settings.currentAppVersion)
            settings.lastUpdateCheckDate = Date()
            switch result {
            case .updateAvailable(let release):
                availableUpdate = release
                updateStatusMessage = L10n.text(
                    "发现新版本 \(release.tagName)",
                    en: "New version \(release.tagName) available"
                )
            case .upToDate(let current):
                availableUpdate = nil
                if manual {
                    updateStatusMessage = L10n.text(
                        "当前已是最新版本（v\(current.description)）",
                        en: "You are up to date (v\(current.description))"
                    )
                }
            case .noReleasesPublished:
                availableUpdate = nil
                if manual {
                    updateStatusMessage = L10n.text(
                        "仓库尚未发布正式 Release（当前 v\(settings.currentAppVersion)）",
                        en: "No GitHub Releases published yet (current v\(settings.currentAppVersion))"
                    )
                }
            }
        } catch {
            if manual {
                updateStatusMessage = L10n.text(
                    "检查更新失败：\(error.localizedDescription)",
                    en: "Update check failed: \(error.localizedDescription)"
                )
            }
        }
    }

    func applyConfigurationChanges() {
        rebuildProviders()
        backoffMultiplier = 1
        setupCodexFileWatchers()
        restartPollingLoop()

        Task {
            await refreshAll()
        }
    }

    func refreshAll(silent: Bool = false) async {
        if settings.demoMode {
            loadDemoSnapshots()
            return
        }

        refreshActiveCodexAccountID()

        let codexProfiles = settings.enabledCodexAccounts
        let shouldFetchGemini = settings.geminiEnabled
        guard !codexProfiles.isEmpty || shouldFetchGemini else { return }

        await withTaskGroup(of: Void.self) { group in
            for profile in codexProfiles {
                group.addTask { [weak self] in
                    await self?.refreshCodexAccount(id: profile.id, silent: silent)
                }
            }
            if shouldFetchGemini {
                group.addTask { [weak self] in
                    await self?.refreshGemini(silent: silent)
                }
            }
        }
        lastRefreshDate = Date()
    }

    func refreshCodexAccount(id: String, silent: Bool = false) async {
        if settings.demoMode {
            loadDemoSnapshots()
            return
        }
        guard !inFlightCodexRefreshIDs.contains(id) else { return }
        guard let profile = settings.codexAccounts.first(where: { $0.id == id }) else { return }

        inFlightCodexRefreshIDs.insert(id)
        defer { inFlightCodexRefreshIDs.remove(id) }

        let provider = codexProviders[id] ?? makeCodexProvider(for: profile)
        codexProviders[id] = provider

        let previous = codexStates[id]?.snapshot
        if !silent || previous == nil {
            codexStates[id] = .loading(previous: previous)
        }

        do {
            let snapshot = try await provider.fetchQuota()
            codexStates[id] = .loaded(snapshot)
            backoffMultiplier = 1
            let title = settings.enabledCodexAccounts.count > 1 ? "Codex（\(profile.name)）" : "Codex"
            let altHint = spareCodexAccountsHint(excluding: profile.id)
            notifications.evaluate(
                snapshot: snapshot,
                accountKey: "codex:\(profile.id)",
                displayTitle: title,
                alternativeAccountHint: altHint,
                settings: settings
            )
        } catch let error as QuotaError {
            codexStates[id] = .failed(error, previous: previous)
            if error.isRateLimit {
                backoffMultiplier = min(4, backoffMultiplier * 2)
            }
        } catch {
            let wrapped = QuotaError.networkFailure(provider: .codex, detail: error.localizedDescription)
            codexStates[id] = .failed(wrapped, previous: previous)
        }
    }

    func refreshGemini(silent: Bool = false) async {
        if settings.demoMode {
            loadDemoSnapshots()
            return
        }
        guard !isGeminiRefreshInFlight else { return }
        isGeminiRefreshInFlight = true
        defer { isGeminiRefreshInFlight = false }

        let previous = geminiState.snapshot
        if !silent || previous == nil {
            geminiState = .loading(previous: previous)
        }

        do {
            let snapshot = try await fetchGeminiOrAntigravity()
            geminiState = .loaded(snapshot)
            backoffMultiplier = 1
            notifications.evaluate(
                snapshot: snapshot,
                accountKey: "gemini",
                displayTitle: "Antigravity / Gemini",
                settings: settings
            )
        } catch let error as QuotaError {
            geminiState = .failed(error, previous: previous)
            if error.isRateLimit {
                backoffMultiplier = min(4, backoffMultiplier * 2)
            }
        } catch {
            let wrapped = QuotaError.networkFailure(provider: .gemini, detail: error.localizedDescription)
            geminiState = .failed(wrapped, previous: previous)
        }
    }

    // MARK: - Multi-Account Codex Management

    func loginCodexAccount(id: String) async {
        guard let profile = settings.codexAccounts.first(where: { $0.id == id }) else { return }
        guard loggingInAccountID == nil else { return }

        loggingInAccountID = id
        accountActionIsError = false
        accountActionMessage = "已在浏览器打开「\(profile.name)」的 ChatGPT 登录页，请完成授权…"

        defer {
            loggingInAccountID = nil
        }

        do {
            try await CodexProfileManager.runBrowserLogin(
                for: profile,
                customBinaryPath: settings.codexCustomBinaryPath,
                subprocessRunner: subprocessRunner
            )
            accountActionIsError = false
            accountActionMessage = "「\(profile.name)」登录成功！正在刷新额度…"
            rebuildProviders()
            setupCodexFileWatchers()
            await refreshCodexAccount(id: id)
        } catch {
            accountActionIsError = true
            accountActionMessage = error.localizedDescription
        }
    }

    func importCurrentAuth(intoAccountID id: String) async {
        guard let profile = settings.codexAccounts.first(where: { $0.id == id }) else { return }
        do {
            try CodexProfileManager.importCurrentAuthFile(into: profile)
            accountActionIsError = false
            accountActionMessage = "已将当前 ~/.codex/auth.json 复制到「\(profile.name)」，正在刷新…"
            rebuildProviders()
            refreshActiveCodexAccountID()
            await refreshCodexAccount(id: id)
        } catch {
            accountActionIsError = true
            accountActionMessage = error.localizedDescription
        }
    }

    func refreshActiveCodexAccountID() {
        if settings.demoMode {
            if activeCodexAccountID == nil {
                activeCodexAccountID = displayedCodexAccounts.first?.id
            }
            return
        }
        activeCodexAccountID = CodexAccountSwitcher.detectActiveProfileID(profiles: settings.codexAccounts)
    }

    /// One-click account switch for Codex Desktop App (`Codex.app`):
    /// gracefully quits `Codex.app`, syncs back freshest tokens, swaps `~/.codex/auth.json`,
    /// relaunches `Codex.app`, and optionally pins the switched account to the menu bar.
    func switchCodexAccount(to id: String) async {
        guard switchingCodexAccountID == nil else { return }
        guard let targetProfile = displayedCodexAccounts.first(where: { $0.id == id })
            ?? settings.codexAccounts.first(where: { $0.id == id }) else {
            return
        }

        if settings.demoMode {
            activeCodexAccountID = id
            if settings.pinSwitchedAccountToMenuBar {
                pinToMenuBar(.codexAccount(id: id))
            }
            showSwitchBanner("演示模式：已切换至「\(targetProfile.name)」", isError: false)
            return
        }

        switchingCodexAccountID = id
        defer { switchingCodexAccountID = nil }

        let runningApps = findRunningCodexApps()
        let codexAppURL = runningApps.first?.bundleURL ?? locateInstalledCodexAppURL()

        // 1. Gracefully terminate running Codex.app first so it flushes any rotated token and releases locks.
        if settings.autoRestartCodexOnSwitch && !runningApps.isEmpty {
            for app in runningApps {
                app.terminate()
            }
            let gracefulDeadline = Date().addingTimeInterval(3.5)
            while Date() < gracefulDeadline && runningApps.contains(where: { !$0.isTerminated }) {
                try? await Task.sleep(for: .milliseconds(150))
            }
            if runningApps.contains(where: { !$0.isTerminated }) {
                for app in runningApps where !app.isTerminated {
                    app.forceTerminate()
                }
                let forceDeadline = Date().addingTimeInterval(1.5)
                while Date() < forceDeadline && runningApps.contains(where: { !$0.isTerminated }) {
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
        }

        // 2. Losslessly promote default profile if needed, sync back previous tokens, and swap `~/.codex/auth.json`.
        let outcome: CodexSwitchOutcome
        do {
            outcome = try CodexAccountSwitcher.switchActiveAuth(
                to: id,
                profiles: settings.codexAccounts
            )
        } catch {
            // If we closed Codex.app before failing, relaunch it so the user isn't left stranded.
            if settings.autoRestartCodexOnSwitch && !runningApps.isEmpty, let codexAppURL {
                await relaunchCodexApp(at: codexAppURL)
            }
            showSwitchBanner("切换失败：\(error.localizedDescription)", isError: true)
            return
        }

        if outcome.updatedProfiles != settings.codexAccounts {
            settings.codexAccounts = outcome.updatedProfiles
            rebuildProviders()
            setupCodexFileWatchers()
        }

        activeCodexAccountID = id
        if settings.pinSwitchedAccountToMenuBar {
            pinToMenuBar(.codexAccount(id: id))
        }

        // 3. Relaunch Codex.app so it boots cleanly with the newly active `~/.codex/auth.json`.
        var didRelaunch = false
        if settings.autoRestartCodexOnSwitch, let codexAppURL {
            didRelaunch = await relaunchCodexApp(at: codexAppURL)
        }

        if didRelaunch {
            showSwitchBanner("已切换至「\(targetProfile.name)」并重启 Codex 桌面端", isError: false)
        } else if settings.autoRestartCodexOnSwitch {
            showSwitchBanner("已切换凭证至「\(targetProfile.name)」（未找到 Codex.app，请手动重启）", isError: false)
        } else {
            showSwitchBanner("已切换凭证至「\(targetProfile.name)」，重启 Codex 桌面端后生效", isError: false)
        }

        await refreshCodexAccount(id: id)
    }

    private func showSwitchBanner(_ message: String, isError: Bool) {
        switchBannerDismissTask?.cancel()
        switchBannerIsError = isError
        switchBannerMessage = message
        switchBannerDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 6 : 4.5))
            guard !Task.isCancelled else { return }
            self?.switchBannerMessage = nil
        }
    }

    private func findRunningCodexApps() -> [NSRunningApplication] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        return NSWorkspace.shared.runningApplications.filter { app in
            guard app.processIdentifier != myPID else { return false }
            if let bundleURL = app.bundleURL,
               bundleURL.lastPathComponent.caseInsensitiveCompare("Codex.app") == .orderedSame {
                return true
            }
            if let bid = app.bundleIdentifier?.lowercased(),
               bid == "com.openai.codex" || bid == "com.openai.codex.desktop" {
                return true
            }
            return false
        }
    }

    private func locateInstalledCodexAppURL() -> URL? {
        let fm = FileManager.default
        let candidates = [
            "/Applications/Codex.app",
            "\(fm.homeDirectoryForCurrentUser.path)/Applications/Codex.app"
        ]
        for path in candidates where fm.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    @discardableResult
    private func relaunchCodexApp(at url: URL) async -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
            return true
        } catch {
            return false
        }
    }

    func sendBarkTest() async {
        guard !isSendingBark else { return }
        isSendingBark = true
        barkFeedbackMessage = nil
        defer { isSendingBark = false }

        do {
            try await notifications.sendBarkTest(settings: settings)
            barkFeedbackIsError = false
            barkFeedbackMessage = "已发送测试推送，请查看你的 iPhone！"
        } catch {
            barkFeedbackIsError = true
            barkFeedbackMessage = error.localizedDescription
        }
    }

    func sendBarkSummaryToPhone() async {
        guard !isSendingBark else { return }
        isSendingBark = true
        barkFeedbackMessage = nil
        defer { isSendingBark = false }

        var entries: [(name: String, snapshot: QuotaSnapshot)] = []
        for profile in displayedCodexAccounts {
            if let snap = codexStates[profile.id]?.snapshot {
                let label = displayedCodexAccounts.count > 1 ? "Codex · \(profile.name)" : "Codex"
                entries.append((label, snap))
            }
        }
        if settings.geminiEnabled, let gSnap = geminiState.snapshot {
            entries.append((ProviderID.gemini.displayName, gSnap))
        }

        do {
            try await notifications.sendBarkSummary(entries: entries, settings: settings)
            barkFeedbackIsError = false
            barkFeedbackMessage = "已将当前 \(entries.count) 个账号的实时额度推送到 iPhone。"
            showSwitchBanner("已推送当前额度摘要到 iPhone", isError: false)
        } catch {
            barkFeedbackIsError = true
            barkFeedbackMessage = error.localizedDescription
            showSwitchBanner("推送到 iPhone 失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func spareCodexAccountsHint(excluding profileID: String) -> String? {
        let spares: [String] = settings.enabledCodexAccounts.compactMap { other in
            guard other.id != profileID,
                  let remaining = codexStates[other.id]?.snapshot?.lowestRemainingPercent,
                  remaining > settings.warningThresholdPercent else {
                return nil
            }
            return "\(other.name)（剩余 \(Int(remaining.rounded()))%）"
        }
        guard !spares.isEmpty else { return nil }
        return "可切换备用号：\(spares.joined(separator: "、"))"
    }

    func toggleDemoMode() {
        settings.demoMode.toggle()
        if settings.demoMode {
            loadDemoSnapshots()
        } else {
            codexStates.removeAll()
            geminiState = .idle
            refreshActiveCodexAccountID()
            Task { await refreshAll() }
        }
    }

    // MARK: - Internal Helpers

    private func makeCodexProvider(for profile: CodexAccountProfile) -> CodexQuotaProvider {
        CodexQuotaProvider(
            profile: profile,
            sourceMode: settings.codexSourceMode,
            customBinaryPath: settings.codexCustomBinaryPath,
            httpClient: httpClient
        )
    }

    private func rebuildProviders() {
        var nextProviders: [String: CodexQuotaProvider] = [:]
        for profile in settings.codexAccounts {
            nextProviders[profile.id] = makeCodexProvider(for: profile)
        }
        codexProviders = nextProviders

        // Prune removed accounts from state map.
        let validIDs = Set(settings.codexAccounts.map(\.id))
        codexStates = codexStates.filter { validIDs.contains($0.key) }

        antigravityProvider = AntigravityQuotaProvider(
            customBinaryPath: settings.agyCustomBinaryPath,
            customProxyURL: settings.customProxyURL,
            subprocessRunner: subprocessRunner
        )
        geminiOAuthProvider = GeminiQuotaProvider(
            homeURL: settings.resolvedGeminiHomeURL,
            clientCredentialsOverride: settings.resolvedGeminiClientOverride,
            httpClient: httpClient
        )
    }

    private func fetchGeminiOrAntigravity() async throws -> QuotaSnapshot {
        switch settings.geminiSourceMode {
        case .antigravityCLI:
            return try await antigravityProvider.fetchQuota()
        case .geminiCLIOAuth:
            return try await geminiOAuthProvider.fetchQuota()
        case .auto:
            do {
                return try await antigravityProvider.fetchQuota()
            } catch let agyError as QuotaError {
                if let oauthSnapshot = try? await geminiOAuthProvider.fetchQuota() {
                    return oauthSnapshot
                }
                throw agyError
            }
        }
    }

    private func restartPollingLoop() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let interval = max(30, self.settings.refreshIntervalSeconds) * self.backoffMultiplier
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                if !self.settings.demoMode {
                    await self.refreshAll(silent: true)
                }
            }
        }
    }

    private func setupWakeObserver() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.settings.demoMode else { return }
                try? await Task.sleep(for: .seconds(3))
                await self.refreshAll()
            }
        }
    }

    private func setupCodexFileWatchers() {
        for watcher in codexWatchers.values {
            watcher.stop()
        }
        codexWatchers.removeAll()

        for profile in settings.enabledCodexAccounts {
            let watcher = DirectoryWatcher()
            let sessionsDir = profile.resolvedHomeURL.appendingPathComponent("sessions", isDirectory: true)
            let profileID = profile.id
            if watcher.start(watching: sessionsDir, debounceSeconds: 5.0, onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.settings.demoMode else { return }
                    if let fetchedAt = self.codexStates[profileID]?.snapshot?.fetchedAt,
                       Date().timeIntervalSince(fetchedAt) < 15 {
                        return
                    }
                    await self.refreshCodexAccount(id: profileID, silent: true)
                }
            }) {
                codexWatchers[profileID] = watcher
            }
        }
    }

    // MARK: - Demo Snapshots

    private func loadDemoSnapshots() {
        let now = Date()
        let lang = settings.resolvedLanguage
        let accounts = displayedCodexAccounts
        if activeCodexAccountID == nil || !accounts.contains(where: { $0.id == activeCodexAccountID }) {
            activeCodexAccountID = accounts.first?.id
        }

        for (index, profile) in accounts.enumerated() {
            let isFirst = index == 0
            let account = AccountInfo(
                email: isFirst ? "main@example.com" : "backup@example.com",
                planName: isFirst ? "Plus" : "Pro"
            )
            let primaryOffset: TimeInterval = isFirst ? 8_280 : 17_100
            let secondaryOffset: TimeInterval = 277_200
            let primaryWindow = QuotaWindow(
                id: "codex-primary",
                title: L10n.text("5h 窗口", en: "5h Window", language: lang),
                subtitle: L10n.text("短期滚动限额", en: "Short-term rolling window", language: lang),
                usedPercent: isFirst ? 34.0 : 8.0,
                resetsAt: now.addingTimeInterval(primaryOffset),
                windowSeconds: 18_000
            )
            let secondaryWindow = QuotaWindow(
                id: "codex-secondary",
                title: L10n.text("7d 周期", en: "7d Limit", language: lang),
                subtitle: L10n.text("每周总限额", en: "Weekly quota", language: lang),
                usedPercent: isFirst ? 61.0 : 19.0,
                resetsAt: now.addingTimeInterval(secondaryOffset),
                windowSeconds: 604_800
            )
            let tokenUsage: TokenUsageSummary? = isFirst
                ? TokenUsageSummary(
                    inputTokens: 48_200,
                    cachedInputTokens: 31_400,
                    outputTokens: 9_850,
                    totalTokens: 58_050
                )
                : nil

            let snapshot = QuotaSnapshot(
                provider: .codex,
                source: .demo,
                account: account,
                windows: [primaryWindow, secondaryWindow],
                tokenUsage: tokenUsage,
                fetchedAt: now
            )
            codexStates[profile.id] = .loaded(snapshot)
        }

        let agyWindows: [QuotaWindow] = [
            QuotaWindow(
                id: "agy-gemini-5h",
                title: L10n.text("Gemini · 5h 窗口", en: "Gemini · 5h Window", language: lang),
                subtitle: "Gemini Models",
                usedPercent: 84.0,
                resetsAt: now.addingTimeInterval(13_320)
            ),
            QuotaWindow(
                id: "agy-gemini-weekly",
                title: L10n.text("Gemini · 7d 周期", en: "Gemini · 7d Limit", language: lang),
                subtitle: "Gemini Models",
                usedPercent: 28.0,
                resetsAt: now.addingTimeInterval(352_800)
            ),
            QuotaWindow(
                id: "agy-3p-5h",
                title: L10n.text("Claude / GPT · 5h 窗口", en: "Claude / GPT · 5h Window", language: lang),
                subtitle: "Claude and GPT models",
                usedPercent: 15.0,
                resetsAt: now.addingTimeInterval(15_000)
            )
        ]
        let antigravityDemo = QuotaSnapshot(
            provider: .gemini,
            source: .demo,
            account: AccountInfo(email: "dev@gmail.com", planName: "Antigravity"),
            windows: agyWindows,
            fetchedAt: now
        )
        geminiState = .loaded(antigravityDemo)
        lastRefreshDate = now
    }
}
