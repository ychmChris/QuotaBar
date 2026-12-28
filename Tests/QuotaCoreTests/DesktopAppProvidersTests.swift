import Foundation
import Testing
@testable import QuotaCore

private final class MockRPCTransport: CodexAppServerTransport, @unchecked Sendable {
    private let handler: @Sendable (URL?) async throws -> CodexAppServerResult

    init(handler: @escaping @Sendable (URL?) async throws -> CodexAppServerResult) {
        self.handler = handler
    }

    func queryRateLimitsAndAccount(
        executableURL: URL,
        codexHomeOverride: URL?,
        timeout: TimeInterval
    ) async throws -> CodexAppServerResult {
        try await handler(codexHomeOverride)
    }
}

private final class MockSubprocessRunner: SubprocessRunner, @unchecked Sendable {
    private let handler: @Sendable (URL, [String], [String: String]) async throws -> ProcessOutput

    init(handler: @escaping @Sendable (URL, [String], [String: String]) async throws -> ProcessOutput) {
        self.handler = handler
    }

    func run(
        executableURL: URL,
        arguments: [String],
        extraEnvironment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput {
        try await handler(executableURL, arguments, extraEnvironment)
    }
}

@Suite("Desktop App & Multi-Account Providers Tests")
struct DesktopAppProvidersTests {
    @Test("Parses Codex Desktop App app-server JSON-RPC rateLimits and account")
    func parseCodexAppServerRPC() throws {
        let rateLimitsJSON = """
        {
          "jsonrpc": "2.0",
          "id": 2,
          "result": {
            "rateLimits": {
              "primary": {
                "usedPercent": 18,
                "windowDurationMins": 300,
                "resetsAt": 1784520000
              },
              "secondary": {
                "usedPercent": 42,
                "windowDurationMins": 10080,
                "resetsAt": 1785100000
              }
            }
          }
        }
        """

        let accountJSON = """
        {
          "jsonrpc": "2.0",
          "id": 3,
          "result": {
            "account": {
              "email": "desktop.user@example.com",
              "planType": "plus"
            },
            "authMode": "chatgpt"
          }
        }
        """

        let snapshot = try CodexAppServerClient.parseRPCResult(
            CodexAppServerResult(
                rateLimitsJSON: Data(rateLimitsJSON.utf8),
                accountJSON: Data(accountJSON.utf8)
            )
        )

        #expect(snapshot.provider == .codex)
        #expect(snapshot.source == .desktopApp)
        #expect(snapshot.account.email == "desktop.user@example.com")
        #expect(snapshot.account.planName == "Plus")
        #expect(snapshot.windows.count == 2)
        #expect(snapshot.windows[0].title.hasPrefix("5h "))
        #expect(snapshot.windows[0].remainingPercent == 82)
        #expect(snapshot.windows[1].title.hasPrefix("7d "))
        #expect(snapshot.windows[1].remainingPercent == 58)
    }

    @Test("CodexQuotaProvider forwards isolated CODEX_HOME for extra accounts and leaves nil for default desktop account")
    func codexMultiAccountIsolation() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-multi-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let tempBin = tempRoot.appendingPathComponent("mock-codex")
        try Data("#!/bin/sh\n".utf8).write(to: tempBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempBin.path)

        // Prepare isolated profile directory and verify config.toml sets file credential storage.
        let isolatedDir = try CodexProfileManager.prepareIsolatedDirectory(for: "work-acct", customRoot: tempRoot)
        let configText = try String(contentsOf: isolatedDir.appendingPathComponent("config.toml"), encoding: .utf8)
        #expect(configText.contains(#"cli_auth_credentials_store = "file""#))

        let defaultProfile = CodexAccountProfile.defaultDesktop
        let workProfile = CodexAccountProfile(
            id: "work-acct",
            name: "工作号",
            homePath: isolatedDir.path,
            isEnabled: true,
            isDefaultDesktop: false
        )

        #expect(defaultProfile.explicitCodexHomeOverride == nil)
        #expect(workProfile.explicitCodexHomeOverride?.path == isolatedDir.path)

