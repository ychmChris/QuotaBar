import Foundation
import Testing
@testable import QuotaCore

private final class SequentialMockHTTPClient: HTTPClient, @unchecked Sendable {
    private let handler: @Sendable (URLRequest) async throws -> HTTPResponse

    init(handler: @escaping @Sendable (URLRequest) async throws -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: URLRequest) async throws -> HTTPResponse {
        try await handler(request)
    }
}

private func makeGoogleJWT(email: String) -> String {
    let header = Data(#"{"alg":"RS256"}"#.utf8).base64EncodedString()
    let body = (try! JSONSerialization.data(withJSONObject: ["email": email]))
        .base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
    return "\(header).\(body).sig"
}

@Suite("Gemini Parsing & Provider Tests")
struct GeminiParsingTests {
    @Test("Parses oauth_creds.json with millisecond expiry_date and JWT email")
    func parseOAuthCreds() throws {
        let jwt = makeGoogleJWT(email: "gemini.dev@gmail.com")
        let json = """
        {
          "access_token": "ya29.test-token",
          "refresh_token": "1//refresh-test",
          "id_token": "\(jwt)",
          "expiry_date": 1784500000000
        }
        """

        let creds = try GeminiAuthReader.parseOAuthCredsJSON(Data(json.utf8))
        #expect(creds.accessToken == "ya29.test-token")
        #expect(creds.refreshToken == "1//refresh-test")
        #expect(creds.email == "gemini.dev@gmail.com")
        #expect(creds.expiryDate == Date(timeIntervalSince1970: 1_784_500_000))
    }

    @Test("Extracts OAuth client ID and secret from Gemini CLI JavaScript snippet")
    func extractClientCredsFromJS() throws {
        let js = """
        const OAUTH_CLIENT_ID = '1234567890-abcdef.apps.googleusercontent.com';
        const OAUTH_CLIENT_SECRET = 'GOCSPX-exampleSecretValue123';
        """
        let creds = try #require(GeminiAuthReader.extractClientCreds(fromJavaScript: js))
        #expect(creds.clientID == "1234567890-abcdef.apps.googleusercontent.com")
        #expect(creds.clientSecret == "GOCSPX-exampleSecretValue123")
    }

    @Test("Parses retrieveUserQuota buckets, collapses duplicates, handles omitted remainingAmount, sorts Pro before Flash")
    func parseQuotaBuckets() throws {
        let json = """
        {
          "buckets": [
            {
              "modelId": "gemini-2.5-flash",
              "remainingFraction": 1.0,
              "resetTime": "2026-12-29T00:00:00Z",
              "tokenType": "REQUESTS"
            },
            {
              "modelId": "gemini-2.5-pro",
              "remainingFraction": 0.90,
              "remainingAmount": "90",
              "resetTime": "2026-12-28T18:30:00Z",
              "tokenType": "TOKENS"
            },
            {
              "modelId": "gemini-2.5-pro",
              "remainingFraction": 0.72,
              "remainingAmount": "72",
              "resetTime": "2026-12-28T18:30:00Z",
              "tokenType": "REQUESTS"
            }
          ]
        }
        """

        let snapshot = try GeminiQuotaProvider.parseQuotaResponse(
            Data(json.utf8),
            email: "gemini.dev@gmail.com",
            tierName: "Standard"
        )

        #expect(snapshot.provider == .gemini)
        #expect(snapshot.account.planName == "Standard")
        #expect(snapshot.windows.count == 2)

        // Pro sorted before Flash, and collapsed to the tighter 0.72 bucket.
        #expect(snapshot.windows[0].title == "Gemini 2.5 Pro")
        #expect(abs(snapshot.windows[0].remainingPercent - 72.0) < 0.01)
        #expect(snapshot.windows[0].remainingDetail == "剩余 72 次")

        // Flash has omitted remainingAmount -> nil detail, 100% remaining.
        #expect(snapshot.windows[1].title == "Gemini 2.5 Flash")
        #expect(abs(snapshot.windows[1].remainingPercent - 100.0) < 0.01)
        #expect(snapshot.windows[1].remainingDetail == nil)
    }

    @Test("Retries retrieveUserQuota with empty project when auto-bound project returns 403")
    func retriesPhantomProject403() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-gemini-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let expiryMs = Int64((now.timeIntervalSince1970 + 3600) * 1000)
        let credsJSON = #"{"access_token":"ya29.valid","expiry_date":\#(expiryMs)}"#
        try Data(credsJSON.utf8).write(to: tempDir.appendingPathComponent("oauth_creds.json"))

        let mockHTTP = SequentialMockHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("loadCodeAssist") {
                let resp = #"{"cloudaicompanionProject":"phantom-proj-123","currentTier":{"id":"standard-tier","name":"Google AI Pro"}}"#
                return HTTPResponse(data: Data(resp.utf8), statusCode: 200)
            }
            if urlString.contains("retrieveUserQuota") {
                let bodyText = request.httpBody.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                if bodyText.contains("phantom-proj-123") {
                    return HTTPResponse(data: Data(#"{"error":{"code":403}}"#.utf8), statusCode: 403)
                }
                let okResp = #"{"buckets":[{"modelId":"gemini-2.5-pro","remainingFraction":0.65,"resetTime":"2026-12-28T20:00:00Z"}]}"#
                return HTTPResponse(data: Data(okResp.utf8), statusCode: 200)
            }
            return HTTPResponse(data: Data(), statusCode: 404)
        }

        let provider = GeminiQuotaProvider(
            homeURL: tempDir,
            httpClient: mockHTTP,
            nowProvider: { now }
        )

        let snapshot = try await provider.fetchQuota()
        #expect(snapshot.account.planName == "Google AI Pro")
        #expect(snapshot.windows.count == 1)
        #expect(abs(snapshot.windows[0].remainingPercent - 65.0) < 0.01)
    }

    @Test("Refreshes expired OAuth access token in memory before querying quota")
    func refreshesExpiredAccessToken() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-gemini-refresh-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let expiredMs = Int64((now.timeIntervalSince1970 - 300) * 1000)
        let credsJSON = #"{"access_token":"ya29.old","refresh_token":"1//valid-refresh","expiry_date":\#(expiredMs)}"#
        try Data(credsJSON.utf8).write(to: tempDir.appendingPathComponent("oauth_creds.json"))

        let mockHTTP = SequentialMockHTTPClient { request in
            let urlString = request.url?.absoluteString ?? ""
            if urlString.contains("oauth2.googleapis.com/token") {
                let tokenResp = #"{"access_token":"ya29.fresh","expires_in":3600}"#
                return HTTPResponse(data: Data(tokenResp.utf8), statusCode: 200)
            }
            let authHeader = request.value(forHTTPHeaderField: "Authorization") ?? ""
            guard authHeader == "Bearer ya29.fresh" else {
                return HTTPResponse(data: Data(), statusCode: 401)
            }
            if urlString.contains("loadCodeAssist") {
                return HTTPResponse(data: Data(#"{"currentTier":{"id":"free-tier"}}"#.utf8), statusCode: 200)
            }
            let quotaResp = #"{"buckets":[{"modelId":"gemini-2.5-flash","remainingFraction":0.95}]}"#
            return HTTPResponse(data: Data(quotaResp.utf8), statusCode: 200)
        }

        let provider = GeminiQuotaProvider(
            homeURL: tempDir,
            clientCredentialsOverride: GeminiOAuthClientCredentials(clientID: "cid", clientSecret: "csec"),
            httpClient: mockHTTP,
            nowProvider: { now }
        )

        let snapshot = try await provider.fetchQuota()
        #expect(snapshot.windows.count == 1)
        #expect(abs(snapshot.windows[0].remainingPercent - 95.0) < 0.01)
    }
}
