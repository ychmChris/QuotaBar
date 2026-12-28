import Foundation

public struct CodexAppServerResult: Sendable, Equatable {
    public let rateLimitsJSON: Data
    public let accountJSON: Data?

    public init(rateLimitsJSON: Data, accountJSON: Data? = nil) {
        self.rateLimitsJSON = rateLimitsJSON
        self.accountJSON = accountJSON
    }
}

public protocol CodexAppServerTransport: Sendable {
    func queryRateLimitsAndAccount(
        executableURL: URL,
        codexHomeOverride: URL?,
        timeout: TimeInterval
    ) async throws -> CodexAppServerResult
}

/// Communicates with the Codex Desktop App's bundled `codex app-server` over stdio JSON-RPC 2.0.
/// Works seamlessly whether Codex Desktop App stores credentials in macOS Keychain or isolated `CODEX_HOME/auth.json`.
public final class StdioCodexAppServerTransport: CodexAppServerTransport {
    public init() {}

    public func queryRateLimitsAndAccount(
        executableURL: URL,
        codexHomeOverride: URL? = nil,
        timeout: TimeInterval = 12
    ) async throws -> CodexAppServerResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = ["app-server"]
                var env = DefaultSubprocessRunner.enrichedEnvironment()
                if let codexHomeOverride {
                    env["CODEX_HOME"] = codexHomeOverride.path
                }
                process.environment = env

                let stdinPipe = Pipe()
                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardInput = stdinPipe
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: SubprocessError.launchFailed(error.localizedDescription))
                    return
                }

                defer {
                    try? stdinPipe.fileHandleForWriting.close()
                    if process.isRunning {
                        process.terminate()
                    }
                }

                // Drain stderr in background so stderr never blocks the child process.
                nonisolated(unsafe) var stderrData = Data()
                DispatchQueue.global(qos: .utility).async {
                    stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                }

                func writeLine(_ dict: [String: Any]) throws {
                    var data = try JSONSerialization.data(withJSONObject: dict)
                    data.append(0x0A)
                    try stdinPipe.fileHandleForWriting.write(contentsOf: data)
                }

                do {
                    try writeLine([
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "initialize",
                        "params": [
                            "clientInfo": [
                                "name": "QuotaBar",
                                "version": "0.2.0"
                            ]
                        ]
                    ])
                } catch {
                    continuation.resume(throwing: SubprocessError.launchFailed("写入 initialize 请求失败：\(error.localizedDescription)"))
                    return
                }

                let deadline = Date().addingTimeInterval(timeout)
                let readHandle = stdoutPipe.fileHandleForReading
                var buffer = Data()
                var sentQueries = false
                var rateLimitsResponse: Data?
                var accountResponse: Data?

                // Enforce hard timeout by terminating child process if deadline elapses.
                let timeoutTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                timeoutTimer.schedule(deadline: .now() + timeout)
                timeoutTimer.setEventHandler {
                    if process.isRunning {
                        process.terminate()
                    }
                }
                timeoutTimer.resume()
                defer { timeoutTimer.cancel() }

                while Date() < deadline {
                    let chunk = readHandle.availableData
                    if chunk.isEmpty {
                        break
                    }
                    buffer.append(chunk)

                    while let newlineIndex = buffer.firstIndex(of: 0x0A) {
                        let lineData = Data(buffer[..<newlineIndex])
                        buffer.removeSubrange(...newlineIndex)

                        guard !lineData.isEmpty,
                              let json = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                            continue
                        }

                        let responseID = Self.extractIntID(json["id"])
                        if responseID == 1, !sentQueries {
                            sentQueries = true
                            try? writeLine([
                                "jsonrpc": "2.0",
                                "method": "notifications/initialized",
                                "params": [:]
                            ])
                            try? writeLine([
                                "jsonrpc": "2.0",
                                "id": 2,
                                "method": "account/rateLimits/read",
                                "params": [:]
                            ])
                            try? writeLine([
                                "jsonrpc": "2.0",
                                "id": 3,
                                "method": "account/read",
                                "params": [:]
                            ])
                        } else if responseID == 2 {
                            rateLimitsResponse = lineData
                        } else if responseID == 3 {
                            accountResponse = lineData
                        }

                        if rateLimitsResponse != nil && accountResponse != nil {
                            continuation.resume(
                                returning: CodexAppServerResult(
                                    rateLimitsJSON: rateLimitsResponse!,
                                    accountJSON: accountResponse
                                )
                            )
                            return
                        }
                    }
                }

                if let rateLimitsResponse {
                    continuation.resume(
                        returning: CodexAppServerResult(
                            rateLimitsJSON: rateLimitsResponse,
                            accountJSON: accountResponse
                        )
                    )
                    return
                }

                let stderrText = String(data: stderrData.prefix(240), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if Date() >= deadline {
                    continuation.resume(throwing: SubprocessError.timedOut(timeout))
                } else {
                    continuation.resume(
                        throwing: SubprocessError.launchFailed(
                            stderrText.isEmpty ? "codex app-server 未返回额度数据。" : stderrText
                        )
                    )
                }
            }
        }
    }

    private static func extractIntID(_ raw: Any?) -> Int? {
        if let intVal = raw as? Int { return intVal }
        if let numVal = raw as? NSNumber { return numVal.intValue }
        if let strVal = raw as? String { return Int(strVal) }
        return nil
    }
}