        let transport = MockRPCTransport { codexHome in
            if codexHome == nil {
                return CodexAppServerResult(
                    rateLimitsJSON: Data(#"{"jsonrpc":"2.0","id":2,"result":{"rateLimits":{"primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1784520000}}}}"#.utf8)
                )
            }
            #expect(codexHome?.path == isolatedDir.path)
            return CodexAppServerResult(
                rateLimitsJSON: Data(#"{"jsonrpc":"2.0","id":2,"result":{"rateLimits":{"primary":{"usedPercent":5,"windowDurationMins":300,"resetsAt":1784520000}}}}"#.utf8)
            )
        }

        let mainProvider = CodexQuotaProvider(
            profile: defaultProfile,
            sourceMode: .desktopAppServer,
            customBinaryPath: tempBin.path,
            appServerTransport: transport
        )
        let workProvider = CodexQuotaProvider(
            profile: workProfile,
            sourceMode: .desktopAppServer,
            customBinaryPath: tempBin.path,
            appServerTransport: transport
        )

        let mainSnapshot = try await mainProvider.fetchQuota()
        let workSnapshot = try await workProvider.fetchQuota()
        #expect(mainSnapshot.windows[0].remainingPercent == 75)
        #expect(workSnapshot.windows[0].remainingPercent == 95)
    }

    @Test("CodexProfileManager runs codex login with isolated CODEX_HOME environment variable")
    func codexProfileBrowserLoginEnv() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-login-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        let tempBin = tempRoot.appendingPathComponent("mock-codex")
        try Data("#!/bin/sh\n".utf8).write(to: tempBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempBin.path)

        let profileDir = try CodexProfileManager.prepareIsolatedDirectory(for: "acct-2", customRoot: tempRoot)
        let profile = CodexAccountProfile(id: "acct-2", name: "小号", homePath: profileDir.path, isDefaultDesktop: false)

        let runner = MockSubprocessRunner { _, args, env in
            #expect(args == ["login"])
            #expect(env["CODEX_HOME"] == profileDir.path)
            return ProcessOutput(stdout: Data("Logged in".utf8), exitCode: 0)
        }

        try await CodexProfileManager.runBrowserLogin(
            for: profile,
            customBinaryPath: tempBin.path,
            subprocessRunner: runner
        )
    }

