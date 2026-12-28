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
}
