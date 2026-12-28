import Foundation

public struct GeminiOAuthCredentials: Sendable, Equatable {
    public let accessToken: String
    public let refreshToken: String?
    public let idToken: String?
    public let expiryDate: Date?
    public let email: String?

    public init(
        accessToken: String,
        refreshToken: String? = nil,
        idToken: String? = nil,
        expiryDate: Date? = nil,
        email: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.idToken = idToken
        self.expiryDate = expiryDate
        self.email = email
    }

    public func isExpired(now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        guard let expiryDate else { return false }
        return expiryDate.timeIntervalSince(now) <= leeway
    }
}

public struct GeminiOAuthClientCredentials: Sendable, Equatable {
    public let clientID: String
    public let clientSecret: String

    public init(clientID: String, clientSecret: String) {
        self.clientID = clientID
        self.clientSecret = clientSecret
    }
}

public enum GeminiAuthReader {
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!

    private struct RawOAuthCreds: Decodable {
        let accessToken: String?
        let refreshToken: String?
        let idToken: String?
        let expiryDate: Double?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case idToken = "id_token"
            case expiryDate = "expiry_date"
        }
    }

    private struct RefreshTokenResponse: Decodable {
        let accessToken: String
        let expiresIn: Double?
        let idToken: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case expiresIn = "expires_in"
            case idToken = "id_token"
        }
    }

    public static func defaultHomeURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini", isDirectory: true)
    }

    public static func readCredentials(from homeURL: URL) throws -> GeminiOAuthCredentials {
        let credsURL = homeURL.appendingPathComponent("oauth_creds.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: credsURL.path) else {
            throw QuotaError.notAuthenticated(
                provider: .gemini,
                detail: "未找到 \(credsURL.path)。请先在终端运行 `gemini` 并使用 Google 账号登录。"
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: credsURL)
        } catch {
            throw QuotaError.notAuthenticated(
                provider: .gemini,
                detail: "无法读取 \(credsURL.path)：\(error.localizedDescription)"
            )
        }

        return try parseOAuthCredsJSON(data)
    }

    public static func parseOAuthCredsJSON(_ data: Data) throws -> GeminiOAuthCredentials {
        let raw: RawOAuthCreds
        do {
            raw = try JSONDecoder().decode(RawOAuthCreds.self, from: data)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .gemini,
                detail: "oauth_creds.json 格式解析失败：\(error.localizedDescription)"
            )
        }

        guard let accessToken = raw.accessToken, !accessToken.isEmpty else {
            throw QuotaError.notAuthenticated(
                provider: .gemini,
                detail: "oauth_creds.json 中缺少 access_token，请运行 `gemini` 重新授权。"
            )
        }

        let expiryDate: Date? = raw.expiryDate.flatMap { rawEpoch in
            guard rawEpoch > 0 else { return nil }
            let seconds = rawEpoch > 1e12 ? rawEpoch / 1000.0 : rawEpoch
            return Date(timeIntervalSince1970: seconds)
        }

        return GeminiOAuthCredentials(
            accessToken: accessToken,
            refreshToken: raw.refreshToken,
            idToken: raw.idToken,
            expiryDate: expiryDate,
            email: JWTClaimsDecoder.extractEmail(from: raw.idToken)
        )
    }

    /// Discovers Google OAuth client_id & client_secret for silent in-memory token refresh.
    public static func resolveClientCredentials(
        override: GeminiOAuthClientCredentials? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> GeminiOAuthClientCredentials? {
        if let override, !override.clientID.isEmpty, !override.clientSecret.isEmpty {
            return override
        }
        if let envID = environment["GEMINI_OAUTH_CLIENT_ID"], !envID.isEmpty,
           let envSecret = environment["GEMINI_OAUTH_CLIENT_SECRET"], !envSecret.isEmpty {
            return GeminiOAuthClientCredentials(clientID: envID, clientSecret: envSecret)
        }
        return extractFromLocalGeminiCLI()
    }

    /// Exchanges a refresh_token for a new access_token (kept in memory; never mutates CLI files).
    public static func refreshAccessToken(
        refreshToken: String,
        clientCredentials: GeminiOAuthClientCredentials,
        httpClient: HTTPClient,
        now: Date = Date()
    ) async throws -> (accessToken: String, expiryDate: Date?, idToken: String?) {
        var request = URLRequest(url: tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: clientCredentials.clientID),
            URLQueryItem(name: "client_secret", value: clientCredentials.clientSecret)
        ]
        request.httpBody = components.percentEncodedQuery?.data(using: .utf8)

        let response: HTTPResponse
        do {
            response = try await httpClient.send(request)
        } catch {
            throw QuotaError.networkFailure(provider: .gemini, detail: error.localizedDescription)
        }

        guard (200...299).contains(response.statusCode) else {
            throw QuotaError.tokenExpired(
                provider: .gemini,
                detail: "Gemini OAuth Token 刷新失败（HTTP \(response.statusCode)），请在终端运行一次 `gemini` 重新授权。"
            )
        }

        do {
            let decoded = try JSONDecoder().decode(RefreshTokenResponse.self, from: response.data)
            let expiry = decoded.expiresIn.map { now.addingTimeInterval($0) }
            return (decoded.accessToken, expiry, decoded.idToken)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .gemini,
                detail: "OAuth 刷新返回无法解析：\(error.localizedDescription)"
            )
        }
    }

    /// Best-effort lookup of the bundled `oauth2.js` inside a locally installed `@google/gemini-cli`.
    private static func extractFromLocalGeminiCLI() -> GeminiOAuthClientCredentials? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path

        var searchRoots: [String] = [
            "/opt/homebrew/lib/node_modules/@google/gemini-cli",
            "/usr/local/lib/node_modules/@google/gemini-cli",
            "\(home)/.npm-global/lib/node_modules/@google/gemini-cli",
            "\(home)/.volta/tools/image/packages/@google/gemini-cli"
        ]

        // Also resolve common `gemini` binary symlinks.
        for binPath in ["/opt/homebrew/bin/gemini", "/usr/local/bin/gemini", "\(home)/.npm-global/bin/gemini"] {
            if fm.fileExists(atPath: binPath) {
                let resolved = URL(fileURLWithPath: binPath).resolvingSymlinksInPath()
                let packageRoot = resolved.deletingLastPathComponent().deletingLastPathComponent().path
                searchRoots.insert(packageRoot, at: 0)
            }
        }

        let relativeCandidates = [
            "node_modules/@google/gemini-cli-core/dist/src/code_assist/oauth2.js",
            "dist/src/code_assist/oauth2.js",
            "bundle/gemini.js"
        ]

        for root in searchRoots {
            for rel in relativeCandidates {
                let candidatePath = (root as NSString).appendingPathComponent(rel)
                guard fm.fileExists(atPath: candidatePath),
                      let text = try? String(contentsOfFile: candidatePath, encoding: .utf8),
                      let creds = extractClientCreds(fromJavaScript: text) else {
                    continue
                }
                return creds
            }
        }
        return nil
    }

    public static func extractClientCreds(fromJavaScript text: String) -> GeminiOAuthClientCredentials? {
        let idPattern = #"OAUTH_CLIENT_ID\s*=\s*['"]([^'"]+\.apps\.googleusercontent\.com)['"]"#
        let secretPattern = #"OAUTH_CLIENT_SECRET\s*=\s*['"](GOCSPX-[^'"]+)['"]"#

        guard let clientID = firstCapture(pattern: idPattern, in: text),
              let clientSecret = firstCapture(pattern: secretPattern, in: text) else {
            return nil
        }
        return GeminiOAuthClientCredentials(clientID: clientID, clientSecret: clientSecret)
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
