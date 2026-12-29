import Foundation

/// Aggregated token counts with OpenAI/Codex semantics where `inputTokens` includes `cachedInputTokens`,
/// and `outputTokens` includes `reasoningOutputTokens`.
public struct TokenUsageBreakdown: Codable, Sendable, Equatable {
    public var inputTokens: Int
    public var cachedInputTokens: Int
    public var outputTokens: Int
    public var reasoningOutputTokens: Int
    public var totalTokens: Int

    public static let zero = TokenUsageBreakdown()

    public init(
        inputTokens: Int = 0,
        cachedInputTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningOutputTokens: Int = 0,
        totalTokens: Int = 0
    ) {
        self.inputTokens = max(0, inputTokens)
        self.cachedInputTokens = max(0, cachedInputTokens)
        self.outputTokens = max(0, outputTokens)
        self.reasoningOutputTokens = max(0, reasoningOutputTokens)
        self.totalTokens = max(0, totalTokens)
    }

    /// Fresh (non-cached) input tokens.
    public var uncachedInputTokens: Int {
        max(0, inputTokens - cachedInputTokens)
    }

    /// Clamped cached input tokens (never exceeds `inputTokens`).
    public var effectiveCachedInputTokens: Int {
        min(cachedInputTokens, inputTokens)
    }

    /// Percentage of input tokens served from prompt cache in [0, 100].
    public var cacheHitRatePercent: Double {
        guard inputTokens > 0 else { return 0 }
        return min(100, max(0, Double(effectiveCachedInputTokens) / Double(inputTokens) * 100.0))
    }

    public mutating func add(_ other: TokenUsageBreakdown) {
        inputTokens += other.inputTokens
        cachedInputTokens += other.cachedInputTokens
        outputTokens += other.outputTokens
        reasoningOutputTokens += other.reasoningOutputTokens
        totalTokens += other.totalTokens
    }

    public static func + (lhs: TokenUsageBreakdown, rhs: TokenUsageBreakdown) -> TokenUsageBreakdown {
        TokenUsageBreakdown(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            cachedInputTokens: lhs.cachedInputTokens + rhs.cachedInputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            reasoningOutputTokens: lhs.reasoningOutputTokens + rhs.reasoningOutputTokens,
            totalTokens: lhs.totalTokens + rhs.totalTokens
        )
    }
}

/// Published OpenAI API per-1M-token rates (USD) used to estimate equivalent API value of subscription usage.
public struct ModelTokenRates: Sendable, Equatable {
    public let inputPerMillionUSD: Double
    public let cachedInputPerMillionUSD: Double
    public let outputPerMillionUSD: Double

    public init(
        inputPerMillionUSD: Double,
        cachedInputPerMillionUSD: Double,
        outputPerMillionUSD: Double
    ) {
        self.inputPerMillionUSD = inputPerMillionUSD
        self.cachedInputPerMillionUSD = cachedInputPerMillionUSD
        self.outputPerMillionUSD = outputPerMillionUSD
    }

    /// Computes equivalent API cost in USD honoring prompt-cache discounted rates.
    public func costUSD(for breakdown: TokenUsageBreakdown) -> Double {
        let million = 1_000_000.0
        let uncachedCost = (Double(breakdown.uncachedInputTokens) / million) * inputPerMillionUSD
        let cachedCost = (Double(breakdown.effectiveCachedInputTokens) / million) * cachedInputPerMillionUSD
        let outputCost = (Double(breakdown.outputTokens) / million) * outputPerMillionUSD
        return max(0, uncachedCost + cachedCost + outputCost)
    }

    /// Computes how much USD was saved thanks to prompt caching versus paying full uncached input rates.
    public func cacheSavingsUSD(for breakdown: TokenUsageBreakdown) -> Double {
        let diffPerMillion = max(0, inputPerMillionUSD - cachedInputPerMillionUSD)
        return (Double(breakdown.effectiveCachedInputTokens) / 1_000_000.0) * diffPerMillion
    }
}

/// Maps Codex / OpenAI model identifiers to reference public API pricing.
public enum CodexModelPricing {
    /// Standard GPT-5 / Codex flagship baseline ($1.25 / $0.125 cached / $10.00 per 1M).
    public static let defaultCodexRates = ModelTokenRates(
        inputPerMillionUSD: 1.25,
        cachedInputPerMillionUSD: 0.125,
        outputPerMillionUSD: 10.00
    )

