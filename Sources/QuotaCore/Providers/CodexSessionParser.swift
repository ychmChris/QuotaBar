import Foundation

public struct CodexSessionSnapshot: Sendable, Equatable {
    public let windows: [QuotaWindow]
    public let planType: String?
    public let tokenUsage: TokenUsageSummary?
    public let sessionDate: Date?
    public let hadRolledOverWindow: Bool
}

public enum CodexSessionParser {
    private struct EventEnvelope: Decodable {
        let type: String?
        let timestamp: String?
        let payload: TokenCountPayload?
    }

    private struct TokenCountPayload: Decodable {
        let type: String?
        let info: TokenInfo?
        let rateLimits: SessionRateLimits?

        enum CodingKeys: String, CodingKey {
            case type
            case info
            case rateLimits = "rate_limits"
        }
    }

    private struct TokenInfo: Decodable {
        let totalTokenUsage: RawTokenUsage?

        enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
        }
    }

    private struct RawTokenUsage: Decodable {
        let inputTokens: Int?
        let cachedInputTokens: Int?
        let outputTokens: Int?
        let totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case outputTokens = "output_tokens"
            case totalTokens = "total_tokens"
        }
    }

    private struct SessionRateLimits: Decodable {
        let primary: SessionRateWindow?
        let secondary: SessionRateWindow?
        let primaryWindow: SessionRateWindow?
        let secondaryWindow: SessionRateWindow?
        let planType: String?

        enum CodingKeys: String, CodingKey {
            case primary
            case secondary
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
            case planType = "plan_type"
        }
    }

    private struct SessionRateWindow: Decodable {
        let usedPercent: Double?
        let resetsAt: Double?
        let resetAt: Double?
        let windowMinutes: Double?
        let limitWindowSeconds: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent = "used_percent"
            case resetsAt = "resets_at"
            case resetAt = "reset_at"
            case windowMinutes = "window_minutes"
            case limitWindowSeconds = "limit_window_seconds"
        }

        var resolvedResetDate: Date? {
            let epoch = resetsAt ?? resetAt
            guard let epoch, epoch > 0 else { return nil }
            // Defensively support milliseconds if ever emitted.
            let seconds = epoch > 1e12 ? epoch / 1000.0 : epoch
            return Date(timeIntervalSince1970: seconds)
        }

        var resolvedWindowSeconds: TimeInterval? {
            if let limitWindowSeconds, limitWindowSeconds > 0 {
                return limitWindowSeconds
            }
            if let windowMinutes, windowMinutes > 0 {
                return windowMinutes * 60
            }
            return nil
        }
    }

    /// Scans `<codexHome>/sessions/` for the most recent JSONL rollout containing `rate_limits`.
    public static func readLatestSession(
        from homeURL: URL,
        now: Date = Date(),
        maxFilesToInspect: Int = 12
    ) -> CodexSessionSnapshot? {
        let sessionsDir = homeURL.appendingPathComponent("sessions", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sessionsDir.path) else {
            return nil
        }

        let candidates = recentSessionFiles(in: sessionsDir, limit: maxFilesToInspect)
        for fileURL in candidates {
            guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else {
                continue
            }
            if let parsed = parseJSONLContent(content, now: now) {
                return parsed
            }
        }
        return nil
    }

    /// Parses JSONL text from tail to head, returning the newest `token_count` event carrying `rate_limits`.
    public static func parseJSONLContent(_ content: String, now: Date = Date()) -> CodexSessionSnapshot? {
        let lines = content.split(whereSeparator: \.isNewline)
        let decoder = JSONDecoder()

        for rawLine in lines.reversed() {
            guard rawLine.contains("rate_limits") else { continue }
            guard let data = rawLine.data(using: .utf8),
                  let event = try? decoder.decode(EventEnvelope.self, from: data),
                  let payload = event.payload,
                  payload.type == "token_count",
                  let limits = payload.rateLimits else {
                continue
            }

            let primary = limits.primary ?? limits.primaryWindow
            let secondary = limits.secondary ?? limits.secondaryWindow

            var windows: [QuotaWindow] = []
            var hadRollover = false

            if let primary, let rawUsed = primary.usedPercent {
                let resetDate = primary.resolvedResetDate
                let rolledOver = resetDate.map { $0 <= now } ?? false
                if rolledOver { hadRollover = true }
                let windowSeconds = primary.resolvedWindowSeconds ?? 18_000
                windows.append(
                    QuotaWindow(
                        id: "codex-primary",
                        title: TimeFormatting.windowLabel(seconds: windowSeconds, fallback: "5h 窗口"),
                        usedPercent: rolledOver ? 0 : rawUsed,
                        resetsAt: rolledOver ? nil : resetDate,
                        windowSeconds: windowSeconds
                    )
                )
            }

            if let secondary, let rawUsed = secondary.usedPercent {
                let resetDate = secondary.resolvedResetDate
                let rolledOver = resetDate.map { $0 <= now } ?? false
                if rolledOver { hadRollover = true }
                let windowSeconds = secondary.resolvedWindowSeconds ?? 604_800
                windows.append(
                    QuotaWindow(
                        id: "codex-secondary",
                        title: TimeFormatting.windowLabel(seconds: windowSeconds, fallback: "7d 周期"),
                        usedPercent: rolledOver ? 0 : rawUsed,
                        resetsAt: rolledOver ? nil : resetDate,
                        windowSeconds: windowSeconds
                    )
                )
            }

            guard !windows.isEmpty else { continue }

            let tokenUsage: TokenUsageSummary?
            if let usage = payload.info?.totalTokenUsage,
               let input = usage.inputTokens,
               let output = usage.outputTokens {
                let total = usage.totalTokens ?? (input + output)
                tokenUsage = TokenUsageSummary(
                    inputTokens: input,
                    cachedInputTokens: usage.cachedInputTokens ?? 0,
                    outputTokens: output,
                    totalTokens: total
                )
            } else {
                tokenUsage = nil
            }

            let sessionDate = event.timestamp.flatMap(TimeFormatting.parseISO8601)
            return CodexSessionSnapshot(
                windows: windows,
                planType: limits.planType,
                tokenUsage: tokenUsage,
                sessionDate: sessionDate,
                hadRolledOverWindow: hadRollover
            )
        }

        return nil
    }

    private static func recentSessionFiles(in directory: URL, limit: Int) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [(url: URL, modified: Date)] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension.lowercased() == "jsonl" else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            files.append((fileURL, values?.contentModificationDate ?? .distantPast))
        }

        files.sort { $0.modified > $1.modified }
        return files.prefix(limit).map(\.url)
    }
}
