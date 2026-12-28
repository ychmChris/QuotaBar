import Foundation

/// Fetches Antigravity Desktop App / CLI quota using the official `agy usage --json` command,
/// which shares the desktop app's Google OAuth Keychain login seamlessly.
public final class AntigravityQuotaProvider: QuotaProvider {
    public let id: ProviderID = .gemini

    public static let installCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"

    public static let defaultCandidatePaths: [String] = [
        "~/.local/bin/agy",
        "/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
        "/Applications/Antigravity.app/Contents/Resources/bin/agy",
        "~/Applications/Antigravity.app/Contents/Resources/app/bin/agy",
        "~/.antigravity/antigravity/bin/agy",
        "/opt/homebrew/bin/agy",
        "/usr/local/bin/agy"
    ]

    private let customBinaryPath: String?
    private let customProxyURL: String?
    private let subprocessRunner: SubprocessRunner
    private let nowProvider: @Sendable () -> Date

    public init(
        customBinaryPath: String? = nil,
        customProxyURL: String? = nil,
        subprocessRunner: SubprocessRunner = DefaultSubprocessRunner(),
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.customBinaryPath = customBinaryPath
        self.customProxyURL = customProxyURL
        self.subprocessRunner = subprocessRunner
        self.nowProvider = nowProvider
    }

    public static func locateBinary(customPath: String? = nil) -> URL? {
        ExecutableLocator.locate(
            customPath: customPath,
            explicitCandidates: defaultCandidatePaths,
            binaryName: "agy"
        )
    }

    public func fetchQuota() async throws -> QuotaSnapshot {
        guard let binaryURL = Self.locateBinary(customPath: customBinaryPath) else {
            throw QuotaError.binaryNotFound(
                provider: .gemini,
                installCommand: Self.installCommand,
                detail: "未检测到 agy 命令。Antigravity 桌面端与 agy 共享 Google 登录态，安装 agy 后无需重新登录即可直接读取实时额度。"
            )
        }

        let output: ProcessOutput
        do {
            let proxyEnv = SystemProxyDetector.proxyEnvironment(customProxyURL: customProxyURL)
            output = try await subprocessRunner.run(
                executableURL: binaryURL,
                arguments: ["usage", "--json"],
                extraEnvironment: proxyEnv,
                timeout: 25
            )
        } catch {
            throw QuotaError.networkFailure(provider: .gemini, detail: error.localizedDescription)
        }

        guard output.exitCode == 0 else {
            let combined = (output.stderrString + "\n" + output.stdoutString)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if combined.localizedCaseInsensitiveContains("not currently available in your location")
                || combined.localizedCaseInsensitiveContains("eligibility check failed") {
                let detected = SystemProxyDetector.detectSystemProxy().summary
                let proxyHint: String
                if let custom = customProxyURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
                    proxyHint = "当前代理（\(custom)）所在地区不可用，请切换至支持地区的代理节点。"
                } else if let detected {
                    proxyHint = "已自动使用系统代理（\(detected)），但当前出口地区不支持 Antigravity，请切换代理节点或在设置中指定代理地址。"
                } else {
                    proxyHint = "未检测到系统代理，请开启系统代理（或 TUN 全局模式）或在「设置 → 数据源」中填入代理地址（如 http://127.0.0.1:7890）。"
                }
                throw QuotaError.networkFailure(
                    provider: .gemini,
                    detail: "地区限制（\(proxyHint)）"
                )
            }
            if combined.localizedCaseInsensitiveContains("login")
                || combined.localizedCaseInsensitiveContains("auth")
                || combined.localizedCaseInsensitiveContains("sign in") {
                throw QuotaError.notAuthenticated(
                    provider: .gemini,
                    detail: "Antigravity 尚未登录或登录态失效，请先打开 Antigravity 桌面端登录 Google 账号（或运行 `agy login`）。"
                )
            }
            if combined.localizedCaseInsensitiveContains("429")
                || combined.localizedCaseInsensitiveContains("rate limit")
                || combined.localizedCaseInsensitiveContains("resource_exhausted") {
                throw QuotaError.rateLimited(provider: .gemini, retryAfterSeconds: nil)
            }
            let snippet = String(combined.prefix(220))
            throw QuotaError.networkFailure(
                provider: .gemini,
                detail: snippet.isEmpty ? "agy usage --json 执行失败（退出码 \(output.exitCode)）。" : snippet
            )
        }