    public static func rates(for modelName: String?) -> ModelTokenRates {
        guard let raw = modelName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return defaultCodexRates
        }

        if raw.contains("nano") {
            return ModelTokenRates(inputPerMillionUSD: 0.05, cachedInputPerMillionUSD: 0.005, outputPerMillionUSD: 0.40)
        }
        if raw.contains("gpt-5") && raw.contains("mini") || raw.contains("codex-mini") {
            return ModelTokenRates(inputPerMillionUSD: 0.25, cachedInputPerMillionUSD: 0.025, outputPerMillionUSD: 2.00)
        }
        if raw.contains("o4-mini") || raw.contains("o3-mini") {
            return ModelTokenRates(inputPerMillionUSD: 1.10, cachedInputPerMillionUSD: 0.275, outputPerMillionUSD: 4.40)
        }
        if raw.contains("o3-pro") {
            return ModelTokenRates(inputPerMillionUSD: 20.00, cachedInputPerMillionUSD: 5.00, outputPerMillionUSD: 80.00)
        }
        if raw == "o3" || raw.hasPrefix("o3-") {
            return ModelTokenRates(inputPerMillionUSD: 2.00, cachedInputPerMillionUSD: 0.50, outputPerMillionUSD: 8.00)
        }
        if raw.contains("gpt-5.4") || raw.contains("gpt-5.3") || raw.contains("gpt-5.2") {
            return ModelTokenRates(inputPerMillionUSD: 1.75, cachedInputPerMillionUSD: 0.175, outputPerMillionUSD: 14.00)
        }
        if raw.contains("gpt-5") {
            return defaultCodexRates
        }
        if raw.contains("gpt-4.1-mini") {
            return ModelTokenRates(inputPerMillionUSD: 0.40, cachedInputPerMillionUSD: 0.10, outputPerMillionUSD: 1.60)
        }
        if raw.contains("gpt-4.1") {
            return ModelTokenRates(inputPerMillionUSD: 2.00, cachedInputPerMillionUSD: 0.50, outputPerMillionUSD: 8.00)
        }
        if raw.contains("gpt-4o-mini") {
            return ModelTokenRates(inputPerMillionUSD: 0.15, cachedInputPerMillionUSD: 0.075, outputPerMillionUSD: 0.60)
        }
        if raw.contains("gpt-4o") {
            return ModelTokenRates(inputPerMillionUSD: 2.50, cachedInputPerMillionUSD: 1.25, outputPerMillionUSD: 10.00)
        }

        return defaultCodexRates
    }

    public static func estimatedCostUSD(for breakdown: TokenUsageBreakdown, modelName: String?) -> Double {
        rates(for: modelName).costUSD(for: breakdown)
    }

    public static func estimatedCacheSavingsUSD(for breakdown: TokenUsageBreakdown, modelName: String?) -> Double {
        rates(for: modelName).cacheSavingsUSD(for: breakdown)
    }

    /// Formats USD value compactly (e.g., "$0.42", "$12.80", "$148").
    public static func formatUSD(_ amount: Double) -> String {
        let clamped = max(0, amount)
        if clamped >= 100 {
            return String(format: "$%.0f", clamped)
        }
        if clamped >= 10 {
            return String(format: "$%.1f", clamped)
        }
        return String(format: "$%.2f", clamped)
    }
}

/// Time range filter for the Token Consumption dashboard.
public enum TokenStatsRange: String, CaseIterable, Identifiable, Sendable {
    case today
    case last7Days
    case last30Days
    case allTime

    public var id: String { rawValue }

    public func title(in lang: ResolvedLanguage) -> String {
        switch self {
        case .today: L10n.text("今日", en: "Today", language: lang)
        case .last7Days: L10n.text("7 天", en: "7d", language: lang)
        case .last30Days: L10n.text("30 天", en: "30d", language: lang)
        case .allTime: L10n.text("全部", en: "All", language: lang)
        }
    }
}

