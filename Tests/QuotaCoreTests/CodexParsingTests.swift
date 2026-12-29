import Foundation
import Testing
@testable import QuotaCore

private final class MockHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> HTTPResponse

    init(handler: @escaping @Sendable (URLRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try await handler(request)
    }
}

private func makeJWT(payload: [String: Any]) -> String {
    let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64EncodedString()
    let body = (try! JSONSerialization.data(withJSONObject: payload))
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "\(header).\(body).signature"
}

@Suite("Codex Parsing & Provider Tests")
struct CodexParsingTests {
    @Test("Parses modern nested auth.json and decodes JWT metadata")
    func parseNestedAuthJSON() throws {
        let jwt = makeJWT(payload: [
            "email": "codex.user@example.com",
            "https://api.openai.com/auth": [
                "chatgpt_plan_type": "plus"
            ]
        ])
        let json = """
        {
          "auth_mode": "chatgpt",
          "OPENAI_API_KEY": null,
          "tokens": {
            "id_token": "\(jwt)",
            "access_token": "acc_12345",
            "refresh_token": "rt_67890",
            "account_id": "org-abc"
          }
        }
        """

        let creds = try CodexAuthReader.parseAuthJSON(Data(json.utf8))
        #expect(creds.accessToken == "acc_12345")
        #expect(creds.accountID == "org-abc")
        #expect(creds.email == "codex.user@example.com")
        #expect(creds.planType == "plus")
    }