public enum CodexAppServerClient {
    /// Standard locations for Codex Desktop App's bundled CLI and standalone Codex CLI.
    public static let defaultCandidatePaths: [String] = [
        "/Applications/Codex.app/Contents/Resources/codex",
        "~/Applications/Codex.app/Contents/Resources/codex",
        "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
        "~/.local/bin/codex",
        "~/.npm-global/bin/codex"
    ]

    public static func locateBinary(customPath: String? = nil) -> URL? {
        let envCustom = ProcessInfo.processInfo.environment["CODEX_CLI_PATH"]
        let resolvedCustom = (customPath?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customPath
            : envCustom

        // 1. Direct path / CLI paths / nvm / volta / login shell lookup.
        if let direct = ExecutableLocator.locate(
            customPath: resolvedCustom,
            explicitCandidates: defaultCandidatePaths,
            binaryName: "codex"
        ) {
            return direct
        }

        // 2. Deep scan inside Codex.app / ChatGPT.app bundles (handles `app.asar.unpacked/.../codex`).
        for bundlePath in [
            "/Applications/Codex.app",
            "~/Applications/Codex.app",
            "/Applications/ChatGPT.app",
            "~/Applications/ChatGPT.app"
        ] {
            if let bundled = ExecutableLocator.locateInsideAppBundle(appBundlePath: bundlePath, binaryName: "codex") {
                return bundled
            }
        }

        // 3. Check OpenAI Codex IDE extensions (VS Code / Cursor / Antigravity).
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let extRoots = [
            "\(home)/.vscode/extensions",
            "\(home)/.cursor/extensions",
            "\(home)/.antigravity/extensions"
        ]
        for root in extRoots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items.sorted(by: >) where item.lowercased().contains("openai") || item.lowercased().contains("codex") {
                for arch in ["macos-aarch64", "darwin-arm64", "macos-x86_64", "darwin-x64"] {
                    let candidate = "\(root)/\(item)/bin/\(arch)/codex"
                    if fm.isExecutableFile(atPath: candidate) {
                        return URL(fileURLWithPath: candidate)
                    }
                }
            }
        }

        return nil
    }

    // MARK: - JSON-RPC Response Decoding

    private struct RPCEnvelope<T: Decodable>: Decodable {
        let result: T?
        let error: RPCError?
    }

    private struct RPCError: Decodable {
        let code: Int?
        let message: String?
    }

    private struct RateLimitsResult: Decodable {
        let rateLimits: RateLimitsPayload?
        let rateLimitsByLimitId: [String: RateLimitsPayload]?

        enum CodingKeys: String, CodingKey {
            case rateLimits
            case rateLimitsSnake = "rate_limits"
            case rateLimitsByLimitId
            case rateLimitsByLimitIdSnake = "rate_limits_by_limit_id"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.rateLimits = try container.decodeIfPresent(RateLimitsPayload.self, forKey: .rateLimits)
                ?? container.decodeIfPresent(RateLimitsPayload.self, forKey: .rateLimitsSnake)
            self.rateLimitsByLimitId = try container.decodeIfPresent([String: RateLimitsPayload].self, forKey: .rateLimitsByLimitId)
                ?? container.decodeIfPresent([String: RateLimitsPayload].self, forKey: .rateLimitsByLimitIdSnake)
        }
    }

    private struct RateLimitsPayload: Decodable {
        let primary: RateWindow?
        let secondary: RateWindow?
        let planType: String?

        enum CodingKeys: String, CodingKey {
            case primary
            case secondary
            case primaryWindow = "primary_window"
            case secondaryWindow = "secondary_window"
            case planType
            case planTypeSnake = "plan_type"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.primary = try container.decodeIfPresent(RateWindow.self, forKey: .primary)
                ?? container.decodeIfPresent(RateWindow.self, forKey: .primaryWindow)
            self.secondary = try container.decodeIfPresent(RateWindow.self, forKey: .secondary)
                ?? container.decodeIfPresent(RateWindow.self, forKey: .secondaryWindow)
            self.planType = try container.decodeIfPresent(String.self, forKey: .planType)
                ?? container.decodeIfPresent(String.self, forKey: .planTypeSnake)
        }
    }

    private struct RateWindow: Decodable {
        let usedPercent: Double?
        let windowDurationMins: Double?
        let resetsAt: Double?

