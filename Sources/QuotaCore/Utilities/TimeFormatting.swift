import Foundation

public enum TimeFormatting {
    /// Formats remaining time until a reset timestamp (e.g., "2h 14m", "3d 5h", "< 1m").
    public static func countdown(until target: Date, from now: Date = Date()) -> String {
        let interval = target.timeIntervalSince(now)
        if interval <= 0 {
            return "即将重置"
        }
        let totalMinutes = Int(ceil(interval / 60))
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

    /// Formats a reset clock/date time concisely (e.g., "16:30" if today, "明天 09:00", or "12/31 14:00").
    public static func resetClockString(for target: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.calendar = calendar
        timeFormatter.locale = Locale(identifier: "zh_CN")

        if calendar.isDate(target, inSameDayAs: now) {
            timeFormatter.dateFormat = "HH:mm"
            return timeFormatter.string(from: target)
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(target, inSameDayAs: tomorrow) {
            timeFormatter.dateFormat = "HH:mm"
            return "明天 \(timeFormatter.string(from: target))"
        }
        timeFormatter.dateFormat = "MM/dd HH:mm"
        return timeFormatter.string(from: target)
    }

    /// Human-readable relative freshness (e.g. "刚刚", "2 分钟前").
    public static func relativeUpdatedString(for date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 45 {
            return "刚刚"
        }
        let minutes = Int(elapsed / 60)
        if minutes < 60 {
            return "\(minutes) 分钟前"
        }
        let hours = minutes / 60
        if hours < 24 {
            return "\(hours) 小时前"
        }
        let days = hours / 24
        return "\(days) 天前"
    }

    /// Converts a rate-limit window duration in seconds to a concise Chinese label.
    public static func windowLabel(seconds: TimeInterval?, fallback: String) -> String {
        guard let seconds, seconds > 0 else { return fallback }
        let hours = Int((seconds / 3600).rounded())
        if hours >= 24 && hours % 24 == 0 {
            return "\(hours / 24)d 周期"
        }
        if hours >= 1 {
            return "\(hours)h 窗口"
        }
        let minutes = max(1, Int((seconds / 60).rounded()))
        return "\(minutes)m 窗口"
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

    /// Formats compact token counts (e.g., "15.3K", "1.2M").
    public static func compactTokenCount(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000)
        }
        if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000)
        }
        return "\(count)"
    }
}
