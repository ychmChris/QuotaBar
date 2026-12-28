import CFNetwork
import Foundation

/// Reads macOS System Proxy settings (`CFNetworkCopySystemProxySettings`) and formats standard proxy env vars
/// so CLI subprocesses (`agy`, `codex`) spawned from a GUI `.app` respect the same proxy as desktop apps.
public enum SystemProxyDetector {
    public struct DetectedProxy: Sendable, Equatable {
        public let httpProxy: String?
        public let httpsProxy: String?
        public let allProxy: String?
        public let noProxy: String

        public var summary: String? {
            httpsProxy ?? httpProxy ?? allProxy
        }
    }

    public static func detectSystemProxy() -> DetectedProxy {
        guard let raw = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any] else {
            return DetectedProxy(httpProxy: nil, httpsProxy: nil, allProxy: nil, noProxy: "127.0.0.1,localhost,::1")
        }
        return parse(settingsDict: raw)
    }

    public static func parse(settingsDict: [String: Any]) -> DetectedProxy {
        let httpEnabled = (settingsDict[kCFNetworkProxiesHTTPEnable as String] as? NSNumber)?.intValue == 1
        let httpHost = settingsDict[kCFNetworkProxiesHTTPProxy as String] as? String
        let httpPort = (settingsDict[kCFNetworkProxiesHTTPPort as String] as? NSNumber)?.intValue

        let httpsEnabled = (settingsDict[kCFNetworkProxiesHTTPSEnable as String] as? NSNumber)?.intValue == 1
        let httpsHost = settingsDict[kCFNetworkProxiesHTTPSProxy as String] as? String
        let httpsPort = (settingsDict[kCFNetworkProxiesHTTPSPort as String] as? NSNumber)?.intValue

        let socksEnabled = (settingsDict[kCFNetworkProxiesSOCKSEnable as String] as? NSNumber)?.intValue == 1
        let socksHost = settingsDict[kCFNetworkProxiesSOCKSProxy as String] as? String
        let socksPort = (settingsDict[kCFNetworkProxiesSOCKSPort as String] as? NSNumber)?.intValue

        let httpProxy: String? = (httpEnabled && !(httpHost ?? "").isEmpty && (httpPort ?? 0) > 0)
            ? "http://\(httpHost!):\(httpPort!)"
            : nil

        let httpsProxy: String? = (httpsEnabled && !(httpsHost ?? "").isEmpty && (httpsPort ?? 0) > 0)
            ? "http://\(httpsHost!):\(httpsPort!)"
            : nil

        let allProxy: String? = (socksEnabled && !(socksHost ?? "").isEmpty && (socksPort ?? 0) > 0)
            ? "socks5://\(socksHost!):\(socksPort!)"
            : nil

        var noProxyEntries = ["127.0.0.1", "localhost", "::1"]
        if let exceptions = settingsDict[kCFNetworkProxiesExceptionsList as String] as? [String] {
            for item in exceptions where !item.isEmpty && !noProxyEntries.contains(item) {
                noProxyEntries.append(item)
            }
        }

        return DetectedProxy(
            httpProxy: httpProxy,
            httpsProxy: httpsProxy,
            allProxy: allProxy,
            noProxy: noProxyEntries.joined(separator: ",")
        )
    }

    public static func proxyEnvironment(
        customProxyURL: String? = nil,
        detected: DetectedProxy? = nil
    ) -> [String: String] {
        var env: [String: String] = [:]

        if let custom = customProxyURL?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            env["HTTP_PROXY"] = custom
            env["HTTPS_PROXY"] = custom
            env["http_proxy"] = custom
            env["https_proxy"] = custom
            env["ALL_PROXY"] = custom
            env["all_proxy"] = custom
            env["NO_PROXY"] = "127.0.0.1,localhost,::1"
            env["no_proxy"] = "127.0.0.1,localhost,::1"
            return env
        }

        let sys = detected ?? detectSystemProxy()
        if let http = sys.httpProxy {
            env["HTTP_PROXY"] = http
            env["http_proxy"] = http
        }
        if let https = sys.httpsProxy ?? sys.httpProxy {
            env["HTTPS_PROXY"] = https
            env["https_proxy"] = https
        }
        // Only emit ALL_PROXY=socks5:// when no HTTP/HTTPS proxy is configured;
        // setting both causes many Node/Go/gRPC CLIs (including agy) to fail TLS over SOCKS.
        if env.isEmpty, let socks = sys.allProxy {
            env["ALL_PROXY"] = socks
            env["all_proxy"] = socks
        }
        if !env.isEmpty {
            env["NO_PROXY"] = sys.noProxy
            env["no_proxy"] = sys.noProxy
        }
        return env
    }
}

