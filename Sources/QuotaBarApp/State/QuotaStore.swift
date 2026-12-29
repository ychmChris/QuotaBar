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

struct SmartSwitchRecommendation: Equatable {
    let currentAccountName: String
    let currentRemainingPercent: Double
    let isDepleted: Bool
    let targetProfileID: String
    let targetAccountName: String
    let targetRemainingPercent: Double
}

struct AllDepletedRecoveryInfo: Equatable {
    let accountCount: Int
    let nextAccountID: String
    let nextAccountName: String
    let resetsAt: Date
    let isActiveAccount: Bool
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

    /// Aggregated local Codex token consumption stats (today / 7d / 30d / all-time).
    var tokenUsageReport: TokenUsageReport = .empty
    var isScanningTokenUsage: Bool = false

    /// Incremented whenever history records a new sample so sparklines & burn-rate estimates refresh.
    var historyRevision: Int = 0

    let historyTracker: QuotaHistoryTracker
    private let tokenUsageScanner: CodexTokenUsageScanner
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
    private var isTokenScanInFlight = false
    private var hasStarted = false

    init(
        settings: AppSettings = AppSettings(),
        httpClient: HTTPClient = URLSessionHTTPClient(),
        subprocessRunner: SubprocessRunner = DefaultSubprocessRunner(),
        historyTracker: QuotaHistoryTracker = QuotaHistoryTracker(),
        tokenUsageScanner: CodexTokenUsageScanner = CodexTokenUsageScanner()
    ) {
        self.settings = settings
        self.httpClient = httpClient
        self.subprocessRunner = subprocessRunner
        self.historyTracker = historyTracker
        self.tokenUsageScanner = tokenUsageScanner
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
    /// When `settings.smartSortAccounts` is enabled, pins the active logged-in account first and sorts the rest
    /// by highest 5h (then 7d) remaining headroom.
    var displayedCodexAccounts: [CodexAccountProfile] {
        let base: [CodexAccountProfile]
        if settings.demoMode && settings.enabledCodexAccounts.count <= 1 && settings.codexEnabled {
            base = [
                settings.enabledCodexAccounts.first ?? .defaultDesktop,
                CodexAccountProfile(
                    id: "demo-backup",
                    name: "备用号（Pro）",
                    homePath: "~/.quotabar/codex-profiles/demo-backup",
                    isEnabled: true,
                    isDefaultDesktop: false
                )
            ]
        } else {
            base = settings.enabledCodexAccounts
        }

        guard settings.smartSortAccounts, base.count > 1 else {
            return base
        }

        let orderIndex = Dictionary(uniqueKeysWithValues: base.enumerated().map { ($0.element.id, $0.offset) })
        let activeID = activeCodexAccountID

        return base.sorted { lhs, rhs in
            let lhsActive = lhs.id == activeID
            let rhsActive = rhs.id == activeID
            if lhsActive != rhsActive {
                return lhsActive
            }

            let lhsPair = extractFiveHourAndWeekly(from: codexStates[lhs.id]?.snapshot)
            let rhsPair = extractFiveHourAndWeekly(from: codexStates[rhs.id]?.snapshot)

            let lhsPrimary = lhsPair.fiveHour ?? -1
            let rhsPrimary = rhsPair.fiveHour ?? -1
            if abs(lhsPrimary - rhsPrimary) > 0.5 {
                return lhsPrimary > rhsPrimary
            }

            let lhsWeekly = lhsPair.weekly ?? -1
            let rhsWeekly = rhsPair.weekly ?? -1
            if abs(lhsWeekly - rhsWeekly) > 0.5 {
                return lhsWeekly > rhsWeekly
            }

            return (orderIndex[lhs.id] ?? 0) < (orderIndex[rhs.id] ?? 0)
        }
    }

    /// Recommends switching to the best spare Codex account when the active logged-in account
    /// is depleted or at/below the warning threshold and a healthier spare account exists.
    var smartSwitchRecommendation: SmartSwitchRecommendation? {
        guard switchingCodexAccountID == nil else { return nil }
        let accounts = displayedCodexAccounts
        guard accounts.count > 1,
              let activeID = activeCodexAccountID,
              let activeProfile = accounts.first(where: { $0.id == activeID }),
              let activeSnapshot = codexStates[activeID]?.snapshot else {
            return nil
        }

        let activePair = extractFiveHourAndWeekly(from: activeSnapshot)
        guard let activeRemaining = activePair.fiveHour ?? activeSnapshot.lowestRemainingPercent,
              activeRemaining <= settings.warningThresholdPercent else {
            return nil
        }

        var bestCandidate: (profile: CodexAccountProfile, primary: Double, weekly: Double)?
        for candidate in accounts where candidate.id != activeID {
            guard let snap = codexStates[candidate.id]?.snapshot else { continue }
            let pair = extractFiveHourAndWeekly(from: snap)
            guard let primary = pair.fiveHour ?? snap.lowestRemainingPercent else { continue }
            let weekly = pair.weekly ?? primary
            guard primary > settings.criticalThresholdPercent,
                  primary >= activeRemaining + 15.0 else {
                continue
            }

            if let existing = bestCandidate {
                if primary > existing.primary + 0.5 || (abs(primary - existing.primary) <= 0.5 && weekly > existing.weekly) {
                    bestCandidate = (candidate, primary, weekly)
                }
            } else {
                bestCandidate = (candidate, primary, weekly)
            }
        }

        guard let best = bestCandidate else { return nil }
        return SmartSwitchRecommendation(
            currentAccountName: activeProfile.name,
            currentRemainingPercent: activeRemaining,
            isDepleted: activeRemaining <= 0.5,
            targetProfileID: best.profile.id,
            targetAccountName: best.profile.name,
            targetRemainingPercent: best.primary
        )
    }

    /// When all loaded Codex accounts have depleted their 5h quota, identifies which account resets earliest.
    func allDepletedRecoveryInfo(now: Date = Date()) -> AllDepletedRecoveryInfo? {
        guard smartSwitchRecommendation == nil else { return nil }
        let accounts = displayedCodexAccounts
        guard !accounts.isEmpty else { return nil }

        var loadedCount = 0
        var earliest: (profile: CodexAccountProfile, resetsAt: Date)?

        for profile in accounts {
            guard let snapshot = codexStates[profile.id]?.snapshot else { continue }
            loadedCount += 1

            let primaryWindow = primaryFiveHourWindow(from: snapshot)
            let primaryRemaining = primaryWindow?.remainingPercent ?? snapshot.lowestRemainingPercent ?? 100
            guard primaryRemaining <= 0.5 else {
                // At least one account still has remaining 5h quota.
                return nil
            }

            let candidateReset = primaryWindow?.resetsAt
                ?? snapshot.windows.first(where: { $0.remainingPercent <= 0.5 && $0.resetsAt != nil })?.resetsAt

            if let resetDate = candidateReset, resetDate > now {
                if let existing = earliest {
                    if resetDate < existing.resetsAt {
                        earliest = (profile, resetDate)
                    }
                } else {
                    earliest = (profile, resetDate)
                }
            }
        }

        guard loadedCount > 0, let earliest else { return nil }
        return AllDepletedRecoveryInfo(
            accountCount: loadedCount,
            nextAccountID: earliest.profile.id,
            nextAccountName: earliest.profile.name,
            resetsAt: earliest.resetsAt,
            isActiveAccount: earliest.profile.id == activeCodexAccountID
        )
    }

    private func primaryFiveHourWindow(from snapshot: QuotaSnapshot) -> QuotaWindow? {
        snapshot.windows.first(where: { w in
            let id = w.id.lowercased()
            let title = w.title.lowercased()
            return id == "codex-primary"
                || id.contains("5h")
                || title.contains("5h")
                || (w.windowSeconds != nil && (w.windowSeconds ?? 0) <= 86_400)
        }) ?? snapshot.windows.first
    }

    func isAccountPinnedToMenuBar(_ profileID: String) -> Bool {
        switch effectiveMenuBarTarget {
        case .activeCodexAccount:
            let resolvedID = activeCodexAccountID ?? displayedCodexAccounts.first?.id
            return resolvedID == profileID
        case .codexAccount(let pinnedID):
            return pinnedID == profileID
        case .gemini, .overview:
            return false
        }
    }

    func sparklineSamples(accountKey: String, window: QuotaWindow, now: Date = Date()) -> [QuotaSample] {
        _ = historyRevision
        if settings.demoMode {
            return demoHistorySamples(accountKey: accountKey, window: window, now: now)
        }
        let isLongWindow = (window.windowSeconds ?? 0) > 86_400
        let lookback: TimeInterval = isLongWindow ? (48 * 3600) : (5 * 3600)
        return historyTracker.samples(accountKey: accountKey, windowID: window.id, lookbackSeconds: lookback, now: now)
    }

    func burnRateEstimate(accountKey: String, window: QuotaWindow, now: Date = Date()) -> BurnRateEstimate? {
        _ = historyRevision
        if settings.demoMode {
            let demoSamples = demoHistorySamples(accountKey: accountKey, window: window, now: now)
            return QuotaHistoryTracker.estimateBurnRate(
                samples: demoSamples,
                currentRemaining: window.remainingPercent,
                resetsAt: window.resetsAt,
                windowSeconds: window.windowSeconds,
                now: now
            )
        }
        return historyTracker.estimateBurnRate(accountKey: accountKey, window: window, now: now)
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
        case .activeCodexAccount:
            if !displayedCodexAccounts.isEmpty {
                return .activeCodexAccount
            }
            return settings.geminiEnabled ? .gemini : .overview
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
        case .activeCodexAccount:
            let resolvedID = activeCodexAccountID ?? displayedCodexAccounts.first?.id
            let snapshot = resolvedID.flatMap { codexStates[$0]?.snapshot }
            let pair = extractFiveHourAndWeekly(from: snapshot)
            return MenuBarReading(
                topLabel: "5h",
                bottomLabel: "7d",
                topPercent: pair.fiveHour,
                bottomPercent: pair.weekly,
                isSingleAccountMode: true
            )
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
            await refreshTokenUsage(silent: true)
        }
        Task {
            await checkForUpdatesIfDue()
        }
    }