/// Token consumption aggregated for a single local calendar day (`yyyy-MM-dd`).
public struct DailyTokenUsage: Identifiable, Sendable, Equatable {
    public let dayKey: String
    public let date: Date
    public let breakdown: TokenUsageBreakdown

    public var id: String { dayKey }

    public init(dayKey: String, date: Date, breakdown: TokenUsageBreakdown) {
        self.dayKey = dayKey
        self.date = date
        self.breakdown = breakdown
    }
}

/// Per-model token & API-equivalent cost summary within a selected time range.
public struct ModelTokenSummary: Identifiable, Sendable, Equatable {
    public let modelName: String
    public let breakdown: TokenUsageBreakdown
    public let estimatedAPICostUSD: Double

    public var id: String { modelName }

    public init(modelName: String, breakdown: TokenUsageBreakdown, estimatedAPICostUSD: Double) {
        self.modelName = modelName
        self.breakdown = breakdown
        self.estimatedAPICostUSD = estimatedAPICostUSD
    }
}

/// Per-project-folder token & API-equivalent cost summary within a selected time range.
public struct ProjectTokenSummary: Identifiable, Sendable, Equatable {
    public let projectName: String
    public let sessionCount: Int
    public let breakdown: TokenUsageBreakdown
    public let estimatedAPICostUSD: Double

    public var id: String { projectName }

    public init(
        projectName: String,
        sessionCount: Int,
        breakdown: TokenUsageBreakdown,
        estimatedAPICostUSD: Double
    ) {
        self.projectName = projectName
        self.sessionCount = sessionCount
        self.breakdown = breakdown
        self.estimatedAPICostUSD = estimatedAPICostUSD
    }
}

/// Complete analytics slice for a single range (`today`, `last7Days`, `last30Days`, or `allTime`).
public struct TokenRangeSummary: Sendable, Equatable {
    public let breakdown: TokenUsageBreakdown
    public let sessionCount: Int
    public let estimatedAPICostUSD: Double
    public let estimatedCacheSavingsUSD: Double
    public let byModel: [ModelTokenSummary]
    public let byProject: [ProjectTokenSummary]

    public static let empty = TokenRangeSummary(
        breakdown: .zero,
        sessionCount: 0,
        estimatedAPICostUSD: 0,
        estimatedCacheSavingsUSD: 0,
        byModel: [],
        byProject: []
    )

    public init(
        breakdown: TokenUsageBreakdown,
        sessionCount: Int,
        estimatedAPICostUSD: Double,
        estimatedCacheSavingsUSD: Double,
        byModel: [ModelTokenSummary],
        byProject: [ProjectTokenSummary]
    ) {
        self.breakdown = breakdown
        self.sessionCount = sessionCount
        self.estimatedAPICostUSD = estimatedAPICostUSD
        self.estimatedCacheSavingsUSD = estimatedCacheSavingsUSD
        self.byModel = byModel
        self.byProject = byProject
    }
}

/// Concise summary of an individual Codex session for the recent sessions list.
public struct SessionTokenSummary: Identifiable, Sendable, Equatable {
    public let id: String
    public let projectName: String?
    public let modelName: String?
    public let lastActiveAt: Date
    public let breakdown: TokenUsageBreakdown
    public let estimatedAPICostUSD: Double

    public init(
        id: String,
        projectName: String? = nil,
        modelName: String? = nil,
        lastActiveAt: Date,
        breakdown: TokenUsageBreakdown,
        estimatedAPICostUSD: Double? = nil
    ) {
        self.id = id
        self.projectName = projectName
        self.modelName = modelName
        self.lastActiveAt = lastActiveAt
        self.breakdown = breakdown
        self.estimatedAPICostUSD = estimatedAPICostUSD ?? CodexModelPricing.estimatedCostUSD(for: breakdown, modelName: modelName)
    }
}

/// Aggregated token usage report ready for immediate SwiftUI rendering.
public struct TokenUsageReport: Sendable, Equatable {
    public let todaySummary: TokenRangeSummary
    public let last7DaysSummary: TokenRangeSummary
    public let last30DaysSummary: TokenRangeSummary
    public let allTimeSummary: TokenRangeSummary