public struct ProcessOutput: Sendable, Equatable {
    public let stdout: Data
    public let stderr: Data
    public let exitCode: Int32

    public init(stdout: Data, stderr: Data = Data(), exitCode: Int32 = 0) {
        self.stdout = stdout
        self.stderr = stderr
        self.exitCode = exitCode
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

public protocol SubprocessRunner: Sendable {
    func run(
        executableURL: URL,
        arguments: [String],
        extraEnvironment: [String: String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput
}

public extension SubprocessRunner {
    func run(
        executableURL: URL,
        arguments: [String],
        timeout: TimeInterval
    ) async throws -> ProcessOutput {
        try await run(
            executableURL: executableURL,
            arguments: arguments,
            extraEnvironment: [:],
            timeout: timeout
        )
    }
}

public enum SubprocessError: Error, LocalizedError, Sendable {
    case launchFailed(String)
    case timedOut(TimeInterval)

    public var errorDescription: String? {
        switch self {
        case .launchFailed(let message): "启动命令失败：\(message)"
        case .timedOut(let seconds): "命令执行超时（\(Int(seconds))s）。"
        }
    }
}

/// Standard `Foundation.Process` runner with enriched macOS GUI PATH and deadlock-free pipe reading.
public final class DefaultSubprocessRunner: SubprocessRunner {
    public init() {}

    public static func enrichedEnvironment(customProxyURL: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let extraPaths = [
            "\(home)/.local/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.antigravity/antigravity/bin",
            "/usr/bin",
            "/bin"
        ]
        let existing = env["PATH"] ?? ""
        let merged = (extraPaths + existing.split(separator: ":").map(String.init))
            .reduce(into: [String]()) { acc, item in
                if !item.isEmpty && !acc.contains(item) {
                    acc.append(item)
                }
            }
        env["PATH"] = merged.joined(separator: ":")

        // Forward macOS System Proxy (or explicit user proxy) if proxy vars are not already set in the environment.
        let hasCustomProxy = !(customProxyURL?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasExistingEnvProxy = env["HTTPS_PROXY"] != nil || env["https_proxy"] != nil || env["ALL_PROXY"] != nil || env["all_proxy"] != nil
        if hasCustomProxy || !hasExistingEnvProxy {
            let proxyVars = SystemProxyDetector.proxyEnvironment(customProxyURL: customProxyURL)
            for (k, v) in proxyVars {
                env[k] = v
            }
        }
        return env
    }

    public func run(
        executableURL: URL,
        arguments: [String],
        extraEnvironment: [String: String] = [:],
        timeout: TimeInterval = 15
    ) async throws -> ProcessOutput {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = executableURL
                process.arguments = arguments
                var env = Self.enrichedEnvironment()
                for (key, value) in extraEnvironment {
                    env[key] = value
                }
                process.environment = env

                let stdoutPipe = Pipe()
                let stderrPipe = Pipe()
                process.standardOutput = stdoutPipe
                process.standardError = stderrPipe
                process.standardInput = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: SubprocessError.launchFailed(error.localizedDescription))
                    return
                }

                let group = DispatchGroup()
                nonisolated(unsafe) var outData = Data()
                nonisolated(unsafe) var errData = Data()

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                group.enter()
                DispatchQueue.global(qos: .utility).async {
                    errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    group.leave()
                }

                let finishedSemaphore = DispatchSemaphore(value: 0)
                process.terminationHandler = { _ in
                    finishedSemaphore.signal()
                }

                let waitResult = finishedSemaphore.wait(timeout: .now() + timeout)
                if waitResult == .timedOut {
                    if process.isRunning {
                        process.terminate()
                    }
                    continuation.resume(throwing: SubprocessError.timedOut(timeout))
                    return
                }

                group.wait()
                continuation.resume(
                    returning: ProcessOutput(
                        stdout: outData,
                        stderr: errData,
                        exitCode: process.terminationStatus
                    )
                )
            }
        }
    }
}

public enum ExecutableLocator {
    /// Finds the first executable file matching any candidate absolute path, globbed tool roots,
    /// `PATH` entries, or the user's login shell (`zsh -lc 'command -v <name>'`).
    public static func locate(
        customPath: String?,
        explicitCandidates: [String],
        binaryName: String,
        environment: [String: String] = DefaultSubprocessRunner.enrichedEnvironment(),
        allowLoginShellLookup: Bool = true
    ) -> URL? {
        let fm = FileManager.default

        if let customPath {
            let trimmed = customPath.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let expanded = (trimmed as NSString).expandingTildeInPath
                if fm.isExecutableFile(atPath: expanded) {
                    return URL(fileURLWithPath: expanded)
                }
            }
        }

