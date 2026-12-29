import Foundation

public enum TimeFormatting {
    /// Formats a positive duration in seconds concisely (e.g., "42m", "1h 35m", "2d 4h", "< 1m").
    public static func duration(
        seconds: TimeInterval,
        language: ResolvedLanguage? = nil
    ) -> String {
        if seconds <= 0 {
            return L10n.text("< 1m", en: "< 1m", language: language)
        }
        let totalMinutes = Int(ceil(seconds / 60))
        if totalMinutes < 1 {
            return "< 1m"
        }
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// Formats remaining time until a reset timestamp (e.g., "2h 14m", "3d 5h", "< 1m").
    public static func countdown(
        until target: Date,
        from now: Date = Date(),
        language: ResolvedLanguage? = nil
    ) -> String {
        let interval = target.timeIntervalSince(now)
        if interval <= 0 {
            return L10n.text("即将重置", en: "Resetting", language: language)
        }
        return duration(seconds: interval, language: language)
    }

    /// Formats a reset clock/date time concisely (e.g., "16:30" if today, "明天 09:00" / "Tomorrow 09:00", or "12/31 14:00").
    public static func resetClockString(
        for target: Date,
        now: Date = Date(),
        calendar: Calendar = .current,
        language: ResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? L10n.current
        let timeFormatter = DateFormatter()
        timeFormatter.calendar = calendar
        timeFormatter.locale = Locale(identifier: lang == .zhHans ? "zh_CN" : "en_US_POSIX")

        if calendar.isDate(target, inSameDayAs: now) {
            timeFormatter.dateFormat = "HH:mm"
            return timeFormatter.string(from: target)
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(target, inSameDayAs: tomorrow) {
            timeFormatter.dateFormat = "HH:mm"
            let prefix = lang == .zhHans ? "明天" : "Tomorrow"
            return "\(prefix) \(timeFormatter.string(from: target))"
        }
        timeFormatter.dateFormat = "MM/dd HH:mm"
        return timeFormatter.string(from: target)
    }

    /// Human-readable relative freshness (e.g. "刚刚" / "Just now", "2 分钟前" / "2m ago").
    public static func relativeUpdatedString(
        for date: Date,
        now: Date = Date(),
        language: ResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? L10n.current
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 45 {
            return lang == .zhHans ? "刚刚" : "Just now"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return lang == .zhHans ? "\(minutes) 分钟前" : "\(minutes)m ago"
        }
        let hours = minutes / 60
        if hours < 24 {
            return lang == .zhHans ? "\(hours) 小时前" : "\(hours)h ago"
        }
        let days = hours / 24
        return lang == .zhHans ? "\(days) 天前" : "\(days)d ago"
    }

    /// Converts a rate-limit window duration in seconds to a concise localized label.
    public static func windowLabel(
        seconds: TimeInterval?,
        fallback: String,
        language: ResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? L10n.current
        guard let seconds, seconds > 0 else { return fallback }
        let hours = Int((seconds / 3600).rounded())
        if hours >= 24 && hours % 24 == 0 {
            let days = hours / 24
            return lang == .zhHans ? "\(days)d 周期" : "\(days)d Limit"
        }
        if hours >= 1 {
            return lang == .zhHans ? "\(hours)h 窗口" : "\(hours)h Window"
        }
        let minutes = max(1, Int((seconds / 60).rounded()))
        return lang == .zhHans ? "\(minutes)m 窗口" : "\(minutes)m Window"
    }

    /// Parses ISO-8601 dates with or without fractional seconds.
    public static func parseISO8601(_ string: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: string) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: string)
    }

    /// Formats compact token counts (Chinese: 万 / 亿; English: K / M / B).
    public static func compactTokenCount(
        _ count: Int,
        language: ResolvedLanguage? = nil
    ) -> String {
        let lang = language ?? L10n.current
        if lang == .zhHans {
            if count >= 1_000_000_000 {
                let text = trimTrailingZeros(String(format: "%.1f", Double(count) / 100_000_000))
                return "\(text)亿"
            }
            if count >= 100_000_000 {
                let text = trimTrailingZeros(String(format: "%.2f", Double(count) / 100_000_000))
                return "\(text)亿"
            }
            if count >= 10_000_000 {
                return "\(Int((Double(count) / 10_000).rounded()))万"
            }
            if count >= 10_000 {
                let text = trimTrailingZeros(String(format: "%.1f", Double(count) / 10_000))
                return "\(text)万"
            }
            return "\(count)"
        }

        if count >= 1_000_000_000 {
            return String(format: "%.2fB", Double(count) / 1_000_000_000)
        }
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }

    private static func trimTrailingZeros(_ value: String) -> String {
        guard value.contains(".") else { return value }
        var result = value
        while result.last == "0" {
            result.removeLast()
        }
        if result.last == "." {
            result.removeLast()
        }
        return result
    }
}
