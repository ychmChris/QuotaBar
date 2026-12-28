import Foundation

public struct CodexCredentials: Sendable, Equatable {
    public let accessToken: String
    public let accountID: String?
    public let idToken: String?
    public let refreshToken: String?
    public let authMode: String?
    public let email: String?
    public let planType: String?

    public init(
        accessToken: String,
        accountID: String? = nil,
        idToken: String? = nil,
        refreshToken: String? = nil,
        authMode: String? = nil,
        email: String? = nil,
        planType: String? = nil
    ) {
        self.accessToken = accessToken
        self.accountID = accountID
        self.idToken = idToken
        self.refreshToken = refreshToken
        self.authMode = authMode
        self.email = email
        self.planType = planType
    }
}

public enum CodexAuthReader {
    private struct RawAuthFile: Decodable {
        let authMode: String?
        let openAIAPIKey: String?
        let tokens: RawTokens?
        let accessToken: String?
        let accountID: String?
        let idToken: String?
        let refreshToken: String?

        enum CodingKeys: String, CodingKey {
            case authMode = "auth_mode"
            case openAIAPIKey = "OPENAI_API_KEY"
            case tokens
            case accessToken = "access_token"
            case accountID = "account_id"
            case idToken = "id_token"
            case refreshToken = "refresh_token"
        }
    }

    private struct RawTokens: Decodable {
        let idToken: String?
        let accessToken: String?
        let refreshToken: String?
        let accountID: String?

        enum CodingKeys: String, CodingKey {
            case idToken = "id_token"
            case accessToken = "access_token"
            case refreshToken = "refresh_token"
            case accountID = "account_id"
        }
    }

    public static func defaultHomeURL(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        if let codexHome = environment["CODEX_HOME"],
           !codexHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return PathResolver.expandTilde(codexHome)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
    }

    public static func readCredentials(from homeURL: URL) throws -> CodexCredentials {
        let authURL = homeURL.appendingPathComponent("auth.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: authURL.path) else {
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "未找到 \(authURL.path)。请先运行 `codex login`，或在 ~/.codex/config.toml 中启用文件凭证存储。"
            )
        }

        let data: Data
        do {
            data = try Data(contentsOf: authURL)
        } catch {
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "无法读取 \(authURL.path)：\(error.localizedDescription)"
            )
        }

        return try parseAuthJSON(data)
    }

    public static func parseAuthJSON(_ data: Data) throws -> CodexCredentials {
        let raw: RawAuthFile
        do {
            raw = try JSONDecoder().decode(RawAuthFile.self, from: data)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .codex,
                detail: "auth.json 格式解析失败：\(error.localizedDescription)"
            )
        }

        let accessToken = raw.tokens?.accessToken ?? raw.accessToken
        guard let token = accessToken, !token.isEmpty else {
            if let apiKey = raw.openAIAPIKey, !apiKey.isEmpty {
                throw QuotaError.notAuthenticated(
                    provider: .codex,
                    detail: "当前 Codex 使用的是 API Key 模式而非 ChatGPT 订阅登录，无法查询订阅窗口额度。"
                )
            }
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "auth.json 中缺少 access_token，请运行 `codex login` 重新登录。"
            )
        }

        let idToken = raw.tokens?.idToken ?? raw.idToken
        let accountID = raw.tokens?.accountID ?? raw.accountID
        let refreshToken = raw.tokens?.refreshToken ?? raw.refreshToken

        return CodexCredentials(
            accessToken: token,
            accountID: accountID,
            idToken: idToken,
            refreshToken: refreshToken,
            authMode: raw.authMode,
            email: JWTClaimsDecoder.extractEmail(from: idToken),
            planType: JWTClaimsDecoder.extractChatGPTPlan(from: idToken)
        )
    }
}