    func refreshTokenUsage(silent: Bool = true) async {
        if settings.demoMode {
            tokenUsageReport = makeDemoTokenUsageReport()
            return
        }
        guard !isTokenScanInFlight else { return }
        isTokenScanInFlight = true
        if !silent {
            isScanningTokenUsage = true
        }
        defer {
            isTokenScanInFlight = false
            isScanningTokenUsage = false
        }

        var homes = [CodexAuthReader.defaultHomeURL()]
        homes.append(contentsOf: settings.codexAccounts.map(\.resolvedHomeURL))
        let scanner = tokenUsageScanner
        let report = await Task.detached(priority: .utility) {
            scanner.scan(homeURLs: homes)
        }.value

        // Guard against race if demo mode was enabled while background scan ran.
        if !settings.demoMode {
            tokenUsageReport = report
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
        Task {
            await refreshTokenUsage(silent: true)
        }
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
            historyTracker.record(snapshot: snapshot, accountKey: "codex:\(profile.id)")
            historyRevision &+= 1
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
            historyTracker.record(snapshot: snapshot, accountKey: "gemini")
            historyRevision &+= 1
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
            if settings.pinSwitchedAccountToMenuBar && settings.menuBarTarget != .activeCodexAccount {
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
        if settings.pinSwitchedAccountToMenuBar && settings.menuBarTarget != .activeCodexAccount {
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
            tokenUsageReport = makeDemoTokenUsageReport()
        } else {
            codexStates.removeAll()
            geminiState = .idle
            refreshActiveCodexAccountID()
            Task { await refreshAll() }
            Task { await refreshTokenUsage(silent: true) }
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
                    await self.refreshTokenUsage(silent: true)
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
                usedPercent: isFirst ? 82.0 : 8.0,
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
        tokenUsageReport = makeDemoTokenUsageReport(now: now)
        lastRefreshDate = now
    }

    private func makeDemoTokenUsageReport(now: Date = Date()) -> TokenUsageReport {
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"

        let dailyTotals: [(offset: Int, input: Int, cached: Int, output: Int, reasoning: Int)] = [
            (-6, 18_400_000, 14_200_000, 620_000, 210_000),
            (-5, 29_100_000, 23_800_000, 940_000, 340_000),
            (-4, 14_600_000, 11_100_000, 480_000, 150_000),
            (-3, 42_500_000, 35_900_000, 1_320_000, 490_000),
            (-2, 36_800_000, 30_400_000, 1_150_000, 410_000),
            (-1, 51_200_000, 43_100_000, 1_640_000, 620_000),
            (0,  24_800_000, 20_200_000, 860_000, 310_000)
        ]

        var dailySeries: [DailyTokenUsage] = []
        var sevenDay = TokenUsageBreakdown.zero
        for item in dailyTotals {
            let date = calendar.date(byAdding: .day, value: item.offset, to: startOfToday) ?? startOfToday
            let bd = TokenUsageBreakdown(
                inputTokens: item.input,
                cachedInputTokens: item.cached,
                outputTokens: item.output,
                reasoningOutputTokens: item.reasoning,
                totalTokens: item.input + item.output
            )
            sevenDay.add(bd)
            dailySeries.append(DailyTokenUsage(dayKey: fmt.string(from: date), date: date, breakdown: bd))
        }

        let today = dailySeries.last?.breakdown ?? .zero
        let thirtyDay = TokenUsageBreakdown(
            inputTokens: sevenDay.inputTokens * 3 + 45_000_000,
            cachedInputTokens: sevenDay.cachedInputTokens * 3 + 36_000_000,
            outputTokens: sevenDay.outputTokens * 3 + 1_450_000,
            reasoningOutputTokens: sevenDay.reasoningOutputTokens * 3 + 520_000,
            totalTokens: sevenDay.totalTokens * 3 + 46_450_000
        )

        func buildDemoRange(total: TokenUsageBreakdown, sessions: Int, scale: Double) -> TokenRangeSummary {
            let m1BD = TokenUsageBreakdown(
                inputTokens: Int(Double(total.inputTokens) * 0.72),
                cachedInputTokens: Int(Double(total.cachedInputTokens) * 0.75),
                outputTokens: Int(Double(total.outputTokens) * 0.68),
                reasoningOutputTokens: Int(Double(total.reasoningOutputTokens) * 0.65),
                totalTokens: Int(Double(total.totalTokens) * 0.72)
            )
            let m2BD = TokenUsageBreakdown(
                inputTokens: Int(Double(total.inputTokens) * 0.20),
                cachedInputTokens: Int(Double(total.cachedInputTokens) * 0.18),
                outputTokens: Int(Double(total.outputTokens) * 0.24),
                reasoningOutputTokens: Int(Double(total.reasoningOutputTokens) * 0.30),
                totalTokens: Int(Double(total.totalTokens) * 0.20)
            )
            let m3BD = TokenUsageBreakdown(
                inputTokens: max(0, total.inputTokens - m1BD.inputTokens - m2BD.inputTokens),
                cachedInputTokens: max(0, total.cachedInputTokens - m1BD.cachedInputTokens - m2BD.cachedInputTokens),
                outputTokens: max(0, total.outputTokens - m1BD.outputTokens - m2BD.outputTokens),
                reasoningOutputTokens: max(0, total.reasoningOutputTokens - m1BD.reasoningOutputTokens - m2BD.reasoningOutputTokens),
                totalTokens: max(0, total.totalTokens - m1BD.totalTokens - m2BD.totalTokens)
            )

            let models = [
                ModelTokenSummary(modelName: "gpt-5.3-codex", breakdown: m1BD, estimatedAPICostUSD: CodexModelPricing.estimatedCostUSD(for: m1BD, modelName: "gpt-5.3-codex")),
                ModelTokenSummary(modelName: "o3", breakdown: m2BD, estimatedAPICostUSD: CodexModelPricing.estimatedCostUSD(for: m2BD, modelName: "o3")),
                ModelTokenSummary(modelName: "gpt-5-mini", breakdown: m3BD, estimatedAPICostUSD: CodexModelPricing.estimatedCostUSD(for: m3BD, modelName: "gpt-5-mini"))
            ]

            let totalCost = models.reduce(0.0) { $0 + $1.estimatedAPICostUSD }
            let cacheSavings = CodexModelPricing.estimatedCacheSavingsUSD(for: m1BD, modelName: "gpt-5.3-codex")
                + CodexModelPricing.estimatedCacheSavingsUSD(for: m2BD, modelName: "o3")
                + CodexModelPricing.estimatedCacheSavingsUSD(for: m3BD, modelName: "gpt-5-mini")

            let p1BD = TokenUsageBreakdown(
                inputTokens: Int(Double(total.inputTokens) * 0.56),
                cachedInputTokens: Int(Double(total.cachedInputTokens) * 0.58),
                outputTokens: Int(Double(total.outputTokens) * 0.54),
                reasoningOutputTokens: Int(Double(total.reasoningOutputTokens) * 0.55),
                totalTokens: Int(Double(total.totalTokens) * 0.56)
            )
            let p2BD = TokenUsageBreakdown(
                inputTokens: Int(Double(total.inputTokens) * 0.29),
                cachedInputTokens: Int(Double(total.cachedInputTokens) * 0.28),
                outputTokens: Int(Double(total.outputTokens) * 0.30),
                reasoningOutputTokens: Int(Double(total.reasoningOutputTokens) * 0.30),
                totalTokens: Int(Double(total.totalTokens) * 0.29)
            )
            let p3BD = TokenUsageBreakdown(
                inputTokens: max(0, total.inputTokens - p1BD.inputTokens - p2BD.inputTokens),
                cachedInputTokens: max(0, total.cachedInputTokens - p1BD.cachedInputTokens - p2BD.cachedInputTokens),
                outputTokens: max(0, total.outputTokens - p1BD.outputTokens - p2BD.outputTokens),
                reasoningOutputTokens: max(0, total.reasoningOutputTokens - p1BD.reasoningOutputTokens - p2BD.reasoningOutputTokens),
                totalTokens: max(0, total.totalTokens - p1BD.totalTokens - p2BD.totalTokens)
            )

            let projects = [
                ProjectTokenSummary(projectName: "QuotaBar", sessionCount: max(1, Int((Double(sessions) * 0.5).rounded())), breakdown: p1BD, estimatedAPICostUSD: totalCost * 0.56),
                ProjectTokenSummary(projectName: "backend-api", sessionCount: max(1, Int((Double(sessions) * 0.3).rounded())), breakdown: p2BD, estimatedAPICostUSD: totalCost * 0.29),
                ProjectTokenSummary(projectName: "ios-client", sessionCount: max(1, Int(scale.rounded())), breakdown: p3BD, estimatedAPICostUSD: totalCost * 0.15)
            ]

            return TokenRangeSummary(
                breakdown: total,
                sessionCount: sessions,
                estimatedAPICostUSD: totalCost,
                estimatedCacheSavingsUSD: cacheSavings,
                byModel: models,
                byProject: projects
            )
        }

        let sessions: [SessionTokenSummary] = [
            SessionTokenSummary(
                id: "demo-1",
                projectName: "QuotaBar",
                modelName: "gpt-5.3-codex",
                lastActiveAt: now.addingTimeInterval(-420),
                breakdown: TokenUsageBreakdown(inputTokens: 15_600_000, cachedInputTokens: 13_100_000, outputTokens: 540_000, reasoningOutputTokens: 190_000, totalTokens: 16_140_000)
            ),
            SessionTokenSummary(
                id: "demo-2",
                projectName: "ios-client",
                modelName: "gpt-5.3-codex",
                lastActiveAt: now.addingTimeInterval(-5_400),
                breakdown: TokenUsageBreakdown(inputTokens: 9_200_000, cachedInputTokens: 7_100_000, outputTokens: 320_000, reasoningOutputTokens: 120_000, totalTokens: 9_520_000)
            ),
            SessionTokenSummary(
                id: "demo-3",
                projectName: "backend-api",
                modelName: "o3",
                lastActiveAt: now.addingTimeInterval(-86_400),
                breakdown: TokenUsageBreakdown(inputTokens: 31_400_000, cachedInputTokens: 26_800_000, outputTokens: 980_000, reasoningOutputTokens: 380_000, totalTokens: 32_380_000)
            )
        ]

        let todaySummary = buildDemoRange(total: today, sessions: 3, scale: 1)
        let sevenDaySummary = buildDemoRange(total: sevenDay, sessions: 19, scale: 4)
        let thirtyDaySummary = buildDemoRange(total: thirtyDay, sessions: 64, scale: 12)

        return TokenUsageReport(
            todaySummary: todaySummary,
            last7DaysSummary: sevenDaySummary,
            last30DaysSummary: thirtyDaySummary,
            allTimeSummary: thirtyDaySummary,
            dailyLast7Days: dailySeries,
            recentSessions: sessions,
            scannedAt: now
        )
    }

    private func demoHistorySamples(accountKey: String, window: QuotaWindow, now: Date) -> [QuotaSample] {
        let current = window.remainingPercent
        let isPrimary = window.id == "codex-primary" || window.id.contains("5h")
        if isPrimary && current < 40 {
            let offsetsAndValues: [(TimeInterval, Double)] = [
                (-3600, min(100, current + 64)),
                (-2700, min(100, current + 48)),
                (-1800, min(100, current + 31)),
                (-900, min(100, current + 14)),
                (0, current)
            ]
            return offsetsAndValues.map { QuotaSample(timestamp: now.addingTimeInterval($0.0), remainingPercent: $0.1) }
        }
        let gentleOffsets: [(TimeInterval, Double)] = [
            (-7200, min(100, current + 6)),
            (-5400, min(100, current + 5)),
            (-3600, min(100, current + 3)),
            (-1800, min(100, current + 1.5)),
            (0, current)
        ]
        return gentleOffsets.map { QuotaSample(timestamp: now.addingTimeInterval($0.0), remainingPercent: $0.1) }
    }
}
