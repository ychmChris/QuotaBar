import Foundation
import os

/// Supported UI language preference.
public enum AppLanguage: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case english = "en"

    public var id: String { rawValue }

    public var resolved: ResolvedLanguage {
        switch self {
        case .zhHans:
            return .zhHans
        case .english:
            return .en
        case .system:
            let preferred = Locale.preferredLanguages.first?.lowercased() ?? "en"
            return preferred.hasPrefix("zh") ? .zhHans : .en
        }
    }

    public func displayName(in lang: ResolvedLanguage) -> String {
        switch self {
        case .system:
            return lang == .zhHans ? "跟随系统" : "System Default"
        case .zhHans:
            return "简体中文"
        case .english:
            return "English"
        }
    }
}

public enum ResolvedLanguage: String, Sendable, Equatable {
    case zhHans = "zh-Hans"
    case en = "en"
}

/// Thread-safe runtime localization helper supporting instant language switching across SwiftPM & macOS.
public enum L10n {
    private static let lock = OSAllocatedUnfairLock(initialState: AppLanguage.system)

    public static var preferred: AppLanguage {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    public static var current: ResolvedLanguage {
        preferred.resolved
    }

    public static func text(_ zh: String, en: String, language: ResolvedLanguage? = nil) -> String {
        let resolved = language ?? current
        return resolved == .zhHans ? zh : en
    }
}
