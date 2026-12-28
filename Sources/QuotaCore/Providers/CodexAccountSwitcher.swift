import Foundation

public struct CodexSwitchOutcome: Sendable, Equatable {
    public let targetProfileID: String
    public let updatedProfiles: [CodexAccountProfile]
    public let promotedDefaultProfile: Bool
    public let syncedBackProfileID: String?
    public let backupURL: URL?

    public init(
        targetProfileID: String,
        updatedProfiles: [CodexAccountProfile],
        promotedDefaultProfile: Bool,
        syncedBackProfileID: String?,
        backupURL: URL?
    ) {
        self.targetProfileID = targetProfileID
        self.updatedProfiles = updatedProfiles
        self.promotedDefaultProfile = promotedDefaultProfile
        self.syncedBackProfileID = syncedBackProfileID
        self.backupURL = backupURL
    }
}

/// Handles lossless, atomic switching of the active Codex Desktop App credential file (`~/.codex/auth.json`)
/// across multiple isolated `CodexAccountProfile` directories.
public enum CodexAccountSwitcher {
    public static var backupsRootURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".quotabar", isDirectory: true)
            .appendingPathComponent("codex-backups", isDirectory: true)
    }

    /// Detects which profile currently matches `~/.codex/auth.json` (by email / account_id / token identity).
    public static func detectActiveProfileID(
        profiles: [CodexAccountProfile],
        desktopCodexHomeURL: URL = CodexAuthReader.defaultHomeURL()
    ) -> String? {
        let activeAuthURL = desktopCodexHomeURL.appendingPathComponent("auth.json", isDirectory: false)
        guard let activeData = try? Data(contentsOf: activeAuthURL),
              let activeCreds = try? CodexAuthReader.parseAuthJSON(activeData) else {
            return profiles.first(where: { $0.isDefaultDesktop && $0.homePath.isEmpty })?.id
        }

        // 1. Prefer exact isolated profile match (important once default profile has been promoted).
        for profile in profiles where !profile.homePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let profileAuthURL = profile.resolvedHomeURL.appendingPathComponent("auth.json", isDirectory: false)
            guard let data = try? Data(contentsOf: profileAuthURL),
                  let creds = try? CodexAuthReader.parseAuthJSON(data) else {
                continue
            }
            if credentialsMatch(activeCreds, creds) {
                return profile.id
            }
        }

        // 2. If default profile still points directly to `~/.codex`, it is by definition the active desktop login.
        if let unpromotedDefault = profiles.first(where: {
            $0.isDefaultDesktop && $0.homePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            return unpromotedDefault.id
        }

        return nil
    }

    /// Atomically switches `~/.codex/auth.json` to `targetProfileID` without losing the previous account's credentials:
    /// 1. If the original default desktop profile still points directly to `~/.codex`, copies `~/.codex/auth.json`
    ///    into an isolated profile directory (`~/.quotabar/codex-profiles/default/`) first so it is never lost.
    /// 2. Syncs the latest `~/.codex/auth.json` (including any rotated `refresh_token`) back into the profile
    ///    that currently owns it, or writes a timestamped safety backup if untracked.
    /// 3. Validates and atomically copies the target profile's `auth.json` into `~/.codex/auth.json` with `0600`.
    public static func switchActiveAuth(
        to targetProfileID: String,
        profiles: [CodexAccountProfile],
        desktopCodexHomeURL: URL = CodexAuthReader.defaultHomeURL(),
        profilesRootURL: URL? = nil,
        backupsRootURL: URL? = nil
    ) throws -> CodexSwitchOutcome {
        let fm = FileManager.default
        var updatedProfiles = profiles
        var promotedDefault = false

        guard let targetIndex = updatedProfiles.firstIndex(where: { $0.id == targetProfileID }) else {
            throw QuotaError.noDataAvailable(provider: .codex, detail: "找不到要切换的目标 Codex 账号。")
        }

        let activeAuthURL = desktopCodexHomeURL.appendingPathComponent("auth.json", isDirectory: false)
        let currentDesktopData = try? Data(contentsOf: activeAuthURL)
        let currentDesktopCreds = currentDesktopData.flatMap { try? CodexAuthReader.parseAuthJSON($0) }

        // Step 1: Promote unisolated default desktop profile before mutating `~/.codex/auth.json`.
        if let defaultIdx = updatedProfiles.firstIndex(where: {
            $0.isDefaultDesktop && $0.homePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            let isolatedDir = try CodexProfileManager.prepareIsolatedDirectory(
                for: updatedProfiles[defaultIdx].id,
                customRoot: profilesRootURL
            )
            if let currentDesktopData {
                let savedURL = isolatedDir.appendingPathComponent("auth.json", isDirectory: false)
                try currentDesktopData.write(to: savedURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: savedURL.path)
            }
            updatedProfiles[defaultIdx].homePath = isolatedDir.path
            promotedDefault = true
        }

        // Step 2: Validate target profile's auth.json BEFORE modifying `~/.codex/auth.json`.
        let targetProfile = updatedProfiles[targetIndex]
        let targetAuthURL = targetProfile.resolvedHomeURL.appendingPathComponent("auth.json", isDirectory: false)
        guard fm.fileExists(atPath: targetAuthURL.path) else {
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "「\(targetProfile.name)」尚未登录（缺少 auth.json），请先在设置中完成浏览器登录。"
            )
        }

        let targetAuthData: Data
        do {
            targetAuthData = try Data(contentsOf: targetAuthURL)
        } catch {
            throw QuotaError.notAuthenticated(
                provider: .codex,
                detail: "无法读取「\(targetProfile.name)」的登录凭证：\(error.localizedDescription)"
            )
        }

        let targetCreds = try CodexAuthReader.parseAuthJSON(targetAuthData)

        // Step 3: Sync back the current `~/.codex/auth.json` into its owning isolated profile
        // so any rotated refresh_token produced by Codex.app is preserved before switching away.
        var syncedBackID: String?
        var backupURL: URL?

        if let currentDesktopData, let currentDesktopCreds {
            if credentialsMatch(currentDesktopCreds, targetCreds) {
                // Already active in `~/.codex/auth.json` — still sync freshest token into target profile.
                try currentDesktopData.write(to: targetAuthURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetAuthURL.path)
                syncedBackID = targetProfile.id
                return CodexSwitchOutcome(
                    targetProfileID: targetProfile.id,
                    updatedProfiles: updatedProfiles,
                    promotedDefaultProfile: promotedDefault,
                    syncedBackProfileID: syncedBackID,
                    backupURL: nil
                )
            }

            if let ownerProfile = findMatchingProfile(for: currentDesktopCreds, in: updatedProfiles) {
                let ownerAuthURL = ownerProfile.resolvedHomeURL.appendingPathComponent("auth.json", isDirectory: false)
                try fm.createDirectory(at: ownerProfile.resolvedHomeURL, withIntermediateDirectories: true)
                try currentDesktopData.write(to: ownerAuthURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ownerAuthURL.path)
                syncedBackID = ownerProfile.id
            } else {
                // Unknown account in `~/.codex/auth.json` — save a timestamped safety backup.
                let backupDir = backupsRootURL ?? Self.backupsRootURL
                try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backupDir.path)
                let stamp = Int(Date().timeIntervalSince1970)
                let fileURL = backupDir.appendingPathComponent("auth-\(stamp).json", isDirectory: false)
                try currentDesktopData.write(to: fileURL, options: .atomic)
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                backupURL = fileURL
            }
        }

        // Step 4: Atomically write target account credentials to `~/.codex/auth.json`.
        try fm.createDirectory(at: desktopCodexHomeURL, withIntermediateDirectories: true)
        try targetAuthData.write(to: activeAuthURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: activeAuthURL.path)

        return CodexSwitchOutcome(
            targetProfileID: targetProfile.id,
            updatedProfiles: updatedProfiles,
            promotedDefaultProfile: promotedDefault,
            syncedBackProfileID: syncedBackID,
            backupURL: backupURL
        )
    }

    private static func findMatchingProfile(
        for creds: CodexCredentials,
        in profiles: [CodexAccountProfile]
    ) -> CodexAccountProfile? {
        for profile in profiles {
            let authURL = profile.resolvedHomeURL.appendingPathComponent("auth.json", isDirectory: false)
            guard let data = try? Data(contentsOf: authURL),
                  let candidate = try? CodexAuthReader.parseAuthJSON(data) else {
                continue
            }
            if credentialsMatch(creds, candidate) {
                return profile
            }
        }
        return nil
    }

    private static func credentialsMatch(_ lhs: CodexCredentials, _ rhs: CodexCredentials) -> Bool {
        if let leftEmail = lhs.email?.lowercased(), !leftEmail.isEmpty,
           let rightEmail = rhs.email?.lowercased(), !rightEmail.isEmpty {
            if leftEmail == rightEmail {
                // If both also have accountIDs, ensure they match too (handles multiple workspaces on one email).
                if let leftAcc = lhs.accountID, !leftAcc.isEmpty,
                   let rightAcc = rhs.accountID, !rightAcc.isEmpty {
                    return leftAcc == rightAcc
                }
                return true
            }
            return false
        }

        if let leftAcc = lhs.accountID, !leftAcc.isEmpty,
           let rightAcc = rhs.accountID, !rightAcc.isEmpty {
            return leftAcc == rightAcc
        }

        return lhs.accessToken == rhs.accessToken
    }
}