    @Test("Rejects API-key-only auth.json with actionable error")
    func rejectAPIKeyOnlyAuth() {
        let json = """
        {
          "auth_mode": "api_key",
          "OPENAI_API_KEY": "sk-proj-test"
        }
        """
        #expect(throws: QuotaError.self) {
            _ = try CodexAuthReader.parseAuthJSON(Data(json.utf8))
        }
    }

    @Test("Parses wham/usage response with primary and secondary windows")
    func parseWhamUsageResponse() throws {
        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let json = """
        {
          "email": "alice@example.com",
          "account_id": "acc-1",
          "plan_type": "pro",
          "rate_limit": {
            "allowed": true,
            "limit_reached": false,
            "primary_window": {
              "used_percent": 22.5,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 12000,
              "reset_at": 1784512000
            },
            "secondary_window": {
              "used_percent": 65.0,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 400000,
              "reset_at": 1784900000
            }
          }
        }
        """

        let snapshot = try CodexQuotaProvider.parseUsageAPIResponse(Data(json.utf8), now: now)
        #expect(snapshot.provider == .codex)
        #expect(snapshot.source == .liveAPI)
        #expect(snapshot.account.planName == "Pro")
        #expect(snapshot.account.email == "alice@example.com")
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows[0].title.hasPrefix("5h "))
        #expect(snapshot.windows[0].usedPercent == 22.5)
        #expect(snapshot.windows[0].remainingPercent == 77.5)
        #expect(snapshot.windows[1].title.hasPrefix("7d "))
        #expect(snapshot.windows[1].remainingPercent == 35.0)
        #expect(snapshot.lowestRemainingPercent == 35.0)
    }

    @Test("Parses JSONL session logs tail-first and handles rolled-over resets")
    func parseSessionJSONLAndRollover() throws {
        let now = Date(timeIntervalSince1970: 1_784_520_000)
        let jsonl = """
        {"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":10,"resets_at":1784510000},"secondary":{"used_percent":2,"resets_at":1785000000},"plan_type":"plus"}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":12000,"cached_input_tokens":4000,"output_tokens":3000,"total_tokens":15000}},"rate_limits":{"primary":{"used_percent":85,"resets_at":1784510000},"secondary":{"used_percent":40,"resets_at":1785000000},"plan_type":"plus"}}}
        """

        let parsed = try #require(CodexSessionParser.parseJSONLContent(jsonl, now: now))
        #expect(parsed.planType == "plus")
        #expect(parsed.hadRolledOverWindow == true)
        #expect(parsed.windows.count == 2)
        // Primary window reset time (1_784_510_000) is before `now` (1_784_520_000), so rolled over to 0% used.
        #expect(parsed.windows[0].usedPercent == 0)
        // Secondary window is still active.
        #expect(parsed.windows[1].usedPercent == 40)
        #expect(parsed.tokenUsage?.totalTokens == 15_000)
    }

    @Test("Falls back to local session JSONL when live API returns 401")
    func autoModeFallsBackOn401() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-codex-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let sessionDir = tempDir.appendingPathComponent("sessions/2026/12/28", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let authJSON = #"{"auth_mode":"chatgpt","tokens":{"access_token":"expired_tok","account_id":"org-1"}}"#
        try Data(authJSON.utf8).write(to: tempDir.appendingPathComponent("auth.json"))

        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let logLine = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":33,"resets_at":1784515000},"secondary":{"used_percent":12,"resets_at":1785000000},"plan_type":"plus"}}}"#
        try Data(logLine.utf8).write(to: sessionDir.appendingPathComponent("rollout-001.jsonl"))

        let mockHTTP = MockHTTPClient { _ in
            HTTPResponse(data: Data(), statusCode: 401)
        }

        let provider = CodexQuotaProvider(
            homeURL: tempDir,
            sourceMode: .auto,
            httpClient: mockHTTP,
            nowProvider: { now }
        )

        let snapshot = try await provider.fetchQuota()
        #expect(snapshot.source == .localLogs)
        #expect(snapshot.warningBanner != nil)
        #expect(snapshot.windows[0].usedPercent == 33)
        #expect(snapshot.windows[1].usedPercent == 12)
    }

    @Test("CodexTokenUsageScanner attributes multi-day deltas without double counting and caches parsed files")
    func tokenUsageScannerMultiDayAndCache() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-tokenscan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let homeA = tempRoot.appendingPathComponent("home-a", isDirectory: true)
        let sessionDir = homeA.appendingPathComponent("sessions/2026/12/29", isDirectory: true)
        let cacheURL = tempRoot.appendingPathComponent("token-cache.json", isDirectory: false)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(TimeFormatting.parseISO8601("2026-12-29T18:00:00Z"))

        // Session spanning yesterday (2026-12-28) into today (2026-12-29), including a duplicate token_count event!
        let rollout1 = """
        {"type":"session_meta","timestamp":"2026-12-28T23:40:00Z","payload":{"cwd":"/Users/dev/QuotaBar"}}
        {"type":"turn_context","timestamp":"2026-12-28T23:40:01Z","payload":{"model":"gpt-5.3-codex"}}
        {"type":"event_msg","timestamp":"2026-12-28T23:45:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":7000,"output_tokens":2000,"reasoning_output_tokens":500,"total_tokens":12000}}}}
        {"type":"event_msg","timestamp":"2026-12-28T23:45:05Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":7000,"output_tokens":2000,"reasoning_output_tokens":500,"total_tokens":12000}}}}
        {"type":"event_msg","timestamp":"2026-12-29T00:15:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":25000,"cached_input_tokens":19000,"output_tokens":5000,"reasoning_output_tokens":1200,"total_tokens":30000}}}}
        """
        try Data(rollout1.utf8).write(to: sessionDir.appendingPathComponent("rollout-001.jsonl"))

        let scanner = CodexTokenUsageScanner(cacheURL: cacheURL)
        // Pass duplicate homeA twice to verify directory deduplication.
        let report = scanner.scan(homeURLs: [homeA, homeA], now: now, calendar: utcCal)

        // Today (2026-12-29) delta only: input 15000 (cached 12000 -> uncached 3000), output 3000 (reasoning 700), total 18000.
        #expect(report.today.totalTokens == 18_000)
        #expect(report.today.inputTokens == 15_000)
        #expect(report.today.cachedInputTokens == 12_000)
        #expect(report.today.uncachedInputTokens == 3_000)
        #expect(report.today.outputTokens == 3_000)
        #expect(report.today.reasoningOutputTokens == 700)
        #expect(abs(report.today.cacheHitRatePercent - 80.0) < 0.01)
        #expect(report.todaySessionCount == 1)

        // 7-day & all-time include both yesterday (12,000) + today (18,000) = 30,000 total!
        #expect(report.last7Days.totalTokens == 30_000)
        #expect(report.allTime.totalTokens == 30_000)
        #expect(report.dailyLast7Days.count == 7)
        #expect(report.dailyLast7Days[5].breakdown.totalTokens == 12_000)
        #expect(report.dailyLast7Days[6].breakdown.totalTokens == 18_000)

        // Recent session metadata extracted cleanly.
        #expect(report.recentSessions.count == 1)
        #expect(report.recentSessions[0].projectName == "QuotaBar")
        #expect(report.recentSessions[0].modelName == "gpt-5.3-codex")

        // Verify disk cache reload returns identical results.
        let reloadedScanner = CodexTokenUsageScanner(cacheURL: cacheURL)
        let cachedReport = reloadedScanner.scan(homeURLs: [homeA], now: now, calendar: utcCal)
        #expect(cachedReport.today == report.today)
        #expect(cachedReport.last7Days == report.last7Days)
        #expect(cachedReport.todaySummary.byModel.first?.modelName == "gpt-5.3-codex")
        #expect(cachedReport.todaySummary.byProject.first?.projectName == "QuotaBar")
        #expect(cachedReport.todaySummary.estimatedAPICostUSD > 0)
        #expect(cachedReport.todaySummary.estimatedCacheSavingsUSD > 0)
    }

    @Test("CodexModelPricing calculates cached-discount API value and ranks multi-project/multi-model usage")
    func modelPricingAndRankings() throws {
        // 1M uncached input ($1.75) + 1M cached input ($0.175) + 1M output ($14.00) = $15.925 for gpt-5.3-codex.
        let bd = TokenUsageBreakdown(
            inputTokens: 2_000_000,
            cachedInputTokens: 1_000_000,
            outputTokens: 1_000_000,
            totalTokens: 3_000_000
        )
        let cost = CodexModelPricing.estimatedCostUSD(for: bd, modelName: "gpt-5.3-codex")
        let savings = CodexModelPricing.estimatedCacheSavingsUSD(for: bd, modelName: "gpt-5.3-codex")
        #expect(abs(cost - 15.925) < 0.001)
        #expect(abs(savings - 1.575) < 0.001)

        // gpt-5-mini is much cheaper: 1M uncached ($0.25) + 1M cached ($0.025) + 1M output ($2.00) = $2.275.
        let miniCost = CodexModelPricing.estimatedCostUSD(for: bd, modelName: "gpt-5-mini")
        #expect(abs(miniCost - 2.275) < 0.001)
        #expect(CodexModelPricing.formatUSD(0.42) == "$0.42")
        #expect(CodexModelPricing.formatUSD(23.84) == "$23.8")
        #expect(CodexModelPricing.formatUSD(148.6) == "$149")

        // Verify mid-session model switch & multi-project ranking order.
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-rank-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let sessionDir = tempRoot.appendingPathComponent("sessions/2026/12/29", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = try #require(TimeFormatting.parseISO8601("2026-12-29T18:00:00Z"))

        let sessionA = """
        {"type":"session_meta","timestamp":"2026-12-29T10:00:00Z","payload":{"cwd":"/Users/dev/BigProject"}}
        {"type":"turn_context","timestamp":"2026-12-29T10:00:01Z","payload":{"model":"gpt-5.3-codex"}}
        {"type":"event_msg","timestamp":"2026-12-29T10:05:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":50000,"cached_input_tokens":40000,"output_tokens":5000,"total_tokens":55000}}}}
        {"type":"turn_context","timestamp":"2026-12-29T10:06:00Z","payload":{"model":"o3"}}
        {"type":"event_msg","timestamp":"2026-12-29T10:10:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":70000,"cached_input_tokens":50000,"output_tokens":10000,"total_tokens":80000}}}}
        """
        let sessionB = """
        {"type":"session_meta","timestamp":"2026-12-29T11:00:00Z","payload":{"cwd":"/Users/dev/SmallProject"}}
        {"type":"turn_context","timestamp":"2026-12-29T11:00:01Z","payload":{"model":"gpt-5-mini"}}
        {"type":"event_msg","timestamp":"2026-12-29T11:05:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":5000,"output_tokens":2000,"total_tokens":12000}}}}
        """
        try Data(sessionA.utf8).write(to: sessionDir.appendingPathComponent("rollout-a.jsonl"))
        try Data(sessionB.utf8).write(to: sessionDir.appendingPathComponent("rollout-b.jsonl"))

        let scanner = CodexTokenUsageScanner(cacheURL: nil)
        let report = scanner.scan(homeURLs: [tempRoot], now: now, calendar: utcCal)

        #expect(report.todaySummary.byProject.count == 2)
        #expect(report.todaySummary.byProject[0].projectName == "BigProject")
        #expect(report.todaySummary.byProject[0].breakdown.totalTokens == 80_000)
        #expect(report.todaySummary.byProject[1].projectName == "SmallProject")
        #expect(report.todaySummary.byProject[1].breakdown.totalTokens == 12_000)

        #expect(report.todaySummary.byModel.count == 3)
        #expect(report.todaySummary.byModel[0].modelName == "gpt-5.3-codex")
        #expect(report.todaySummary.byModel[0].breakdown.totalTokens == 55_000)
        #expect(report.todaySummary.byModel[1].modelName == "o3")
        #expect(report.todaySummary.byModel[1].breakdown.totalTokens == 25_000)
        #expect(report.todaySummary.byModel[2].modelName == "gpt-5-mini")
        #expect(report.todaySummary.byModel[2].breakdown.totalTokens == 12_000)
    }
}