    /// Chronological 7-day daily totals (oldest -> today, always 7 elements).
    public let dailyLast7Days: [DailyTokenUsage]
    /// Most recent sessions with non-zero token usage (newest first).
    public let recentSessions: [SessionTokenSummary]
    public let scannedAt: Date

    public var today: TokenUsageBreakdown { todaySummary.breakdown }
    public var last7Days: TokenUsageBreakdown { last7DaysSummary.breakdown }
    public var last30Days: TokenUsageBreakdown { last30DaysSummary.breakdown }
    public var allTime: TokenUsageBreakdown { allTimeSummary.breakdown }

    public var todaySessionCount: Int { todaySummary.sessionCount }
    public var last7DaysSessionCount: Int { last7DaysSummary.sessionCount }
    public var last30DaysSessionCount: Int { last30DaysSummary.sessionCount }
    public var allTimeSessionCount: Int { allTimeSummary.sessionCount }

    public static let empty = TokenUsageReport(
        todaySummary: .empty,
        last7DaysSummary: .empty,
        last30DaysSummary: .empty,
        allTimeSummary: .empty,
        dailyLast7Days: [],
        recentSessions: [],
        scannedAt: Date()
    )

    public init(
        todaySummary: TokenRangeSummary,
        last7DaysSummary: TokenRangeSummary,
        last30DaysSummary: TokenRangeSummary,
        allTimeSummary: TokenRangeSummary,
        dailyLast7Days: [DailyTokenUsage],
        recentSessions: [SessionTokenSummary],
        scannedAt: Date
    ) {
        self.todaySummary = todaySummary
        self.last7DaysSummary = last7DaysSummary
        self.last30DaysSummary = last30DaysSummary
        self.allTimeSummary = allTimeSummary
        self.dailyLast7Days = dailyLast7Days
        self.recentSessions = recentSessions
        self.scannedAt = scannedAt
    }

    public func summary(for range: TokenStatsRange) -> TokenRangeSummary {
        switch range {
        case .today: todaySummary
        case .last7Days: last7DaysSummary
        case .last30Days: last30DaysSummary
        case .allTime: allTimeSummary
        }
    }

    public func breakdown(for range: TokenStatsRange) -> TokenUsageBreakdown {
        summary(for: range).breakdown
    }

    public func sessionCount(for range: TokenStatsRange) -> Int {
        summary(for: range).sessionCount
    }
}

/// High-performance incremental scanner for Codex JSONL session rollouts across `~/.codex/sessions`
/// and any isolated profile `sessions/` directories.
///
/// Unchanged historical `.jsonl` files are cached by `(path, fileSize, modifiedEpoch)` so repeated scans
/// touch only active session files and finish in milliseconds.
public final class CodexTokenUsageScanner: @unchecked Sendable {
    private static let currentSchemaVersion = 2
    private static let unknownModelKey = "codex"
    private static let unknownProjectKey = "Codex"