    @Test("Parses Antigravity agy usage --json groups, ignores epoch-zero reset_time, sorts Gemini & 5h first")
    func parseAgyUsageJSON() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    {
                      "id": "3p-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 1.0,
                      "reset_time": "1970-01-01T00:00:00Z"
                    },
                    {
                      "id": "3p-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.9,
                      "reset_time": "2026-12-28T19:00:00Z"
                    }
                  ]
                },
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-weekly",
                      "name": "Weekly Limit Remaining",
                      "window": "weekly",
                      "remaining_fraction": 0.72,
                      "reset_time": "2026-12-31T22:52:15Z"
                    },
                    {
                      "id": "gemini-5h",
                      "name": "Five Hour Limit Remaining",
                      "window": "5h",
                      "remaining_fraction": 0.15,
                      "reset_time": "2026-12-28T17:30:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let snapshot = try AntigravityQuotaProvider.parseAgyUsageJSON(Data(json.utf8))
        #expect(snapshot.provider == .gemini)
        #expect(snapshot.source == .desktopApp)
        #expect(snapshot.account.planName == "Antigravity")
        #expect(snapshot.windows.count == 4)

        #expect(snapshot.windows[0].title == "Gemini · 5h 窗口")
        #expect(abs(snapshot.windows[0].remainingPercent - 15.0) < 0.01)
        #expect(snapshot.windows[0].resetsAt != nil)

        #expect(snapshot.windows[1].title == "Gemini · 7d 周期")
        #expect(abs(snapshot.windows[1].remainingPercent - 72.0) < 0.01)

        #expect(snapshot.windows[2].title == "Claude / GPT · 5h 窗口")
        #expect(snapshot.windows[3].title == "Claude / GPT · 7d 周期")
        #expect(snapshot.windows[3].resetsAt == nil)
        #expect(snapshot.lowestRemainingPercent != nil)
        #expect(abs((snapshot.lowestRemainingPercent ?? 0) - 15.0) < 0.01)
    }

    @Test("Parses Antigravity statusline quota map fallback format")
    func parseAgyStatuslinePayload() throws {
        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let json = """
        {
          "model": "gemini",
          "quota": {
            "gemini-5h": {
              "remaining_fraction": 0.88,
              "reset_in_seconds": 7200
            }
          }
        }
        """

        let snapshot = try AntigravityQuotaProvider.parseAgyUsageJSON(Data(json.utf8), now: now)
        #expect(snapshot.windows.count == 1)
        #expect(snapshot.windows[0].title == "Gemini · 5h 窗口")
        #expect(abs(snapshot.windows[0].remainingPercent - 88.0) < 0.01)
        #expect(snapshot.windows[0].resetsAt == now.addingTimeInterval(7200))
    }

    @Test("AntigravityQuotaProvider runs agy usage --json and parses output with preamble")
    func antigravityProviderRunsSubprocess() async throws {
        let tempBin = FileManager.default.temporaryDirectory
            .appendingPathComponent("mock-agy-\(UUID().uuidString)")
        try Data("#!/bin/sh\n".utf8).write(to: tempBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempBin.path)
        defer { try? FileManager.default.removeItem(at: tempBin) }

        let runner = MockSubprocessRunner { _, args, _ in
            #expect(args == ["usage", "--json"])
            let out = """
            Checking account...
            {"status":"SUCCESS","data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-5h","window":"5h","remaining_fraction":0.64,"reset_time":"2026-12-28T20:00:00Z"}]}]}}
            """
            return ProcessOutput(stdout: Data(out.utf8), exitCode: 0)
        }

        let provider = AntigravityQuotaProvider(
            customBinaryPath: tempBin.path,
            subprocessRunner: runner
        )
        let snapshot = try await provider.fetchQuota()
        #expect(snapshot.source == .desktopApp)
        #expect(snapshot.windows.count == 1)
        #expect(abs(snapshot.windows[0].remainingPercent - 64.0) < 0.01)
    }

    @Test("SystemProxyDetector parses macOS CFNetwork proxy dictionary and supports custom override")
    func systemProxyParsing() {
        let dict: [String: Any] = [
            "HTTPEnable": 1,
            "HTTPProxy": "127.0.0.1",
            "HTTPPort": 7890,
            "HTTPSEnable": 1,
            "HTTPSProxy": "127.0.0.1",
            "HTTPSPort": 7890,
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7891
        ]

        let detected = SystemProxyDetector.parse(settingsDict: dict)
        #expect(detected.httpProxy == "http://127.0.0.1:7890")
        #expect(detected.httpsProxy == "http://127.0.0.1:7890")
        #expect(detected.allProxy == "socks5://127.0.0.1:7891")

        let env = SystemProxyDetector.proxyEnvironment(customProxyURL: nil, detected: detected)
        #expect(env["HTTPS_PROXY"] == "http://127.0.0.1:7890")
        #expect(env["ALL_PROXY"] == nil) // Avoid conflicting SOCKS ALL_PROXY when HTTP/HTTPS proxy is active.
        #expect(env["NO_PROXY"]?.contains("127.0.0.1") == true)

        let socksOnly = SystemProxyDetector.parse(settingsDict: [
            "SOCKSEnable": 1,
            "SOCKSProxy": "127.0.0.1",
            "SOCKSPort": 7891
        ])
        let socksEnv = SystemProxyDetector.proxyEnvironment(customProxyURL: nil, detected: socksOnly)
        #expect(socksEnv["ALL_PROXY"] == "socks5://127.0.0.1:7891")

        let customEnv = SystemProxyDetector.proxyEnvironment(customProxyURL: "http://127.0.0.1:8888", detected: detected)
        #expect(customEnv["HTTPS_PROXY"] == "http://127.0.0.1:8888")
        #expect(customEnv["ALL_PROXY"] == "http://127.0.0.1:8888")
    }

    @Test("CodexAccountSwitcher promotes default account losslessly, syncs rotated tokens back, and switches round-trip")
    func codexAccountSwitcherRoundTrip() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-switcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let desktopHome = tempRoot.appendingPathComponent("desktop-codex", isDirectory: true)
        let profilesRoot = tempRoot.appendingPathComponent("profiles", isDirectory: true)
        let backupsRoot = tempRoot.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: desktopHome, withIntermediateDirectories: true)

        func makeAuthJSON(email: String, accountID: String, token: String, refresh: String) -> Data {
            let header = Data(#"{"alg":"RS256"}"#.utf8).base64EncodedString()
            let payload = (try! JSONSerialization.data(withJSONObject: ["email": email]))
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            let jwt = "\(header).\(payload).sig"
            let json = """
            {
              "auth_mode": "chatgpt",
              "tokens": {
                "id_token": "\(jwt)",
                "access_token": "\(token)",
                "refresh_token": "\(refresh)",
                "account_id": "\(accountID)"
              }
            }
            """
            return Data(json.utf8)
        }

        // Initial state: Account 1 lives in `~/.codex/auth.json` (unpromoted default profile).
        let acct1Data = makeAuthJSON(email: "one@example.com", accountID: "org-1", token: "tok-1", refresh: "rt-1")
        try acct1Data.write(to: desktopHome.appendingPathComponent("auth.json"))

        // Account 2 lives in its own isolated profile folder.
        let acct2Dir = try CodexProfileManager.prepareIsolatedDirectory(for: "acct-2", customRoot: profilesRoot)
        let acct2Data = makeAuthJSON(email: "two@example.com", accountID: "org-2", token: "tok-2", refresh: "rt-2")
        try acct2Data.write(to: acct2Dir.appendingPathComponent("auth.json"))

        // Account 3 has no auth.json yet (should fail safely).
        let acct3Dir = try CodexProfileManager.prepareIsolatedDirectory(for: "acct-3", customRoot: profilesRoot)

        let initialProfiles = [
            CodexAccountProfile.defaultDesktop,
            CodexAccountProfile(id: "acct-2", name: "工作号", homePath: acct2Dir.path, isDefaultDesktop: false),
            CodexAccountProfile(id: "acct-3", name: "未登录号", homePath: acct3Dir.path, isDefaultDesktop: false)
        ]

        // 0. Guard: switching to unauthenticated acct-3 must throw and leave desktop auth untouched.
        #expect(throws: QuotaError.self) {
            _ = try CodexAccountSwitcher.switchActiveAuth(
                to: "acct-3",
                profiles: initialProfiles,
                desktopCodexHomeURL: desktopHome,
                profilesRootURL: profilesRoot,
                backupsRootURL: backupsRoot
            )
        }
        let stillAcct1 = try CodexAuthReader.readCredentials(from: desktopHome)
        #expect(stillAcct1.email == "one@example.com")

        // 1. Switch from Account 1 -> Account 2.
        let switchTo2 = try CodexAccountSwitcher.switchActiveAuth(
            to: "acct-2",
            profiles: initialProfiles,
            desktopCodexHomeURL: desktopHome,
            profilesRootURL: profilesRoot,
            backupsRootURL: backupsRoot
        )
        #expect(switchTo2.promotedDefaultProfile == true)
        #expect(switchTo2.updatedProfiles[0].homePath.isEmpty == false)

        // Desktop `~/.codex/auth.json` is now Account 2, while Account 1's credentials were safely preserved!
        let activeAfter1 = try CodexAuthReader.readCredentials(from: desktopHome)
        #expect(activeAfter1.email == "two@example.com")
        #expect(activeAfter1.accessToken == "tok-2")
        #expect(CodexAccountSwitcher.detectActiveProfileID(profiles: switchTo2.updatedProfiles, desktopCodexHomeURL: desktopHome) == "acct-2")

        let preservedAcct1 = try CodexAuthReader.readCredentials(from: switchTo2.updatedProfiles[0].resolvedHomeURL)
        #expect(preservedAcct1.email == "one@example.com")
        #expect(preservedAcct1.refreshToken == "rt-1")

        // 2. Simulate Codex.app rotating Account 2's refresh token while Account 2 is running.
        let acct2Rotated = makeAuthJSON(email: "two@example.com", accountID: "org-2", token: "tok-2-new", refresh: "rt-2-rotated")
        try acct2Rotated.write(to: desktopHome.appendingPathComponent("auth.json"))

        // 3. Switch back to Account 1 -> Account 2's rotated token must be synced back into acct-2's folder!
        let switchBackTo1 = try CodexAccountSwitcher.switchActiveAuth(
            to: CodexAccountProfile.defaultID,
            profiles: switchTo2.updatedProfiles,
            desktopCodexHomeURL: desktopHome,
            profilesRootURL: profilesRoot,
            backupsRootURL: backupsRoot
        )
        #expect(switchBackTo1.syncedBackProfileID == "acct-2")

        let activeAfter2 = try CodexAuthReader.readCredentials(from: desktopHome)
        #expect(activeAfter2.email == "one@example.com")
        #expect(CodexAccountSwitcher.detectActiveProfileID(profiles: switchBackTo1.updatedProfiles, desktopCodexHomeURL: desktopHome) == CodexAccountProfile.defaultID)

        let syncedAcct2 = try CodexAuthReader.readCredentials(from: acct2Dir)
        #expect(syncedAcct2.refreshToken == "rt-2-rotated")
        #expect(syncedAcct2.accessToken == "tok-2-new")
    }

    @Test("BarkPushClient normalizes official, copied-sample, self-hosted, and bare-key endpoints")
    func barkEndpointParsing() throws {
        let official = try BarkPushClient.parseEndpoint(from: "https://api.day.app/AbCdEf123/")
        #expect(official.pushURL.absoluteString == "https://api.day.app/push")
        #expect(official.deviceKey == "AbCdEf123")

        let copiedSample = try BarkPushClient.parseEndpoint(from: "https://api.day.app/AbCdEf123/这里改成你自己的推送内容")
        #expect(copiedSample.pushURL.absoluteString == "https://api.day.app/push")
        #expect(copiedSample.deviceKey == "AbCdEf123")

        let selfHosted = try BarkPushClient.parseEndpoint(from: "https://bark.example.com:8443/MyKey999")
        #expect(selfHosted.pushURL.absoluteString == "https://bark.example.com:8443/push")
        #expect(selfHosted.deviceKey == "MyKey999")

        let bareKey = try BarkPushClient.parseEndpoint(from: "OnlyDeviceKey42")
        #expect(bareKey.pushURL.absoluteString == "https://api.day.app/push")
        #expect(bareKey.deviceKey == "OnlyDeviceKey42")
    }

    @Test("BarkPushClient sends JSON POST payload and formats multi-account summaries")
    func barkSendAndSummary() async throws {
        final class CaptureHTTP: HTTPClient, @unchecked Sendable {
            var lastRequest: URLRequest?
            let response: HTTPResponse
            init(response: HTTPResponse) { self.response = response }
            func send(_ request: URLRequest) async throws -> HTTPResponse {
                lastRequest = request
                return response
            }
        }

        let mock = CaptureHTTP(response: HTTPResponse(data: Data(#"{"code":200,"message":"success"}"#.utf8), statusCode: 200))
        let client = BarkPushClient(httpClient: mock)

        try await client.send(
            rawEndpoint: "https://api.day.app/KeyXYZ/",
            title: "Codex 额度已耗尽",
            body: "5h 窗口 剩余 0%",
            level: .timeSensitive,
            sound: "bell"
        )

        let req = try #require(mock.lastRequest)
        #expect(req.url?.absoluteString == "https://api.day.app/push")
        #expect(req.httpMethod == "POST")
        let bodyDict = try #require(req.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(bodyDict["device_key"] as? String == "KeyXYZ")
        #expect(bodyDict["level"] as? String == "timeSensitive")
        #expect(bodyDict["sound"] as? String == "bell")

        let now = Date(timeIntervalSince1970: 1_784_500_000)
        let snap = QuotaSnapshot(
            provider: .codex,
            source: .desktopApp,
            windows: [
                QuotaWindow(id: "p", title: "5h 窗口", usedPercent: 100, resetsAt: now.addingTimeInterval(3600)),
                QuotaWindow(id: "s", title: "7d 周期", usedPercent: 16, resetsAt: now.addingTimeInterval(86_400 * 3))
            ],
            fetchedAt: now
        )
        let summary = BarkPushClient.formatSummaryBody(entries: [("主号", snap)], now: now)
        #expect(summary.contains("主号"))
        #expect(summary.contains("5h 窗口 0%"))
        #expect(summary.contains("7d 周期 84%"))
    }
}
