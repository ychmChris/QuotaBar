import Foundation

/// Supported AI quota providers.
public enum ProviderID: String, CaseIterable, Codable, Sendable, Identifiable {
    case codex
    case gemini

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .gemini: "Antigravity / Gemini"
        }
    }

    public var shortCode: String {
        switch self {
        case .codex: "C"
        case .gemini: "G"
        }
    }
}

/// Strategy for fetching Codex quota data.
public enum CodexSourceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case desktopAppServer
    case apiOnly
    case localLogsOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: L10n.text("自动（桌面端 App Server → auth.json → 本地日志）", en: "Auto (Desktop App Server → auth.json → Local Logs)")
        case .desktopAppServer: L10n.text("仅 Codex 桌面端 / CLI（app-server）", en: "Codex Desktop / CLI Only (app-server)")
        case .apiOnly: L10n.text("仅直接 API（~/.codex/auth.json）", en: "Direct API Only (~/.codex/auth.json)")
        case .localLogsOnly: L10n.text("仅本地日志（~/.codex/sessions）", en: "Local Session Logs Only (~/.codex/sessions)")
        }
    }
}

/// Strategy for fetching Antigravity / Gemini quota data.
public enum GeminiSourceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case auto
    case antigravityCLI
    case geminiCLIOAuth

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: L10n.text("自动（Antigravity agy → Gemini CLI OAuth）", en: "Auto (Antigravity agy → Gemini CLI OAuth)")
        case .antigravityCLI: L10n.text("仅 Antigravity 桌面端（agy usage）", en: "Antigravity Desktop Only (agy usage)")
        case .geminiCLIOAuth: L10n.text("仅 Gemini CLI（~/.gemini/oauth_creds.json）", en: "Gemini CLI Only (~/.gemini/oauth_creds.json)")
        }
    }
}

/// Provenance of a fetched quota snapshot.
public enum DataSourceKind: String, Codable, Sendable, Equatable {
    case desktopApp
    case liveAPI
    case localLogs
    case demo

    public var badgeText: String {
        switch self {
        case .desktopApp: L10n.text("桌面端直连", en: "Desktop App")
        case .liveAPI: L10n.text("实时 API", en: "Live API")
        case .localLogs: L10n.text("本地日志", en: "Local Logs")
        case .demo: L10n.text("演示数据", en: "Demo")
        }
    }
}

/// Controls how account email addresses are rendered in the UI.
public enum EmailDisplayMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case masked
    case full
    case hidden

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .masked: L10n.text("隐私脱敏（a***@gmail.com）", en: "Masked (a***@gmail.com)")
        case .full: L10n.text("完整显示", en: "Show Full Email")
        case .hidden: L10n.text("完全隐藏", en: "Hidden")
        }
    }
}

/// Formats account emails according to the user's privacy preference.
public enum EmailPrivacyFormatter {
    public static func format(_ rawEmail: String?, mode: EmailDisplayMode) -> String? {
        guard let rawEmail else { return nil }
        let trimmed = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        switch mode {
        case .hidden:
            return nil
        case .full:
            return trimmed
        case .masked:
            return mask(trimmed)
        }
    }

    /// Keeps only the first character before `@` plus `@domain` (e.g., `alice@gmail.com` -> `a***@gmail.com`).
    public static func mask(_ email: String) -> String {
        guard let atIndex = email.firstIndex(of: "@") else {
            guard let first = email.first else { return "***" }
            return "\(first)***"
        }
        let localPart = email[..<atIndex]
        let domainPart = email[atIndex...]
        guard let firstChar = localPart.first else {
            return "***\(domainPart)"
        }
        return "\(firstChar)***\(domainPart)"
    }
}

/// Visual severity derived from remaining quota percentage.
public enum QuotaHealth: String, Codable, Sendable, Equatable {
    case healthy
    case warning
    case critical
    case depleted

    public static func evaluate(
        remainingPercent: Double,
        warningThreshold: Double = 20,
        criticalThreshold: Double = 5
    ) -> QuotaHealth {
        if remainingPercent <= 0.5 {
            return .depleted
        }
        if remainingPercent <= criticalThreshold {
            return .critical
        }
        if remainingPercent <= warningThreshold {
            return .warning
        }
        return .healthy
    }
}

/// A single rate-limit / quota bucket (e.g., 5h window, 7d window, or Antigravity/Gemini model bucket).
public struct QuotaWindow: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String?
    /// Normalized percentage used in [0, 100].
    public let usedPercent: Double
    /// Remaining percentage in [0, 100].
    public var remainingPercent: Double {
        max(0, min(100, 100 - usedPercent))
    }
    /// Exact reset timestamp if known.
    public let resetsAt: Date?
    /// Duration of the rolling window in seconds, if known.
    public let windowSeconds: TimeInterval?
    /// Optional raw remaining count or group badge.
    public let remainingDetail: String?

    public init(
        id: String,
        title: String,
        subtitle: String? = nil,
        usedPercent: Double,
        resetsAt: Date? = nil,
        windowSeconds: TimeInterval? = nil,
        remainingDetail: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.usedPercent = max(0, min(100, usedPercent))
        self.resetsAt = resetsAt
        self.windowSeconds = windowSeconds
        self.remainingDetail = remainingDetail
    }
}