        enum CodingKeys: String, CodingKey {
            case usedPercent
            case usedPercentSnake = "used_percent"
            case windowDurationMins
            case windowDurationMinsSnake = "window_duration_mins"
            case limitWindowSeconds = "limit_window_seconds"
            case resetsAt
            case resetsAtSnake = "resets_at"
            case resetAt = "reset_at"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.usedPercent = try container.decodeIfPresent(Double.self, forKey: .usedPercent)
                ?? container.decodeIfPresent(Double.self, forKey: .usedPercentSnake)
            if let mins = try container.decodeIfPresent(Double.self, forKey: .windowDurationMins)
                ?? container.decodeIfPresent(Double.self, forKey: .windowDurationMinsSnake) {
                self.windowDurationMins = mins
            } else if let secs = try container.decodeIfPresent(Double.self, forKey: .limitWindowSeconds) {
                self.windowDurationMins = secs / 60.0
            } else {
                self.windowDurationMins = nil
            }
            self.resetsAt = try container.decodeIfPresent(Double.self, forKey: .resetsAt)
                ?? container.decodeIfPresent(Double.self, forKey: .resetsAtSnake)
                ?? container.decodeIfPresent(Double.self, forKey: .resetAt)
        }

        var resolvedResetDate: Date? {
            guard let resetsAt, resetsAt > 0 else { return nil }
            let seconds = resetsAt > 1e12 ? resetsAt / 1000.0 : resetsAt
            return Date(timeIntervalSince1970: seconds)
        }
    }

    private struct AccountResult: Decodable {
        let account: AccountBody?
        let authMode: String?

        struct AccountBody: Decodable {
            let email: String?
            let planType: String?
            let type: String?

            enum CodingKeys: String, CodingKey {
                case email
                case planType
                case planTypeSnake = "plan_type"
                case type
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                self.email = try container.decodeIfPresent(String.self, forKey: .email)
                self.planType = try container.decodeIfPresent(String.self, forKey: .planType)
                    ?? container.decodeIfPresent(String.self, forKey: .planTypeSnake)
                self.type = try container.decodeIfPresent(String.self, forKey: .type)
            }
        }
    }

    public static func parseRPCResult(
        _ rpcResult: CodexAppServerResult,
        now: Date = Date()
    ) throws -> QuotaSnapshot {
        let decoder = JSONDecoder()

        let rateEnvelope: RPCEnvelope<RateLimitsResult>
        do {
            rateEnvelope = try decoder.decode(RPCEnvelope<RateLimitsResult>.self, from: rpcResult.rateLimitsJSON)
        } catch {
            throw QuotaError.invalidResponse(
                provider: .codex,
                detail: "codex app-server 返回解析失败：\(error.localizedDescription)"
            )
        }

        if let rpcError = rateEnvelope.error {
            let message = rpcError.message ?? "未知 RPC 错误"
            if message.localizedCaseInsensitiveContains("auth")
                || message.localizedCaseInsensitiveContains("login")
                || message.localizedCaseInsensitiveContains("unauthenticated") {
                throw QuotaError.notAuthenticated(
                    provider: .codex,
                    detail: "Codex 尚未登录（\(message)），请先在 Codex 桌面端登录 ChatGPT 账号。"
                )
            }
            throw QuotaError.networkFailure(provider: .codex, detail: "codex app-server 错误：\(message)")
        }

        let payload = rateEnvelope.result?.rateLimits
            ?? rateEnvelope.result?.rateLimitsByLimitId?["codex"]
            ?? rateEnvelope.result?.rateLimitsByLimitId?.values.first

        guard let payload else {
            throw QuotaError.noDataAvailable(
                provider: .codex,
                detail: "Codex 桌面端暂未返回额度窗口（请确认已用 ChatGPT 订阅账号登录，而非纯 API Key）。"
            )
        }

        var windows: [QuotaWindow] = []
        if let primary = payload.primary, let used = primary.usedPercent {
            let seconds = (primary.windowDurationMins ?? 300) * 60
            windows.append(
                QuotaWindow(
                    id: "codex-primary",
                    title: TimeFormatting.windowLabel(seconds: seconds, fallback: "5h 窗口"),
                    subtitle: "短期滚动限额",
                    usedPercent: used,
                    resetsAt: primary.resolvedResetDate,
                    windowSeconds: seconds
                )
            )
        }

        if let secondary = payload.secondary, let used = secondary.usedPercent {
            let seconds = (secondary.windowDurationMins ?? 10_080) * 60
            windows.append(
                QuotaWindow(
                    id: "codex-secondary",
                    title: TimeFormatting.windowLabel(seconds: seconds, fallback: "7d 周期"),
                    subtitle: "每周总限额",
                    usedPercent: used,
                    resetsAt: secondary.resolvedResetDate,
                    windowSeconds: seconds
                )
            )
        }

        guard !windows.isEmpty else {
            throw QuotaError.noDataAvailable(
                provider: .codex,
                detail: "codex app-server 返回的 rateLimits 中不包含有效窗口。"
            )
        }

        var email: String?
        var planType = payload.planType
        if let accountData = rpcResult.accountJSON,
           let accountEnvelope = try? decoder.decode(RPCEnvelope<AccountResult>.self, from: accountData),
           let account = accountEnvelope.result?.account {
            email = account.email
            if planType == nil {
                planType = account.planType
            }
        }

        return QuotaSnapshot(
            provider: .codex,
            source: .desktopApp,
            account: AccountInfo(
                email: email,
                planName: CodexQuotaProvider.formatPlanName(planType)
            ),
            windows: windows,
            fetchedAt: now
        )
    }
}
