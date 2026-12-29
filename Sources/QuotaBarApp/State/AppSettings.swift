import Foundation
import Observation
import Security
import ServiceManagement
import QuotaCore

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Sendable {
    case dualBars
    case dualPercent
    case lowestPercent
    case iconOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dualBars: L10n.text("双条微缩进度条（上5h / 下7d）", en: "Dual Mini Bars (5h Top / 7d Bottom)")
        case .dualPercent: L10n.text("进度条 + 百分比（如 0% / 84%）", en: "Bars + Percentages (e.g. 0% / 84%)")
        case .lowestPercent: L10n.text("最低剩余百分比", en: "Lowest Remaining %")
        case .iconOnly: L10n.text("仅图标", en: "Icon Only")
        }
    }
}

/// Controls which account is displayed in the macOS menu bar icon.
public enum MenuBarTarget: Sendable, Equatable, Hashable {
    case activeCodexAccount
    case codexAccount(id: String)
    case gemini
    case overview

    public var rawStorageValue: String {
        switch self {
        case .activeCodexAccount: "codex:active"
        case .codexAccount(let id): "codex:\(id)"
        case .gemini: "gemini"
        case .overview: "overview"
        }
    }

    public init?(rawStorageValue: String) {
        if rawStorageValue == "codex:active" {
            self = .activeCodexAccount
        } else if rawStorageValue == "gemini" {
            self = .gemini
        } else if rawStorageValue == "overview" {
            self = .overview
        } else if rawStorageValue.hasPrefix("codex:") {
            let id = String(rawStorageValue.dropFirst("codex:".count))
            guard !id.isEmpty else { return nil }
            self = .codexAccount(id: id)
        } else {
            return nil
        }
    }
}

enum KeychainStorage {
    private static let service = "com.quotabar.app.secrets"

    static func save(_ value: String, account: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            delete(account: account)
            return
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)

        var addQuery = query
        addQuery[kSecValueData as String] = data
        SecItemAdd(addQuery as CFDictionary, nil)
    }

    static func load(account: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return ""
        }
        return String(data: data, encoding: .utf8) ?? ""
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