        // Trim any non-JSON preamble lines defensively before decoding.
        let jsonData = Self.extractJSONPayload(from: output.stdout)
        return try Self.parseAgyUsageJSON(jsonData, now: nowProvider())
    }

    // MARK: - JSON Parsing

    private struct TopLevelResponse: Decodable {
        let status: String?
        let error: String?
        let message: String?
        let command: CommandObject?
        let data: UsageData?
        let groups: [UsageGroup]?
        let quota: [String: StatuslineBucket]?
        let email: String?
        let plan: String?
        let tier: String?

        enum CodingKeys: String, CodingKey {
            case status, error, message, command, data, groups, quota, email, plan, tier
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.status = try container.decodeIfPresent(String.self, forKey: .status)
            self.error = try container.decodeIfPresent(String.self, forKey: .error)
            self.message = try container.decodeIfPresent(String.self, forKey: .message)
            // `command` can be an object (`{"name":"usage","data":{...}}`) or a plain string (`"usage"`).
            self.command = try? container.decodeIfPresent(CommandObject.self, forKey: .command)
            self.data = try container.decodeIfPresent(UsageData.self, forKey: .data)
            self.groups = try container.decodeIfPresent([UsageGroup].self, forKey: .groups)
            self.quota = try container.decodeIfPresent([String: StatuslineBucket].self, forKey: .quota)
            self.email = try container.decodeIfPresent(String.self, forKey: .email)
            self.plan = try container.decodeIfPresent(String.self, forKey: .plan)
            self.tier = try container.decodeIfPresent(String.self, forKey: .tier)
        }
    }

    private struct CommandObject: Decodable {
        let name: String?
        let data: UsageData?
    }

    private struct UsageData: Decodable {
        let groups: [UsageGroup]?
        let email: String?
        let plan: String?
        let tier: String?
    }

    private struct UsageGroup: Decodable {
        let name: String?
        let buckets: [UsageBucket]?
    }

    private struct UsageBucket: Decodable {
        let id: String?
        let name: String?
        let window: String?
        let remainingFraction: Double?
        let remainingPercent: Double?
        let usedPercent: Double?
        let resetTime: String?
        let resetInSeconds: Double?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case window
            case remainingFraction = "remaining_fraction"
            case remainingFractionCamel = "remainingFraction"
            case remainingPercent = "remaining_percent"
            case usedPercent = "used_percent"
            case resetTime = "reset_time"
            case resetTimeCamel = "resetTime"
            case resetInSeconds = "reset_in_seconds"
            case resetInSecondsCamel = "resetInSeconds"
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decodeIfPresent(String.self, forKey: .id)
            self.name = try c.decodeIfPresent(String.self, forKey: .name)
            self.window = try c.decodeIfPresent(String.self, forKey: .window)
            self.remainingFraction = try c.decodeIfPresent(Double.self, forKey: .remainingFraction)
                ?? c.decodeIfPresent(Double.self, forKey: .remainingFractionCamel)
            self.remainingPercent = try c.decodeIfPresent(Double.self, forKey: .remainingPercent)
            self.usedPercent = try c.decodeIfPresent(Double.self, forKey: .usedPercent)
            self.resetTime = try c.decodeIfPresent(String.self, forKey: .resetTime)
                ?? c.decodeIfPresent(String.self, forKey: .resetTimeCamel)
            self.resetInSeconds = try c.decodeIfPresent(Double.self, forKey: .resetInSeconds)
                ?? c.decodeIfPresent(Double.self, forKey: .resetInSecondsCamel)
        }
    }

    private struct StatuslineBucket: Decodable {
        let remainingFraction: Double?
        let resetTime: String?
        let resetInSeconds: Double?

        enum CodingKeys: String, CodingKey {
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
            case resetInSeconds = "reset_in_seconds"
        }
    }

    public static func parseAgyUsageJSON(_ data: Data, now: Date = Date()) throws -> QuotaSnapshot {
        let decoded: TopLevelResponse
        do {
            decoded = try JSONDecoder().decode(TopLevelResponse.self, from: data)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .gemini,
                detail: "agy usage --json 返回解析失败：\(error.localizedDescription)"
            )
        }

        if let status = decoded.status?.uppercased(), status != "SUCCESS" && status != "OK" {
            let detail = decoded.error ?? decoded.message ?? "状态码：\(status)"
            if detail.localizedCaseInsensitiveContains("auth") || detail.localizedCaseInsensitiveContains("login") {
                throw QuotaError.notAuthenticated(provider: .gemini, detail: "Antigravity 未登录：\(detail)")
            }
            throw QuotaError.networkFailure(provider: .gemini, detail: "agy usage 返回异常：\(detail)")
        }

        let resolvedData = decoded.command?.data ?? decoded.data
        let groups = resolvedData?.groups ?? decoded.groups

        var windows: [QuotaWindow] = []

        if let groups, !groups.isEmpty {
            let sortedGroups = groups.sorted { groupSortRank($0.name ?? "") < groupSortRank($1.name ?? "") }
            for group in sortedGroups {
                let groupName = shortGroupName(group.name ?? "")
                let buckets = (group.buckets ?? []).sorted {
                    windowSortRank($0.window ?? $0.id ?? "") < windowSortRank($1.window ?? $1.id ?? "")
                }

                for bucket in buckets {
                    let usedPercent = resolveUsedPercent(
                        remainingFraction: bucket.remainingFraction,
                        remainingPercent: bucket.remainingPercent,
                        usedPercent: bucket.usedPercent
                    )
                    let resetDate = resolveResetDate(
                        isoString: bucket.resetTime,
                        resetInSeconds: bucket.resetInSeconds,
                        now: now
                    )
                    let windowLabel = friendlyWindowLabel(window: bucket.window, fallbackName: bucket.name, id: bucket.id)
                    let title = groupName.isEmpty ? windowLabel : "\(groupName) · \(windowLabel)"
                    let bucketID = bucket.id ?? "\(groupName)-\(windowLabel)"

                    windows.append(
                        QuotaWindow(
                            id: "agy-\(bucketID)",
                            title: title,
                            subtitle: group.name,
                            usedPercent: usedPercent,
                            resetsAt: resetDate
                        )
                    )
                }
            }
        } else if let quotaMap = decoded.quota, !quotaMap.isEmpty {
            // Also support Antigravity statusline JSON payload format.
            for (key, bucket) in quotaMap.sorted(by: { $0.key < $1.key }) {
                let used = resolveUsedPercent(
                    remainingFraction: bucket.remainingFraction,
                    remainingPercent: nil,
                    usedPercent: nil
                )
                let resetDate = resolveResetDate(
                    isoString: bucket.resetTime,
                    resetInSeconds: bucket.resetInSeconds,
                    now: now
                )
                windows.append(
                    QuotaWindow(
                        id: "agy-\(key)",
                        title: friendlyStatuslineKey(key),
                        usedPercent: used,
                        resetsAt: resetDate
                    )
                )
            }
        }

        guard !windows.isEmpty else {
            throw QuotaError.noDataAvailable(
                provider: .gemini,
                detail: "agy usage --json 未返回任何模型额度分组（groups 为空）。"
            )
        }

        let email = resolvedData?.email ?? decoded.email
        let plan = resolvedData?.plan ?? resolvedData?.tier ?? decoded.plan ?? decoded.tier ?? "Antigravity"

        return QuotaSnapshot(
            provider: .gemini,
            source: .desktopApp,
            account: AccountInfo(email: email, planName: plan),
            windows: windows,
            fetchedAt: now
        )
    }

    // MARK: - Helpers

    private static func extractJSONPayload(from data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8),
              let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            return data
        }
        return Data(text[firstBrace...lastBrace].utf8)
    }

    private static func resolveUsedPercent(
        remainingFraction: Double?,
        remainingPercent: Double?,
        usedPercent: Double?
    ) -> Double {
        if let fraction = remainingFraction {
            let normalized = fraction > 1.0 ? fraction / 100.0 : fraction
            return max(0, min(100, (1.0 - normalized) * 100.0))
        }
        if let remPct = remainingPercent {
            return max(0, min(100, 100.0 - remPct))
        }
        if let used = usedPercent {
            return max(0, min(100, used))
        }
        return 0
    }

    private static func resolveResetDate(
        isoString: String?,
        resetInSeconds: Double?,
        now: Date
    ) -> Date? {
        if let isoString, let parsed = TimeFormatting.parseISO8601(isoString) {
            // Untouched Antigravity buckets emit Unix epoch 0 ("1970-01-01T00:00:00Z").
            if parsed.timeIntervalSince1970 > 1 {
                return parsed
            }
        }
        if let resetInSeconds, resetInSeconds > 0 {
            return now.addingTimeInterval(resetInSeconds)
        }
        return nil
    }

    private static func groupSortRank(_ name: String) -> Int {
        let lower = name.lowercased()
        if lower.contains("gemini") { return 0 }
        if lower.contains("claude") || lower.contains("gpt") || lower.contains("3p") { return 1 }
        return 2
    }

    private static func windowSortRank(_ window: String) -> Int {
        let lower = window.lowercased()
        if lower.contains("5h") || lower.contains("five") || lower.contains("hour") { return 0 }
        if lower.contains("day") || lower.contains("24h") { return 1 }
        if lower.contains("week") || lower.contains("7d") { return 2 }
        return 3
    }

    private static func shortGroupName(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("gemini") { return "Gemini" }
        if lower.contains("claude") && lower.contains("gpt") { return "Claude / GPT" }
        if lower.contains("claude") { return "Claude" }
        if lower.contains("gpt") { return "GPT" }
        return raw
    }

    private static func friendlyWindowLabel(window: String?, fallbackName: String?, id: String?) -> String {
        let raw = (window ?? id ?? fallbackName ?? "").lowercased()
        if raw.contains("5h") || raw.contains("five hour") { return "5h 窗口" }
        if raw.contains("weekly") || raw.contains("7d") { return "7d 周期" }
        if raw.contains("daily") || raw.contains("24h") { return "24h 周期" }
        if let window, !window.isEmpty { return window }
        return fallbackName ?? "额度"
    }

    private static func friendlyStatuslineKey(_ key: String) -> String {
        let lower = key.lowercased()
        if lower == "gemini-5h" { return "Gemini · 5h 窗口" }
        if lower == "gemini-weekly" { return "Gemini · 7d 周期" }
        if lower == "3p-5h" { return "Claude / GPT · 5h 窗口" }
        if lower == "3p-weekly" { return "Claude / GPT · 7d 周期" }
        return key
    }
}
