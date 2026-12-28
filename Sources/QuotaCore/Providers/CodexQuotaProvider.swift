import Foundation

public final class CodexQuotaProvider: QuotaProvider {
    public let id: ProviderID = .codex

    public static let usageEndpoint = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    private let homeURL: URL
    private let codexHomeOverride: URL?
    private let sourceMode: CodexSourceMode
    private let customBinaryPath: String?
    private let appServerTransport: CodexAppServerTransport
    private let httpClient: HTTPClient
    private let nowProvider: @Sendable () -> Date

    public init(
        homeURL: URL = CodexAuthReader.defaultHomeURL(),
        codexHomeOverride: URL? = nil,
        sourceMode: CodexSourceMode = .auto,
        customBinaryPath: String? = nil,
        appServerTransport: CodexAppServerTransport = StdioCodexAppServerTransport(),
        httpClient: HTTPClient = URLSessionHTTPClient(),
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.homeURL = homeURL
        self.codexHomeOverride = codexHomeOverride
        self.sourceMode = sourceMode
        self.customBinaryPath = customBinaryPath
        self.appServerTransport = appServerTransport
        self.httpClient = httpClient
        self.nowProvider = nowProvider
    }

    public convenience init(
        profile: CodexAccountProfile,
        sourceMode: CodexSourceMode = .auto,
        customBinaryPath: String? = nil,
        appServerTransport: CodexAppServerTransport = StdioCodexAppServerTransport(),
        httpClient: HTTPClient = URLSessionHTTPClient(),
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            homeURL: profile.resolvedHomeURL,
            codexHomeOverride: profile.explicitCodexHomeOverride,
            sourceMode: sourceMode,
            customBinaryPath: customBinaryPath,
            appServerTransport: appServerTransport,
            httpClient: httpClient,
            nowProvider: nowProvider
        )
    }

    public func fetchQuota() async throws -> QuotaSnapshot {
        switch sourceMode {
        case .desktopAppServer:
            return try await fetchFromDesktopAppServer()
        case .localLogsOnly:
            return try fetchFromLocalLogs(warningBanner: nil)
        case .apiOnly:
            return try await fetchFromLiveAPI()
        case .auto:
            return try await fetchAuto()
        }
    }

    private func fetchAuto() async throws -> QuotaSnapshot {
        var firstError: QuotaError?

        // 1. Prefer Codex Desktop App / CLI bundled `codex app-server` (supports Keychain + auth.json).
        if let binaryURL = CodexAppServerClient.locateBinary(customPath: customBinaryPath) {
            do {
                return try await fetchFromDesktopAppServer(using: binaryURL)
            } catch let error as QuotaError {
                firstError = error
            } catch {
                firstError = QuotaError.networkFailure(provider: .codex, detail: error.localizedDescription)
            }
        }

        // 2. Fall back to direct `wham/usage` if `~/.codex/auth.json` exists.
        do {
            return try await fetchFromLiveAPI()
        } catch let error as QuotaError {
            if firstError == nil { firstError = error }
        } catch {
            if firstError == nil {
                firstError = QuotaError.networkFailure(provider: .codex, detail: error.localizedDescription)
            }
        }

        // 3. Final fallback to local session JSONL logs (`~/.codex/sessions`).
        let fallbackBanner = firstError.map(fallbackMessage(for:)) ?? "当前展示本地会话日志缓存。"
        if let localSnapshot = try? fetchFromLocalLogs(warningBanner: fallbackBanner) {
            return localSnapshot
        }

        throw firstError ?? QuotaError.notAuthenticated(
            provider: .codex,
            detail: "未检测到 Codex 桌面端（/Applications/Codex.app）或 ~/.codex/auth.json。请先打开 Codex 桌面端登录账号。"
        )
    }

    // MARK: - Codex Desktop App / CLI App-Server (`account/rateLimits/read`)

    private func fetchFromDesktopAppServer(using resolvedURL: URL? = nil) async throws -> QuotaSnapshot {
        guard let binaryURL = resolvedURL ?? CodexAppServerClient.locateBinary(customPath: customBinaryPath) else {
            throw QuotaError.binaryNotFound(
                provider: .codex,
                installCommand: nil,
                detail: "未找到 Codex 桌面端内置可执行文件（/Applications/Codex.app/Contents/Resources/codex）或 codex 命令。可在设置中手动指定路径。"
            )
        }

        let rpcResult: CodexAppServerResult
        do {
            rpcResult = try await appServerTransport.queryRateLimitsAndAccount(
                executableURL: binaryURL,
                codexHomeOverride: codexHomeOverride,
                timeout: 12
            )
        } catch {
            throw QuotaError.networkFailure(provider: .codex, detail: error.localizedDescription)
        }

        let now = nowProvider()
        var snapshot = try CodexAppServerClient.parseRPCResult(rpcResult, now: now)

        // Optionally enrich with latest local token usage summary without failing if absent.
        if let local = CodexSessionParser.readLatestSession(from: homeURL, now: now),
           let usage = local.tokenUsage {
            snapshot = QuotaSnapshot(
                provider: snapshot.provider,
                source: snapshot.source,
                account: snapshot.account,
                windows: snapshot.windows,
                tokenUsage: usage,
                warningBanner: snapshot.warningBanner,
                fetchedAt: snapshot.fetchedAt
            )
        }
        return snapshot
    }

    // MARK: - Live API (`chatgpt.com/backend-api/wham/usage`)

    private func fetchFromLiveAPI() async throws -> QuotaSnapshot {
        let creds = try CodexAuthReader.readCredentials(from: homeURL)

        var request = URLRequest(url: Self.usageEndpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(creds.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("QuotaBar/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        if let accountID = creds.accountID, !accountID.isEmpty {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        let response: HTTPResponse
        do {
            response = try await httpClient.send(request)
        } catch {
            throw QuotaError.networkFailure(provider: .codex, detail: error.localizedDescription)
        }

        switch response.statusCode {
        case 200...299:
            let now = nowProvider()
            var snapshot = try Self.parseUsageAPIResponse(
                response.data,
                fallbackCredentials: creds,
                now: now
            )
            if let local = CodexSessionParser.readLatestSession(from: homeURL, now: now),
               let usage = local.tokenUsage {
                snapshot = QuotaSnapshot(
                    provider: snapshot.provider,
                    source: snapshot.source,
                    account: snapshot.account,
                    windows: snapshot.windows,
                    tokenUsage: usage,
                    warningBanner: snapshot.warningBanner,
                    fetchedAt: snapshot.fetchedAt
                )
            }
            return snapshot

        case 401, 403:
            throw QuotaError.tokenExpired(
                provider: .codex,
                detail: "Codex 登录态已过期（HTTP \(response.statusCode)），请打开 Codex 桌面端或运行 `codex login` 刷新。"
            )

        case 429:
            let retryAfter = response.headerValue(named: "Retry-After").flatMap(TimeInterval.init)
            throw QuotaError.rateLimited(provider: .codex, retryAfterSeconds: retryAfter)

        default:
            let snippet = String(data: response.data.prefix(200), encoding: .utf8) ?? ""
            throw QuotaError.httpError(
                provider: .codex,
                statusCode: response.statusCode,
                detail: snippet.isEmpty ? "未知错误" : snippet
            )
        }
    }

    // MARK: - Local Logs Fallback

    private func fetchFromLocalLogs(warningBanner: String?) throws -> QuotaSnapshot {
        let now = nowProvider()
        guard let session = CodexSessionParser.readLatestSession(from: homeURL, now: now) else {
            throw QuotaError.noDataAvailable(
                provider: .codex,
                detail: "未在 \(homeURL.appendingPathComponent("sessions").path) 中找到带额度信息的 Codex 会话日志。"
            )
        }

        let creds = try? CodexAuthReader.readCredentials(from: homeURL)
        let plan = Self.formatPlanName(session.planType ?? creds?.planType)
        let banner: String?
        if let warningBanner {
            banner = warningBanner
        } else if session.hadRolledOverWindow {
            banner = "本地日志中的窗口重置时间已过，已按重置后估算。"
        } else {
            banner = nil
        }

        return QuotaSnapshot(
            provider: .codex,
            source: .localLogs,
            account: AccountInfo(
                email: creds?.email,
                planName: plan,
                projectOrAccountID: creds?.accountID
            ),
            windows: session.windows,
            tokenUsage: session.tokenUsage,
            warningBanner: banner,
            fetchedAt: now
        )
    }

    private func fallbackMessage(for error: QuotaError) -> String {
        switch error {
        case .tokenExpired:
            return "实时 Token 已过期，当前显示本地日志缓存。"
        case .rateLimited:
            return "实时接口触发限流，已回退至本地日志。"
        case .notAuthenticated:
            return "未获取到实时登录态，当前展示本地会话日志。"
        default:
            return "桌面端/实时接口暂不可用，已回退至本地日志。"
        }
    }

    // MARK: - Usage JSON Decoding

    private struct WhamUsageResponse: Decodable {
        let email: String?
        let accountID: String?
        let planType: String?
        let rateLimit: WhamRateLimit?
        let codeReviewRateLimit: WhamRateLimit?

        enum CodingKeys: String, CodingKey {
            case email
            case accountID = "account_id"
            case planType = "plan_type"
            case rateLimit = "rate_limit"
            case codeReviewRateLimit = "code_review_rate_limit"
        }
    }

    private struct WhamRateLimit: Decodable {
        let allowed: Bool?
        let limitReached: Bool?
        let primaryWindow: WhamWindow?
        let secondaryWindow: WhamWindow?

        enum CodingKeys: String, CodingKey {
            case allowed
            case limitReached = "limit_reached"
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
        }
    }

    private struct WhamWindow: Decodable {
        let usedPercent: Double?
        let limitWindowSeconds: Double?
        let resetAfterSeconds: Double?
        let resetAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case limitWindowSeconds = "limit_window_seconds"
            case resetAfterSeconds = "reset_after_seconds"
            case resetAt = "reset_at"
        }

        func resolvedResetDate(now: Date) -> Date? {
            if let resetAt, resetAt > 0 {
                let seconds = resetAt > 1e12 ? resetAt / 1000.0 : resetAt
                return Date(timeIntervalSince1970: seconds)
            }
            if let resetAfterSeconds, resetAfterSeconds > 0 {
                return now.addingTimeInterval(resetAfterSeconds)
            }
            return nil
        }
    }

    public static func parseUsageAPIResponse(
        _ data: Data,
        fallbackCredentials: CodexCredentials? = nil,
        now: Date = Date()
    ) throws -> QuotaSnapshot {
        let decoded: WhamUsageResponse
        do {
            decoded = try JSONDecoder().decode(WhamUsageResponse.self, from: data)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .codex,
                detail: "wham/usage 解析失败：\(error.localizedDescription)"
            )
        }

        var windows: [QuotaWindow] = []

        if let primary = decoded.rateLimit?.primaryWindow, let used = primary.usedPercent {
            let duration = primary.limitWindowSeconds ?? 18_000
            windows.append(
                QuotaWindow(
                    id: "codex-primary",
                    title: TimeFormatting.windowLabel(seconds: duration, fallback: "5h 窗口"),
                    subtitle: "短期滚动限额",
                    usedPercent: used,
                    resetsAt: primary.resolvedResetDate(now: now),
                    windowSeconds: duration
                )
            )
        }

        if let secondary = decoded.rateLimit?.secondaryWindow, let used = secondary.usedPercent {
            let duration = secondary.limitWindowSeconds ?? 604_800
            windows.append(
                QuotaWindow(
                    id: "codex-secondary",
                    title: TimeFormatting.windowLabel(seconds: duration, fallback: "7d 周期"),
                    subtitle: "每周总限额",
                    usedPercent: used,
                    resetsAt: secondary.resolvedResetDate(now: now),
                    windowSeconds: duration
                )
            )
        }

        if let reviewPrimary = decoded.codeReviewRateLimit?.primaryWindow, let used = reviewPrimary.usedPercent {
            let duration = reviewPrimary.limitWindowSeconds
            windows.append(
                QuotaWindow(
                    id: "codex-review",
                    title: "Code Review",
                    subtitle: TimeFormatting.windowLabel(seconds: duration, fallback: "审查限额"),
                    usedPercent: used,
                    resetsAt: reviewPrimary.resolvedResetDate(now: now),
                    windowSeconds: duration
                )
            )
        }

        guard !windows.isEmpty else {
            throw QuotaError.noDataAvailable(
                provider: .codex,
                detail: "wham/usage 返回中未包含 rate_limit 窗口数据。"
            )
        }

        let warning: String? = (decoded.rateLimit?.limitReached == true) ? "当前已触发限流，请等待窗口重置。" : nil

        return QuotaSnapshot(
            provider: .codex,
            source: .liveAPI,
            account: AccountInfo(
                email: decoded.email ?? fallbackCredentials?.email,
                planName: Self.formatPlanName(decoded.planType ?? fallbackCredentials?.planType),
                projectOrAccountID: decoded.accountID ?? fallbackCredentials?.accountID
            ),
            windows: windows,
            warningBanner: warning,
            fetchedAt: now
        )
    }

    public static func formatPlanName(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "prolite": return "Pro Lite"
        case "team": return "Team"
        case "business": return "Business"
        case "enterprise": return "Enterprise"
        case "free": return "Free"
        case "go": return "Go"
        case "edu": return "Edu"
        default: return raw.capitalized
        }
    }
}