@Observable
@MainActor
final class AppSettings {
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let refreshIntervalSeconds = "qb.refreshIntervalSeconds"
        static let menuBarStyle = "qb.menuBarStyle"
        static let menuBarTarget = "qb.menuBarTarget"
        static let codexEnabled = "qb.codexEnabled"
        static let geminiEnabled = "qb.geminiEnabled"
        static let codexSourceMode = "qb.codexSourceMode"
        static let codexCustomBinaryPath = "qb.codexCustomBinaryPath"
        static let codexCustomHomePath = "qb.codexCustomHomePath"
        static let codexAccounts = "qb.codexAccounts"
        static let geminiSourceMode = "qb.geminiSourceMode"
        static let agyCustomBinaryPath = "qb.agyCustomBinaryPath"
        static let customProxyURL = "qb.customProxyURL"
        static let geminiCustomHomePath = "qb.geminiCustomHomePath"
        static let geminiOAuthClientID = "qb.geminiOAuthClientID"
        static let hideAccountEmail = "qb.hideAccountEmail"
        static let emailDisplayMode = "qb.emailDisplayMode"
        static let demoMode = "qb.demoMode"
        static let notificationsEnabled = "qb.notificationsEnabled"
        static let warningThresholdPercent = "qb.warningThresholdPercent"
        static let criticalThresholdPercent = "qb.criticalThresholdPercent"
        static let notifyOnReset = "qb.notifyOnReset"
        static let autoRestartCodexOnSwitch = "qb.autoRestartCodexOnSwitch"
        static let pinSwitchedAccountToMenuBar = "qb.pinSwitchedAccountToMenuBar"
        static let barkEnabled = "qb.barkEnabled"
        static let barkTimeSensitiveForCritical = "qb.barkTimeSensitiveForCritical"
        static let barkSound = "qb.barkSound"
        static let appLanguage = "qb.appLanguage"
        static let lastUpdateCheckEpoch = "qb.lastUpdateCheckEpoch"
        static let smartSortAccounts = "qb.smartSortAccounts"
        static let showSparklines = "qb.showSparklines"
    }

    private static let geminiSecretKeychainAccount = "gemini_oauth_client_secret"
    private static let barkURLKeychainAccount = "bark_push_url"

    var refreshIntervalSeconds: Int {
        didSet { defaults.set(refreshIntervalSeconds, forKey: Keys.refreshIntervalSeconds) }
    }

    var menuBarStyle: MenuBarDisplayStyle {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: Keys.menuBarStyle) }
    }

    var menuBarTarget: MenuBarTarget {
        didSet { defaults.set(menuBarTarget.rawStorageValue, forKey: Keys.menuBarTarget) }
    }

    var codexEnabled: Bool {
        didSet { defaults.set(codexEnabled, forKey: Keys.codexEnabled) }
    }

    var geminiEnabled: Bool {
        didSet { defaults.set(geminiEnabled, forKey: Keys.geminiEnabled) }
    }

    var codexSourceMode: CodexSourceMode {
        didSet { defaults.set(codexSourceMode.rawValue, forKey: Keys.codexSourceMode) }
    }

    var codexCustomBinaryPath: String {
        didSet { defaults.set(codexCustomBinaryPath, forKey: Keys.codexCustomBinaryPath) }
    }

    var codexAccounts: [CodexAccountProfile] {
        didSet { persistCodexAccounts() }
    }

    var geminiSourceMode: GeminiSourceMode {
        didSet { defaults.set(geminiSourceMode.rawValue, forKey: Keys.geminiSourceMode) }
    }

    var agyCustomBinaryPath: String {
        didSet { defaults.set(agyCustomBinaryPath, forKey: Keys.agyCustomBinaryPath) }
    }

    var customProxyURL: String {
        didSet { defaults.set(customProxyURL, forKey: Keys.customProxyURL) }
    }

    var geminiCustomHomePath: String {
        didSet { defaults.set(geminiCustomHomePath, forKey: Keys.geminiCustomHomePath) }
    }

    var geminiOAuthClientID: String {
        didSet { defaults.set(geminiOAuthClientID, forKey: Keys.geminiOAuthClientID) }
    }

    var geminiOAuthClientSecret: String {
        didSet { KeychainStorage.save(geminiOAuthClientSecret, account: Self.geminiSecretKeychainAccount) }
    }

    var emailDisplayMode: EmailDisplayMode {
        didSet { defaults.set(emailDisplayMode.rawValue, forKey: Keys.emailDisplayMode) }
    }

    var demoMode: Bool {
        didSet { defaults.set(demoMode, forKey: Keys.demoMode) }
    }

    var notificationsEnabled: Bool {
        didSet { defaults.set(notificationsEnabled, forKey: Keys.notificationsEnabled) }
    }

    var warningThresholdPercent: Double {
        didSet { defaults.set(warningThresholdPercent, forKey: Keys.warningThresholdPercent) }
    }

    var criticalThresholdPercent: Double {
        didSet { defaults.set(criticalThresholdPercent, forKey: Keys.criticalThresholdPercent) }
    }

    var notifyOnReset: Bool {
        didSet { defaults.set(notifyOnReset, forKey: Keys.notifyOnReset) }
    }

    var autoRestartCodexOnSwitch: Bool {
        didSet { defaults.set(autoRestartCodexOnSwitch, forKey: Keys.autoRestartCodexOnSwitch) }
    }

    var pinSwitchedAccountToMenuBar: Bool {
        didSet { defaults.set(pinSwitchedAccountToMenuBar, forKey: Keys.pinSwitchedAccountToMenuBar) }
    }

    var barkEnabled: Bool {
        didSet { defaults.set(barkEnabled, forKey: Keys.barkEnabled) }
    }

    var barkURL: String {
        didSet { KeychainStorage.save(barkURL, account: Self.barkURLKeychainAccount) }
    }

    var barkTimeSensitiveForCritical: Bool {
        didSet { defaults.set(barkTimeSensitiveForCritical, forKey: Keys.barkTimeSensitiveForCritical) }
    }

    var barkSound: String {
        didSet { defaults.set(barkSound, forKey: Keys.barkSound) }
    }

    var appLanguage: AppLanguage {
        didSet {
            defaults.set(appLanguage.rawValue, forKey: Keys.appLanguage)
            L10n.preferred = appLanguage
        }
    }

    var smartSortAccounts: Bool {
        didSet { defaults.set(smartSortAccounts, forKey: Keys.smartSortAccounts) }
    }

    var showSparklines: Bool {
        didSet { defaults.set(showSparklines, forKey: Keys.showSparklines) }
    }

    var resolvedLanguage: ResolvedLanguage {
        appLanguage.resolved
    }

    var lastUpdateCheckDate: Date? {
        get {
            let epoch = defaults.double(forKey: Keys.lastUpdateCheckEpoch)
            return epoch > 0 ? Date(timeIntervalSince1970: epoch) : nil
        }
        set {
            defaults.set(newValue?.timeIntervalSince1970 ?? 0, forKey: Keys.lastUpdateCheckEpoch)
        }
    }

    var currentAppVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.3.0"
    }

    var isBarkReady: Bool {
        barkEnabled && !barkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var launchAtLoginError: String?

    var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    var launchAtLogin: Bool {
        get {
            guard isBundledApp else { return false }
            return SMAppService.mainApp.status == .enabled
        }
        set {
            guard isBundledApp else {
                launchAtLoginError = "需运行打包后的 QuotaBar.app 才支持开机自启。"
                return
            }
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchAtLoginError = nil
            } catch {
                launchAtLoginError = "更新开机自启失败：\(error.localizedDescription)"
            }
        }
    }

    var enabledCodexAccounts: [CodexAccountProfile] {
        guard codexEnabled else { return [] }
        return codexAccounts.filter(\.isEnabled)
    }

    var hasAnyEnabledSource: Bool {
        !enabledCodexAccounts.isEmpty || geminiEnabled
    }

    var resolvedGeminiHomeURL: URL {
        let trimmed = geminiCustomHomePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? GeminiAuthReader.defaultHomeURL() : PathResolver.expandTilde(trimmed)
    }

    var resolvedGeminiClientOverride: GeminiOAuthClientCredentials? {
        let id = geminiOAuthClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = geminiOAuthClientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else { return nil }
        return GeminiOAuthClientCredentials(clientID: id, clientSecret: secret)
    }

    // MARK: - Codex Account CRUD

    @discardableResult
    func addCodexAccount(name: String, customHomePath: String = "") throws -> CodexAccountProfile {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = cleanName.isEmpty ? "账号 \(codexAccounts.count + 1)" : cleanName
        let shortID = "acct-\(UUID().uuidString.prefix(8).lowercased())"

        let trimmedPath = customHomePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPath: String
        if trimmedPath.isEmpty {
            let dirURL = try CodexProfileManager.prepareIsolatedDirectory(for: shortID)
            finalPath = dirURL.path
        } else {
            let dirURL = PathResolver.expandTilde(trimmedPath)
            try CodexProfileManager.ensureFileCredentialStore(in: dirURL)
            finalPath = trimmedPath
        }

        let profile = CodexAccountProfile(
            id: shortID,
            name: displayName,
            homePath: finalPath,
            isEnabled: true,
            isDefaultDesktop: false
        )
        codexAccounts.append(profile)
        return profile
    }

    func updateCodexAccount(_ updated: CodexAccountProfile) {
        guard let idx = codexAccounts.firstIndex(where: { $0.id == updated.id }) else { return }
        codexAccounts[idx] = updated
    }

    func moveCodexAccounts(from source: IndexSet, to destination: Int) {
        let moving = source.sorted().map { codexAccounts[$0] }
        var adjustedDestination = destination
        for index in source.sorted(by: >) {
            codexAccounts.remove(at: index)
            if index < adjustedDestination {
                adjustedDestination -= 1
            }
        }
        let clamped = max(0, min(adjustedDestination, codexAccounts.count))
        codexAccounts.insert(contentsOf: moving, at: clamped)
    }

    func removeCodexAccount(id: String) {
        guard let idx = codexAccounts.firstIndex(where: { $0.id == id }),
              !codexAccounts[idx].isDefaultDesktop else {
            return
        }
        codexAccounts.remove(at: idx)
        if menuBarTarget == .codexAccount(id: id) {
            menuBarTarget = .codexAccount(id: codexAccounts.first?.id ?? CodexAccountProfile.defaultID)
        }
    }

    private func persistCodexAccounts() {
        if let data = try? JSONEncoder().encode(codexAccounts) {
            defaults.set(data, forKey: Keys.codexAccounts)
        }
    }

    init() {
        let savedInterval = defaults.integer(forKey: Keys.refreshIntervalSeconds)
        self.refreshIntervalSeconds = savedInterval > 0 ? savedInterval : 180

        if let rawStyle = defaults.string(forKey: Keys.menuBarStyle),
           let parsed = MenuBarDisplayStyle(rawValue: rawStyle) {
            self.menuBarStyle = parsed
        } else {
            self.menuBarStyle = .dualBars
        }

        if let rawTarget = defaults.string(forKey: Keys.menuBarTarget),
           let parsedTarget = MenuBarTarget(rawStorageValue: rawTarget) {
            self.menuBarTarget = parsedTarget
        } else {
            self.menuBarTarget = .activeCodexAccount
        }

        self.codexEnabled = defaults.object(forKey: Keys.codexEnabled) as? Bool ?? true
        self.geminiEnabled = defaults.object(forKey: Keys.geminiEnabled) as? Bool ?? true

        if let rawMode = defaults.string(forKey: Keys.codexSourceMode),
           let mode = CodexSourceMode(rawValue: rawMode) {
            self.codexSourceMode = mode
        } else {
            self.codexSourceMode = .auto
        }

        self.codexCustomBinaryPath = defaults.string(forKey: Keys.codexCustomBinaryPath) ?? ""

        if let savedAccountsData = defaults.data(forKey: Keys.codexAccounts),
           let decoded = try? JSONDecoder().decode([CodexAccountProfile].self, from: savedAccountsData),
           !decoded.isEmpty {
            self.codexAccounts = decoded
        } else {
            var defaultProfile = CodexAccountProfile.defaultDesktop
            if let legacyHome = defaults.string(forKey: Keys.codexCustomHomePath),
               !legacyHome.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                defaultProfile.homePath = legacyHome
            }
            self.codexAccounts = [defaultProfile]
        }

        if let rawGeminiMode = defaults.string(forKey: Keys.geminiSourceMode),
           let mode = GeminiSourceMode(rawValue: rawGeminiMode) {
            self.geminiSourceMode = mode
        } else {
            self.geminiSourceMode = .auto
        }

        self.agyCustomBinaryPath = defaults.string(forKey: Keys.agyCustomBinaryPath) ?? ""
        self.customProxyURL = defaults.string(forKey: Keys.customProxyURL) ?? ""
        self.geminiCustomHomePath = defaults.string(forKey: Keys.geminiCustomHomePath) ?? ""
        self.geminiOAuthClientID = defaults.string(forKey: Keys.geminiOAuthClientID) ?? ""
        self.geminiOAuthClientSecret = KeychainStorage.load(account: Self.geminiSecretKeychainAccount)
        if let rawEmailMode = defaults.string(forKey: Keys.emailDisplayMode),
           let parsedEmailMode = EmailDisplayMode(rawValue: rawEmailMode) {
            self.emailDisplayMode = parsedEmailMode
        } else if defaults.object(forKey: Keys.hideAccountEmail) as? Bool == true {
            self.emailDisplayMode = .hidden
        } else {
            self.emailDisplayMode = .masked
        }
        self.demoMode = defaults.object(forKey: Keys.demoMode) as? Bool ?? false
        self.notificationsEnabled = defaults.object(forKey: Keys.notificationsEnabled) as? Bool ?? true

        let savedWarning = defaults.object(forKey: Keys.warningThresholdPercent) as? Double
        self.warningThresholdPercent = savedWarning ?? 20

        let savedCritical = defaults.object(forKey: Keys.criticalThresholdPercent) as? Double
        self.criticalThresholdPercent = savedCritical ?? 5

        self.notifyOnReset = defaults.object(forKey: Keys.notifyOnReset) as? Bool ?? true
        self.autoRestartCodexOnSwitch = defaults.object(forKey: Keys.autoRestartCodexOnSwitch) as? Bool ?? true
        self.pinSwitchedAccountToMenuBar = defaults.object(forKey: Keys.pinSwitchedAccountToMenuBar) as? Bool ?? true
        self.barkEnabled = defaults.object(forKey: Keys.barkEnabled) as? Bool ?? false
        self.barkURL = KeychainStorage.load(account: Self.barkURLKeychainAccount)
        self.barkTimeSensitiveForCritical = defaults.object(forKey: Keys.barkTimeSensitiveForCritical) as? Bool ?? true
        self.barkSound = defaults.string(forKey: Keys.barkSound) ?? ""

        self.smartSortAccounts = defaults.object(forKey: Keys.smartSortAccounts) as? Bool ?? true
        self.showSparklines = defaults.object(forKey: Keys.showSparklines) as? Bool ?? true

        if let rawLang = defaults.string(forKey: Keys.appLanguage),
           let parsedLang = AppLanguage(rawValue: rawLang) {
            self.appLanguage = parsedLang
        } else {
            self.appLanguage = .system
        }
        L10n.preferred = self.appLanguage
    }
}