    public static var defaultCacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".quotabar", isDirectory: true)
            .appendingPathComponent("token-usage-cache.json", isDirectory: false)
    }

    private struct CachedSessionFile: Codable, Sendable {
        let schemaVersion: Int?
        let path: String
        let fileSize: Int64
        let modifiedEpoch: TimeInterval
        let projectName: String?
        let modelName: String?
        let lastActiveAt: Date
        let sessionTotal: TokenUsageBreakdown
        let dailyBuckets: [String: TokenUsageBreakdown]
        /// Per-day, per-model breakdown for accurate model attribution even if model changes mid-session.
        let dailyModelBuckets: [String: [String: TokenUsageBreakdown]]?
    }

    private struct EventEnvelope: Decodable {
        let type: String?
        let timestamp: String?
        let payload: EventPayload?
    }

    private struct EventPayload: Decodable {
        let type: String?
        let cwd: String?
        let model: String?
        let info: TokenInfo?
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
        let reasoningOutputTokens: Int?
        let totalTokens: Int?

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedInputTokens = "cached_input_tokens"
            case outputTokens = "output_tokens"
            case reasoningOutputTokens = "reasoning_output_tokens"
            case totalTokens = "total_tokens"
        }
    }

    private let cacheURL: URL?
    private let lock = NSLock()
    private var cacheByPath: [String: CachedSessionFile]

    public init(cacheURL: URL? = CodexTokenUsageScanner.defaultCacheURL) {
        self.cacheURL = cacheURL
        if let cacheURL {
            self.cacheByPath = Self.loadCache(from: cacheURL)
        } else {
            self.cacheByPath = [:]
        }
    }

    /// Scans all deduplicated `sessions/` subdirectories under `homeURLs` and returns an aggregated report.
    public func scan(
        homeURLs: [URL],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TokenUsageReport {
        let sessionDirs = deduplicatedSessionDirs(from: homeURLs)
        let discoveredFiles = discoverSessionFiles(in: sessionDirs)

        lock.lock()
        var localCache = cacheByPath
        lock.unlock()

        var didMutateCache = false
        var activePaths = Set<String>()
        var parsedRecords: [CachedSessionFile] = []
        parsedRecords.reserveCapacity(discoveredFiles.count)

        for entry in discoveredFiles {
            let path = entry.url.standardizedFileURL.path
            activePaths.insert(path)

            if let cached = localCache[path],
               cached.schemaVersion == Self.currentSchemaVersion,
               cached.fileSize == entry.fileSize,
               abs(cached.modifiedEpoch - entry.modifiedDate.timeIntervalSince1970) < 0.5 {
                parsedRecords.append(cached)
                continue
            }

            let parsed = Self.parseSessionFile(
                at: entry.url,
                fileSize: entry.fileSize,
                modifiedDate: entry.modifiedDate,
                calendar: calendar
            )
            localCache[path] = parsed
            parsedRecords.append(parsed)
            didMutateCache = true
        }

        let staleKeys = localCache.keys.filter { !activePaths.contains($0) }
        if !staleKeys.isEmpty {
            for key in staleKeys {
                localCache.removeValue(forKey: key)
            }
            didMutateCache = true
        }

        if didMutateCache {
            lock.lock()
            cacheByPath = localCache
            lock.unlock()
            if let cacheURL {
                Self.saveCache(localCache, to: cacheURL)
            }
        }

        return Self.aggregate(records: parsedRecords, now: now, calendar: calendar)
    }

    /// Pure parser for JSONL content, exposed for deterministic unit testing.
    public static func parseJSONLSessionContent(
        _ data: Data,
        fallbackDate: Date,
        calendar: Calendar = .current
    ) -> (
        projectName: String?,
        modelName: String?,
        lastActiveAt: Date,
        total: TokenUsageBreakdown,
        dailyBuckets: [String: TokenUsageBreakdown],
        dailyModelBuckets: [String: [String: TokenUsageBreakdown]]
    ) {
        let dayFormatter = makeDayFormatter(calendar: calendar)
        let decoder = JSONDecoder()

        let tokenCountNeedle = Data("token_count".utf8)
        let sessionMetaNeedle = Data("session_meta".utf8)
        let turnContextNeedle = Data("turn_context".utf8)

        var projectName: String?
        var currentModel: String?
        var lastActiveAt = fallbackDate
        var previousTotal = TokenUsageBreakdown.zero
        var dailyBuckets: [String: TokenUsageBreakdown] = [:]
        var dailyModelBuckets: [String: [String: TokenUsageBreakdown]] = [:]

        data.withUnsafeBytes { rawBuffer in
            guard let basePtr = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let count = rawBuffer.count
            var lineStart = 0

            while lineStart < count {
                var lineEnd = lineStart
                while lineEnd < count && basePtr[lineEnd] != 0x0A {
                    lineEnd += 1
                }

                let lineLength = lineEnd - lineStart
                if lineLength > 2 {
                    let lineData = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: basePtr.advanced(by: lineStart)), count: lineLength, deallocator: .none)

                    let hasTokenCount = lineData.range(of: tokenCountNeedle) != nil
                    let hasMeta = !hasTokenCount && projectName == nil && lineData.range(of: sessionMetaNeedle) != nil
                    let hasContext = !hasTokenCount && !hasMeta && lineData.range(of: turnContextNeedle) != nil

                    if hasTokenCount || hasMeta || hasContext,
                       let event = try? decoder.decode(EventEnvelope.self, from: lineData) {
                        if hasMeta, let cwd = event.payload?.cwd, !cwd.isEmpty {
                            let basename = URL(fileURLWithPath: cwd).lastPathComponent
                            if !basename.isEmpty && basename != "/" {
                                projectName = basename
                            }
                        } else if hasContext, let model = event.payload?.model, !model.isEmpty {
                            currentModel = model
                        } else if hasTokenCount,
                                  event.payload?.type == "token_count",
                                  let raw = event.payload?.info?.totalTokenUsage,
                                  let input = raw.inputTokens,
                                  let output = raw.outputTokens {
                            let cached = raw.cachedInputTokens ?? 0
                            let reasoning = raw.reasoningOutputTokens ?? 0
                            let total = raw.totalTokens ?? (input + output)
                            let current = TokenUsageBreakdown(
                                inputTokens: input,
                                cachedInputTokens: cached,
                                outputTokens: output,
                                reasoningOutputTokens: reasoning,
                                totalTokens: total
                            )

                            let eventDate = event.timestamp.flatMap(TimeFormatting.parseISO8601) ?? fallbackDate
                            if eventDate > lastActiveAt {
                                lastActiveAt = eventDate
                            }

                            if current.totalTokens > previousTotal.totalTokens
                                || current.inputTokens > previousTotal.inputTokens
                                || current.outputTokens > previousTotal.outputTokens {
                                let dInput = max(0, current.inputTokens - previousTotal.inputTokens)
                                let dCached = max(0, current.cachedInputTokens - previousTotal.cachedInputTokens)
                                let dOutput = max(0, current.outputTokens - previousTotal.outputTokens)
                                let dReasoning = max(0, current.reasoningOutputTokens - previousTotal.reasoningOutputTokens)
                                let rawDTotal = max(0, current.totalTokens - previousTotal.totalTokens)
                                let dTotal = rawDTotal > 0 ? rawDTotal : (dInput + dOutput)

                                let delta = TokenUsageBreakdown(
                                    inputTokens: dInput,
                                    cachedInputTokens: dCached,
                                    outputTokens: dOutput,
                                    reasoningOutputTokens: dReasoning,
                                    totalTokens: dTotal
                                )
                                let dayKey = dayFormatter.string(from: eventDate)
                                dailyBuckets[dayKey, default: .zero].add(delta)

                                let modelKey = currentModel ?? Self.unknownModelKey
                                var dayModels = dailyModelBuckets[dayKey] ?? [:]
                                dayModels[modelKey, default: .zero].add(delta)
                                dailyModelBuckets[dayKey] = dayModels

                                previousTotal = TokenUsageBreakdown(
                                    inputTokens: max(previousTotal.inputTokens, current.inputTokens),
                                    cachedInputTokens: max(previousTotal.cachedInputTokens, current.cachedInputTokens),
                                    outputTokens: max(previousTotal.outputTokens, current.outputTokens),
                                    reasoningOutputTokens: max(previousTotal.reasoningOutputTokens, current.reasoningOutputTokens),
                                    totalTokens: max(previousTotal.totalTokens, current.totalTokens)
                                )
                            }
                        }
                    }
                }

                lineStart = lineEnd + 1
            }
        }

        return (projectName, currentModel, lastActiveAt, previousTotal, dailyBuckets, dailyModelBuckets)
    }

    // MARK: - Internal Scanning & Aggregation

    private func deduplicatedSessionDirs(from homeURLs: [URL]) -> [URL] {
        var seen = Set<String>()
        var dirs: [URL] = []
        let fm = FileManager.default

        for home in homeURLs {
            let sessionsDir = home.appendingPathComponent("sessions", isDirectory: true).standardizedFileURL
            guard !seen.contains(sessionsDir.path) else { continue }
            seen.insert(sessionsDir.path)
            if fm.fileExists(atPath: sessionsDir.path) {
                dirs.append(sessionsDir)
            }
        }
        return dirs
    }

    private func discoverSessionFiles(in directories: [URL]) -> [(url: URL, fileSize: Int64, modifiedDate: Date)] {
        let fm = FileManager.default
        var results: [(url: URL, fileSize: Int64, modifiedDate: Date)] = []

        for dir in directories {
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension.lowercased() == "jsonl" else { continue }
                guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      values.isRegularFile == true else {
                    continue
                }
                let size = Int64(values.fileSize ?? 0)
                let modified = values.contentModificationDate ?? .distantPast
                results.append((fileURL, size, modified))
            }
        }
        return results
    }

    private static func parseSessionFile(
        at url: URL,
        fileSize: Int64,
        modifiedDate: Date,
        calendar: Calendar
    ) -> CachedSessionFile {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return CachedSessionFile(
                schemaVersion: currentSchemaVersion,
                path: url.standardizedFileURL.path,
                fileSize: fileSize,
                modifiedEpoch: modifiedDate.timeIntervalSince1970,
                projectName: nil,
                modelName: nil,
                lastActiveAt: modifiedDate,
                sessionTotal: .zero,
                dailyBuckets: [:],
                dailyModelBuckets: [:]
            )
        }

        let parsed = parseJSONLSessionContent(data, fallbackDate: modifiedDate, calendar: calendar)
        return CachedSessionFile(
            schemaVersion: currentSchemaVersion,
            path: url.standardizedFileURL.path,
            fileSize: fileSize,
            modifiedEpoch: modifiedDate.timeIntervalSince1970,
            projectName: parsed.projectName,
            modelName: parsed.modelName,
            lastActiveAt: parsed.lastActiveAt,
            sessionTotal: parsed.total,
            dailyBuckets: parsed.dailyBuckets,
            dailyModelBuckets: parsed.dailyModelBuckets
        )
    }

    private struct RangeAccumulator {
        var total = TokenUsageBreakdown.zero
        var sessionCount = 0
        var costUSD = 0.0
        var cacheSavingsUSD = 0.0
        var modelTotals: [String: (breakdown: TokenUsageBreakdown, cost: Double)] = [:]
        var projectTotals: [String: (breakdown: TokenUsageBreakdown, cost: Double, sessions: Int)] = [:]

        mutating func add(
            modelName: String,
            projectName: String,
            breakdown: TokenUsageBreakdown
        ) {
            guard breakdown.totalTokens > 0 else { return }
            let cost = CodexModelPricing.estimatedCostUSD(for: breakdown, modelName: modelName)
            let savings = CodexModelPricing.estimatedCacheSavingsUSD(for: breakdown, modelName: modelName)

            total.add(breakdown)
            costUSD += cost
            cacheSavingsUSD += savings

            var m = modelTotals[modelName] ?? (.zero, 0)
            m.breakdown.add(breakdown)
            m.cost += cost
            modelTotals[modelName] = m

            var p = projectTotals[projectName] ?? (.zero, 0, 0)
            p.breakdown.add(breakdown)
            p.cost += cost
            projectTotals[projectName] = p
        }

        mutating func markSessionTouched(projectName: String) {
            sessionCount += 1
            var p = projectTotals[projectName] ?? (.zero, 0, 0)
            p.sessions += 1
            projectTotals[projectName] = p
        }

        func build() -> TokenRangeSummary {
            let models = modelTotals.map { key, value in
                ModelTokenSummary(
                    modelName: key,
                    breakdown: value.breakdown,
                    estimatedAPICostUSD: value.cost
                )
            }
            .sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }

            let projects = projectTotals.map { key, value in
                ProjectTokenSummary(
                    projectName: key,
                    sessionCount: value.sessions,
                    breakdown: value.breakdown,
                    estimatedAPICostUSD: value.cost
                )
            }
            .sorted { $0.breakdown.totalTokens > $1.breakdown.totalTokens }

            return TokenRangeSummary(
                breakdown: total,
                sessionCount: sessionCount,
                estimatedAPICostUSD: costUSD,
                estimatedCacheSavingsUSD: cacheSavingsUSD,
                byModel: models,
                byProject: projects
            )
        }
    }

    private static func aggregate(
        records: [CachedSessionFile],
        now: Date,
        calendar: Calendar
    ) -> TokenUsageReport {
        let dayFormatter = makeDayFormatter(calendar: calendar)
        let startOfToday = calendar.startOfDay(for: now)
        let todayKey = dayFormatter.string(from: startOfToday)

        var last7Keys = Set<String>()
        var orderedLast7Days: [(key: String, date: Date)] = []
        for offset in stride(from: -6, through: 0, by: 1) {
            if let date = calendar.date(byAdding: .day, value: offset, to: startOfToday) {
                let key = dayFormatter.string(from: date)
                last7Keys.insert(key)
                orderedLast7Days.append((key, date))
            }
        }

        var last30Keys = Set<String>()
        for offset in stride(from: -29, through: 0, by: 1) {
            if let date = calendar.date(byAdding: .day, value: offset, to: startOfToday) {
                last30Keys.insert(dayFormatter.string(from: date))
            }
        }

        var todayAcc = RangeAccumulator()
        var last7Acc = RangeAccumulator()
        var last30Acc = RangeAccumulator()
        var allTimeAcc = RangeAccumulator()

        var dailyMap: [String: TokenUsageBreakdown] = [:]
        var recentSessions: [SessionTokenSummary] = []

        for record in records where record.sessionTotal.totalTokens > 0 {
            let projectKey = record.projectName ?? Self.unknownProjectKey
            let fallbackModel = record.modelName ?? Self.unknownModelKey

            var touchedToday = false
            var touched7 = false
            var touched30 = false
            var sessionCostUSD = 0.0

            let modelMapByDay: [String: [String: TokenUsageBreakdown]]
            if let existing = record.dailyModelBuckets, !existing.isEmpty {
                modelMapByDay = existing
            } else {
                var fallback: [String: [String: TokenUsageBreakdown]] = [:]
                for (dayKey, bucket) in record.dailyBuckets {
                    fallback[dayKey] = [fallbackModel: bucket]
                }
                modelMapByDay = fallback
            }

            for (dayKey, perModel) in modelMapByDay {
                for (modelName, bucket) in perModel where bucket.totalTokens > 0 {
                    sessionCostUSD += CodexModelPricing.estimatedCostUSD(for: bucket, modelName: modelName)
                    allTimeAcc.add(modelName: modelName, projectName: projectKey, breakdown: bucket)

                    if dayKey == todayKey {
                        todayAcc.add(modelName: modelName, projectName: projectKey, breakdown: bucket)
                        touchedToday = true
                    }
                    if last7Keys.contains(dayKey) {
                        last7Acc.add(modelName: modelName, projectName: projectKey, breakdown: bucket)
                        dailyMap[dayKey, default: .zero].add(bucket)
                        touched7 = true
                    }
                    if last30Keys.contains(dayKey) {
                        last30Acc.add(modelName: modelName, projectName: projectKey, breakdown: bucket)
                        touched30 = true
                    }
                }
            }

            allTimeAcc.markSessionTouched(projectName: projectKey)
            if touchedToday { todayAcc.markSessionTouched(projectName: projectKey) }
            if touched7 { last7Acc.markSessionTouched(projectName: projectKey) }
            if touched30 { last30Acc.markSessionTouched(projectName: projectKey) }

            recentSessions.append(
                SessionTokenSummary(
                    id: record.path,
                    projectName: record.projectName,
                    modelName: record.modelName,
                    lastActiveAt: record.lastActiveAt,
                    breakdown: record.sessionTotal,
                    estimatedAPICostUSD: sessionCostUSD
                )
            )
        }

        recentSessions.sort { $0.lastActiveAt > $1.lastActiveAt }

        let dailySeries = orderedLast7Days.map { entry in
            DailyTokenUsage(
                dayKey: entry.key,
                date: entry.date,
                breakdown: dailyMap[entry.key] ?? .zero
            )
        }

        return TokenUsageReport(
            todaySummary: todayAcc.build(),
            last7DaysSummary: last7Acc.build(),
            last30DaysSummary: last30Acc.build(),
            allTimeSummary: allTimeAcc.build(),
            dailyLast7Days: dailySeries,
            recentSessions: Array(recentSessions.prefix(5)),
            scannedAt: now
        )
    }

    private static func makeDayFormatter(calendar: Calendar) -> DateFormatter {
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = calendar.timeZone
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt
    }

    private static func loadCache(from url: URL) -> [String: CachedSessionFile] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([String: CachedSessionFile].self, from: data)) ?? [:]
    }

    private static func saveCache(_ cache: [String: CachedSessionFile], to url: URL) {
        let dir = url.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(cache) else { return }
        try? data.write(to: url, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
