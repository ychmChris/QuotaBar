import Foundation

/// Represents a monitored Codex account profile.
/// The built-in default profile inherits Codex Desktop App's default `~/.codex` & Keychain login;
/// additional profiles use isolated `CODEX_HOME` directories with `cli_auth_credentials_store = "file"`.
public struct CodexAccountProfile: Identifiable, Codable, Sendable, Equatable {
    public let id: String
    public var name: String
    /// Empty string means default Desktop App / `~/.codex` location; non-empty specifies an isolated `CODEX_HOME`.
    public var homePath: String
    public var isEnabled: Bool
    public var isDefaultDesktop: Bool

    public static let defaultID = "default"

    public static var defaultDesktop: CodexAccountProfile {
        CodexAccountProfile(
            id: defaultID,
            name: "主账号（桌面端）",
            homePath: "",
            isEnabled: true,
            isDefaultDesktop: true
        )
    }

    public init(
        id: String = UUID().uuidString.lowercased(),
        name: String,
        homePath: String,
        isEnabled: Bool = true,
        isDefaultDesktop: Bool = false
    ) {
        self.id = id
        self.name = name
        self.homePath = homePath
        self.isEnabled = isEnabled
        self.isDefaultDesktop = isDefaultDesktop
    }

    /// The resolved directory URL for reading `auth.json` and `sessions/`.
    public var resolvedHomeURL: URL {
        let trimmed = homePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return CodexAuthReader.defaultHomeURL()
        }
        return PathResolver.expandTilde(trimmed)
    }

    /// Explicit `CODEX_HOME` environment override to pass to `codex app-server` / `codex login`.
    /// Returns `nil` for the default desktop profile so Codex inherits its native default & Keychain behavior.
    public var explicitCodexHomeOverride: URL? {
        let trimmed = homePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && isDefaultDesktop {
            return nil
        }
        return resolvedHomeURL
    }
}

public enum CodexProfileManager {
    public static var profilesRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".quotabar", isDirectory: true)
            .appendingPathComponent("codex-profiles", isDirectory: true)
    }

    /// Creates a new isolated `CODEX_HOME` directory and writes `config.toml` configured for file credential storage
    /// so logging into additional accounts never overwrites the primary account's macOS Keychain login.
    public static func prepareIsolatedDirectory(for profileID: String, customRoot: URL? = nil) throws -> URL {
        let root = customRoot ?? profilesRootURL
        let dirURL = root.appendingPathComponent(profileID, isDirectory: true)
        let fm = FileManager.default

        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)

        let configURL = dirURL.appendingPathComponent("config.toml", isDirectory: false)
        if !fm.fileExists(atPath: configURL.path) {
            let content = """
            # Managed by QuotaBar for isolated multi-account Codex monitoring.
            # Keeps tokens inside this folder's auth.json without overwriting Codex.app's Keychain login.
            cli_auth_credentials_store = "file"
            """
            try Data(content.utf8).write(to: configURL)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        } else if let existing = try? String(contentsOf: configURL, encoding: .utf8),
                  !existing.contains("cli_auth_credentials_store") {
            let updated = existing + "\ncli_auth_credentials_store = \"file\"\n"
            try Data(updated.utf8).write(to: configURL)
        }

        return dirURL
    }

    /// Ensures `config.toml` inside a user-supplied custom `CODEX_HOME` sets file credential storage if missing.
    public static func ensureFileCredentialStore(in directoryURL: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let configURL = directoryURL.appendingPathComponent("config.toml", isDirectory: false)
        if !fm.fileExists(atPath: configURL.path) {
            let content = "cli_auth_credentials_store = \"file\"\n"
            try Data(content.utf8).write(to: configURL)
        }
    }

    public static func hasAuthFile(for profile: CodexAccountProfile) -> Bool {
        let authURL = profile.resolvedHomeURL.appendingPathComponent("auth.json", isDirectory: false)
        return FileManager.default.fileExists(atPath: authURL.path)
    }

    /// Launches `CODEX_HOME=<dir> codex login` so the user can authenticate an extra ChatGPT account in their browser.
    public static func runBrowserLogin(
        for profile: CodexAccountProfile,
        customBinaryPath: String? = nil,
        subprocessRunner: SubprocessRunner = DefaultSubprocessRunner(),
        timeout: TimeInterval = 180
    ) async throws {
        guard let binaryURL = CodexAppServerClient.locateBinary(customPath: customBinaryPath) else {
            throw QuotaError.binaryNotFound(
                provider: .codex,
                installCommand: "npm install -g @openai/codex",
                detail: "未找到 codex 命令（已自动扫描 Codex.app、nvm/Homebrew 和 PATH）。可运行 `npm install -g @openai/codex` 安装后再点「浏览器登录」，或先点「导入当前凭证」直接复用桌面端的 ~/.codex/auth.json。"
            )
        }

        let dirURL = profile.resolvedHomeURL
        if !profile.isDefaultDesktop {
            try ensureFileCredentialStore(in: dirURL)
        }

        var extraEnv: [String: String] = [:]
        if let codexHome = profile.explicitCodexHomeOverride {
            extraEnv["CODEX_HOME"] = codexHome.path
        }

        let output = try await subprocessRunner.run(
            executableURL: binaryURL,
            arguments: ["login"],
            extraEnvironment: extraEnv,
            timeout: timeout
        )

        guard output.exitCode == 0 else {
            let detail = (output.stderrString + "\n" + output.stdoutString)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw QuotaError.networkFailure(
                provider: .codex,
                detail: detail.isEmpty ? "codex login 未完成（退出码 \(output.exitCode)）。" : String(detail.prefix(240))
            )
        }

        // Tighten file permissions on auth.json for safety.
        let authURL = dirURL.appendingPathComponent("auth.json", isDirectory: false)
        if FileManager.default.fileExists(atPath: authURL.path) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authURL.path)
        }
    }

    /// Copies the currently active `~/.codex/auth.json` into an isolated profile directory (if file-based auth exists).
    public static func importCurrentAuthFile(into profile: CodexAccountProfile) throws {
        let sourceURL = CodexAuthReader.defaultHomeURL().appendingPathComponent("auth.json", isDirectory: false)
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "当前 ~/.codex/auth.json 不存在（桌面端可能使用 Keychain 存储），请直接使用「浏览器登录」。"
            )
        }

        let targetDir = profile.resolvedHomeURL
        try ensureFileCredentialStore(in: targetDir)
        let targetAuthURL = targetDir.appendingPathComponent("auth.json", isDirectory: false)
        let data = try Data(contentsOf: sourceURL)
        try data.write(to: targetAuthURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetAuthURL.path)
    }
}