/// Optional account metadata decoded from desktop app / CLI auth responses.
public struct AccountInfo: Codable, Sendable, Equatable {
    public let email: String?
    public let planName: String?
    public let projectOrAccountID: String?

    public init(email: String? = nil, planName: String? = nil, projectOrAccountID: String? = nil) {
        self.email = email
        self.planName = planName
        self.projectOrAccountID = projectOrAccountID
    }
}

/// Optional token usage summary parsed from local session logs.
public struct TokenUsageSummary: Codable, Sendable, Equatable {
    public let inputTokens: Int
    public let cachedInputTokens: Int
    public let outputTokens: Int
    public let totalTokens: Int

    public init(inputTokens: Int, cachedInputTokens: Int = 0, outputTokens: Int, totalTokens: Int) {
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
    }
}

/// Point-in-time quota snapshot for a single provider.
public struct QuotaSnapshot: Codable, Sendable, Equatable {
    public let provider: ProviderID
    public let source: DataSourceKind
    public let account: AccountInfo
    public let windows: [QuotaWindow]
    public let tokenUsage: TokenUsageSummary?
    public let warningBanner: String?
    public let fetchedAt: Date

    public init(
        provider: ProviderID,
        source: DataSourceKind,
        account: AccountInfo = AccountInfo(),
        windows: [QuotaWindow],
        tokenUsage: TokenUsageSummary? = nil,
        warningBanner: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.provider = provider
        self.source = source
        self.account = account
        self.windows = windows
        self.tokenUsage = tokenUsage
        self.warningBanner = warningBanner
        self.fetchedAt = fetchedAt
    }

    /// Most constrained (lowest remaining percentage) window across this provider.
    public var mostConstrainedWindow: QuotaWindow? {
        windows.min(by: { $0.remainingPercent < $1.remainingPercent })
    }

    /// Minimum remaining percentage across all windows, or nil when no windows exist.
    public var lowestRemainingPercent: Double? {
        mostConstrainedWindow?.remainingPercent
    }
}

/// Typed errors surfaced cleanly to the UI.
public enum QuotaError: Error, LocalizedError, Sendable, Equatable {
    case binaryNotFound(provider: ProviderID, installCommand: String?, detail: String)
    case notAuthenticated(provider: ProviderID, detail: String)
    case tokenExpired(provider: ProviderID, detail: String)
    case rateLimited(provider: ProviderID, retryAfterSeconds: TimeInterval?)
    case httpError(provider: ProviderID, statusCode: Int, detail: String)
    case invalidResponse(provider: ProviderID, detail: String)
    case networkFailure(provider: ProviderID, detail: String)
    case noDataAvailable(provider: ProviderID, detail: String)

    public var errorDescription: String? {
        switch self {
        case .binaryNotFound(_, _, let detail):
            return detail
        case .notAuthenticated(_, let detail):
            return detail
        case .tokenExpired(_, let detail):
            return detail
        case .rateLimited(_, let retryAfter):
            if let seconds = retryAfter, seconds > 0 {
                return "请求触发限流（429），将在 \(Int(seconds)) 秒后自动重试。"
            }
            return "请求触发限流（429），已自动拉长刷新间隔。"
        case .httpError(_, let statusCode, let detail):
            return "接口返回 HTTP \(statusCode)：\(detail)"
        case .invalidResponse(_, let detail):
            return "返回格式无法解析：\(detail)"
        case .networkFailure(_, let detail):
            return "连接或执行失败：\(detail)"
        case .noDataAvailable(_, let detail):
            return detail
        }
    }

    public var isRateLimit: Bool {
        if case .rateLimited = self { return true }
        return false
    }

    public var suggestedInstallCommand: String? {
        if case .binaryNotFound(_, let command, _) = self {
            return command
        }
        return nil
    }
}

/// UI-facing load state for each provider.
public enum ProviderLoadState: Sendable, Equatable {
    case idle
    case loading(previous: QuotaSnapshot?)
    case loaded(QuotaSnapshot)
    case failed(QuotaError, previous: QuotaSnapshot?)

    public var snapshot: QuotaSnapshot? {
        switch self {
        case .idle:
            return nil
        case .loading(let previous):
            return previous
        case .loaded(let snapshot):
            return snapshot
        case .failed(_, let previous):
            return previous
        }
    }

    public var error: QuotaError? {
        if case .failed(let error, _) = self {
            return error
        }
        return nil
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}
