import Foundation

public actor GeminiQuotaProvider: QuotaProvider {
    public nonisolated let id: ProviderID = .gemini

    public static let loadCodeAssistEndpoint = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    public static let retrieveQuotaEndpoint = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!

    private let homeURL: URL
    private let clientCredentialsOverride: GeminiOAuthClientCredentials?
    private let httpClient: HTTPClient
    private let nowProvider: @Sendable () -> Date

    private var cachedAccessToken: String?
    private var cachedAccessTokenExpiry: Date?
    private var cachedProjectID: String?
    private var cachedTierName: String?

    public init(
        homeURL: URL = GeminiAuthReader.defaultHomeURL(),
        clientCredentialsOverride: GeminiOAuthClientCredentials? = nil,
        httpClient: HTTPClient = URLSessionHTTPClient(),
        nowProvider: @escaping @Sendable () -> Date = Date.init
    ) {
        self.homeURL = homeURL
        self.clientCredentialsOverride = clientCredentialsOverride
        self.httpClient = httpClient
        self.nowProvider = nowProvider
    }

    public func fetchQuota() async throws -> QuotaSnapshot {
        let now = nowProvider()
        let diskCreds = try GeminiAuthReader.readCredentials(from: homeURL)

        var accessToken = try await resolveValidAccessToken(from: diskCreds, now: now)

        // Step 1: Discover tier & project (cached after first success).
        if cachedProjectID == nil && cachedTierName == nil {
            do {
                let info = try await fetchCodeAssistInfo(accessToken: accessToken)
                cachedProjectID = info.projectID
                cachedTierName = info.tierName
            } catch QuotaError.tokenExpired {
                accessToken = try await forceRefreshToken(from: diskCreds, now: now)
                if let info = try? await fetchCodeAssistInfo(accessToken: accessToken) {
                    cachedProjectID = info.projectID
                    cachedTierName = info.tierName
                }
            } catch {
                // Non-fatal: retrieveUserQuota can still succeed with an empty `{}` body.
            }
        }

        // Step 2: Query quota buckets (with 401 refresh retry and phantom-project 403 retry).
        let quotaResponse: HTTPResponse
        do {
            quotaResponse = try await requestQuota(accessToken: accessToken, projectID: cachedProjectID)
        } catch QuotaError.tokenExpired {
            accessToken = try await forceRefreshToken(from: diskCreds, now: now)
            quotaResponse = try await requestQuota(accessToken: accessToken, projectID: cachedProjectID)
        }

        return try Self.parseQuotaResponse(
            quotaResponse.data,
            email: diskCreds.email,
            tierName: cachedTierName,
            projectID: cachedProjectID,
            now: now
        )
    }

    // MARK: - Token Lifecycle

    private func resolveValidAccessToken(from diskCreds: GeminiOAuthCredentials, now: Date) async throws -> String {
        if let cached = cachedAccessToken,
           let expiry = cachedAccessTokenExpiry,
           expiry.timeIntervalSince(now) > 60 {
            return cached
        }

        if !diskCreds.isExpired(now: now) {
            cachedAccessToken = diskCreds.accessToken
            cachedAccessTokenExpiry = diskCreds.expiryDate
            return diskCreds.accessToken
        }

        return try await forceRefreshToken(from: diskCreds, now: now)
    }

    private func forceRefreshToken(from diskCreds: GeminiOAuthCredentials, now: Date) async throws -> String {
        guard let refreshToken = diskCreds.refreshToken, !refreshToken.isEmpty else {
            throw QuotaError.tokenExpired(
                provider: .gemini,
                detail: "Gemini OAuth Token 已过期且缺少 refresh_token，请在终端运行 `gemini` 重新登录。"
            )
        }

        guard let clientCreds = GeminiAuthReader.resolveClientCredentials(override: clientCredentialsOverride) else {
            throw QuotaError.tokenExpired(
                provider: .gemini,
                detail: "Gemini OAuth Token 已过期。请在终端运行一次 `gemini` 自动续期，或在设置中配置 OAuth Client 信息。"
            )
        }

        let refreshed = try await GeminiAuthReader.refreshAccessToken(
            refreshToken: refreshToken,
            clientCredentials: clientCreds,
            httpClient: httpClient,
            now: now
        )
        cachedAccessToken = refreshed.accessToken
        cachedAccessTokenExpiry = refreshed.expiryDate
        return refreshed.accessToken
    }

    // MARK: - Code Assist API Calls

    private struct CodeAssistInfo {
        let projectID: String?
        let tierName: String?
    }

    private func fetchCodeAssistInfo(accessToken: String) async throws -> CodeAssistInfo {
        var request = URLRequest(url: Self.loadCodeAssistEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let body: [String: Any] = [
            "metadata": [
                "ideType": "IDE_UNSPECIFIED",
                "platform": "PLATFORM_UNSPECIFIED",
                "pluginType": "GEMINI"
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let response: HTTPResponse
        do {
            response = try await httpClient.send(request)
        } catch {
            throw QuotaError.networkFailure(provider: .gemini, detail: error.localizedDescription)
        }

        if response.statusCode == 401 {
            throw QuotaError.tokenExpired(provider: .gemini, detail: "Gemini OAuth Token 已失效。")
        }
        guard (200...299).contains(response.statusCode) else {
            throw QuotaError.httpError(provider: .gemini, statusCode: response.statusCode, detail: "loadCodeAssist 失败")
        }

        return Self.parseLoadCodeAssist(response.data)
    }

    private func requestQuota(accessToken: String, projectID: String?) async throws -> HTTPResponse {
        let response = try await sendRetrieveQuota(accessToken: accessToken, projectID: projectID)

        if response.statusCode == 401 {
            throw QuotaError.tokenExpired(provider: .gemini, detail: "Gemini OAuth Token 已失效（HTTP 401）。")
        }

        // Work around personal Google One AI Pro "phantom project" 403 by retrying with empty payload `{}`.
        if response.statusCode == 403, projectID != nil {
            cachedProjectID = nil
            let retryResponse = try await sendRetrieveQuota(accessToken: accessToken, projectID: nil)
            if (200...299).contains(retryResponse.statusCode) {
                return retryResponse
            }
            throw failureError(for: retryResponse)
        }

        guard (200...299).contains(response.statusCode) else {
            throw failureError(for: response)
        }

        return response
    }

    private func sendRetrieveQuota(accessToken: String, projectID: String?) async throws -> HTTPResponse {
        var request = URLRequest(url: Self.retrieveQuotaEndpoint)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let projectID, !projectID.isEmpty {
            request.httpBody = try JSONSerialization.data(withJSONObject: ["project": projectID])
        } else {
            request.httpBody = Data("{}".utf8)
        }

        do {
            return try await httpClient.send(request)
        } catch {
            throw QuotaError.networkFailure(provider: .gemini, detail: error.localizedDescription)
        }
    }

    private func failureError(for response: HTTPResponse) -> QuotaError {
        if response.statusCode == 429 {
            let retryAfter = response.headerValue(named: "Retry-After").flatMap(TimeInterval.init)
            return QuotaError.rateLimited(provider: .gemini, retryAfterSeconds: retryAfter)
        }
        let snippet = String(data: response.data.prefix(200), encoding: .utf8) ?? ""
        return QuotaError.httpError(
            provider: .gemini,
            statusCode: response.statusCode,
            detail: snippet.isEmpty ? "retrieveUserQuota 请求失败" : snippet
        )
    }

    // MARK: - Response Parsing (Static & Unit-Testable)

    private struct RawLoadCodeAssist: Decodable {
        let cloudaicompanionProject: ProjectField?
        let currentTier: TierInfo?

        enum ProjectField: Decodable {
            case string(String)
            case object(id: String?)

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self = .string(str)
                    return
                }
                let dict = try container.decode([String: String].self)
                self = .object(id: dict["id"])
            }

            var value: String? {
                switch self {
                case .string(let value): value.isEmpty ? nil : value
                case .object(let id): id?.isEmpty == false ? id : nil
                }
            }
        }

        struct TierInfo: Decodable {
            let id: String?
            let name: String?
        }
    }

    private struct RawQuotaResponse: Decodable {
        let buckets: [RawQuotaBucket]?
    }

    private struct RawQuotaBucket: Decodable {
        let modelId: String?
        let remainingFraction: Double?
        let remainingAmount: String?
        let resetTime: String?
        let tokenType: String?
    }

    private static func parseLoadCodeAssist(_ data: Data) -> CodeAssistInfo {
        guard let decoded = try? JSONDecoder().decode(RawLoadCodeAssist.self, from: data) else {
            return CodeAssistInfo(projectID: nil, tierName: nil)
        }
        let tier = formatTierName(id: decoded.currentTier?.id, name: decoded.currentTier?.name)
        return CodeAssistInfo(projectID: decoded.cloudaicompanionProject?.value, tierName: tier)
    }

    public static func parseQuotaResponse(
        _ data: Data,
        email: String? = nil,
        tierName: String? = nil,
        projectID: String? = nil,
        now: Date = Date()
    ) throws -> QuotaSnapshot {
        let decoded: RawQuotaResponse
        do {
            decoded = try JSONDecoder().decode(RawQuotaResponse.self, from: data)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .gemini,
                detail: "retrieveUserQuota 解析失败：\(error.localizedDescription)"
            )
        }

        let rawBuckets = decoded.buckets ?? []
        guard !rawBuckets.isEmpty else {
            throw QuotaError.noDataAvailable(
                provider: .gemini,
                detail: "接口未返回可用模型配额桶（buckets 为空）。"
            )
        }

        // Collapse multiple tokenType buckets per modelId, keeping the most constrained (lowest remainingFraction).
        var tightestByModel: [String: RawQuotaBucket] = [:]
        for bucket in rawBuckets {
            guard let modelID = bucket.modelId, !modelID.isEmpty else { continue }
            let fraction = bucket.remainingFraction ?? 1.0
            if let existing = tightestByModel[modelID] {
                if fraction < (existing.remainingFraction ?? 1.0) {
                    tightestByModel[modelID] = bucket
                }
            } else {
                tightestByModel[modelID] = bucket
            }
        }

        let sortedModels = tightestByModel.values.sorted { lhs, rhs in
            let leftRank = modelSortRank(lhs.modelId ?? "")
            let rightRank = modelSortRank(rhs.modelId ?? "")
            if leftRank != rightRank {
                return leftRank < rightRank
            }
            return (lhs.modelId ?? "") > (rhs.modelId ?? "")
        }

        let windows: [QuotaWindow] = sortedModels.compactMap { bucket in
            guard let modelID = bucket.modelId else { return nil }
            let remainingFraction = max(0.0, min(1.0, bucket.remainingFraction ?? 1.0))
            let usedPercent = (1.0 - remainingFraction) * 100.0
            let resetDate = bucket.resetTime.flatMap(TimeFormatting.parseISO8601)
            let detail: String? = bucket.remainingAmount.map { amount in
                if let type = bucket.tokenType?.lowercased(), type == "requests" {
                    return "剩余 \(amount) 次"
                }
                return "剩余 \(amount)"
            }

            return QuotaWindow(
                id: "gemini-\(modelID)",
                title: friendlyModelName(modelID),
                subtitle: modelID,
                usedPercent: usedPercent,
                resetsAt: resetDate,
                remainingDetail: detail
            )
        }

        guard !windows.isEmpty else {
            throw QuotaError.noDataAvailable(
                provider: .gemini,
                detail: "未解析到有效的 Gemini 模型额度信息。"
            )
        }

        return QuotaSnapshot(
            provider: .gemini,
            source: .liveAPI,
            account: AccountInfo(
                email: email,
                planName: tierName ?? "Gemini CLI",
                projectOrAccountID: projectID
            ),
            windows: windows,
            fetchedAt: now
        )
    }

    private static func formatTierName(id: String?, name: String?) -> String? {
        if let name, !name.isEmpty {
            return name
        }
        guard let id, !id.isEmpty else { return nil }
        switch id.lowercased() {
        case "free-tier": return "Free"
        case "standard-tier": return "Standard"
        case "legacy-tier": return "Legacy"
        default: return id
        }
    }

    private static func modelSortRank(_ modelID: String) -> Int {
        let lower = modelID.lowercased()
        if lower.contains("pro") { return 0 }
        if lower.contains("flash-lite") { return 2 }
        if lower.contains("flash") { return 1 }
        return 3
    }

    public static func friendlyModelName(_ modelID: String) -> String {
        let cleaned = modelID
            .replacingOccurrences(of: "-preview", with: "")
            .replacingOccurrences(of: "-exp", with: "")
        let parts = cleaned.split(separator: "-").map { segment -> String in
            let s = String(segment)
            if s.first?.isNumber == true {
                return s
            }
            return s.capitalized
        }
        return parts.joined(separator: " ")
    }
}