        for candidate in explicitCandidates {
            let expanded = (candidate as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return URL(fileURLWithPath: expanded)
            }
        }

        // Check common Node/JS version managers (nvm, fnm, volta, pnpm, bun, mise, asdf).
        let home = fm.homeDirectoryForCurrentUser.path
        let extraStaticDirs = [
            "\(home)/.volta/bin",
            "\(home)/Library/pnpm",
            "\(home)/.bun/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/.asdf/shims",
            "\(home)/.cargo/bin",
            "\(home)/.npm-global/bin"
        ]
        for dir in extraStaticDirs {
            let candidate = "\(dir)/\(binaryName)"
            if fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }

        // Scan nvm versions sorted descending so newest Node comes first.
        let nvmRoot = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvmRoot) {
            for version in versions.sorted(by: >) {
                let candidate = "\(nvmRoot)/\(version)/bin/\(binaryName)"
                if fm.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }

        if let pathEnv = environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/\(binaryName)"
                if fm.isExecutableFile(atPath: candidate) {
                    return URL(fileURLWithPath: candidate)
                }
            }
        }

        if allowLoginShellLookup, let shellResolved = locateViaLoginShell(binaryName: binaryName) {
            return shellResolved
        }

        return nil
    }

    /// Searches recursively (bounded depth) inside an `.app` bundle's `Contents/Resources` for an executable named `binaryName`.
    public static func locateInsideAppBundle(
        appBundlePath: String,
        binaryName: String,
        maxDepth: Int = 5
    ) -> URL? {
        let fm = FileManager.default
        let expandedApp = (appBundlePath as NSString).expandingTildeInPath
        let resourcesURL = URL(fileURLWithPath: expandedApp, isDirectory: true)
            .appendingPathComponent("Contents/Resources", isDirectory: true)

        guard fm.fileExists(atPath: resourcesURL.path) else { return nil }

        // Fast direct check first.
        let direct = resourcesURL.appendingPathComponent(binaryName)
        if fm.isExecutableFile(atPath: direct.path) {
            return direct
        }

        let baseComponentsCount = resourcesURL.pathComponents.count
        guard let enumerator = fm.enumerator(
            at: resourcesURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        for case let url as URL in enumerator {
            let depth = url.pathComponents.count - baseComponentsCount
            if depth > maxDepth {
                enumerator.skipDescendants()
                continue
            }
            if url.lastPathComponent == binaryName {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir),
                   !isDir.boolValue,
                   fm.isExecutableFile(atPath: url.path) {
                    return url
                }
            }
        }
        return nil
    }

    /// Resolves a binary via the user's login shell (`zsh -lc 'command -v <name>'`) with a short timeout.
    private static func locateViaLoginShell(binaryName: String, timeout: TimeInterval = 2.0) -> URL? {
        // Guard against unexpected characters since this is passed to `command -v`.
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !binaryName.isEmpty,
              binaryName.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v \(binaryName)"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            return nil
        }

        guard process.terminationStatus == 0 else { return nil }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        guard let output = String(data: data, encoding: .utf8)?
            .split(whereSeparator: \.isNewline)
            .last
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !output.isEmpty,
              output.hasPrefix("/"),
              FileManager.default.isExecutableFile(atPath: output) else {
            return nil
        }
        return URL(fileURLWithPath: output)
    }
}
