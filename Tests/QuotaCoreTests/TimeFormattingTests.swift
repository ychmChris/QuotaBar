import Foundation
import Testing
@testable import QuotaCore

@Suite("TimeFormatting Tests")
struct TimeFormattingTests {
    @Test("Formats countdown across days, hours, minutes, and past dates")
    func countdownFormatting() {
        let base = Date(timeIntervalSince1970: 1_784_500_000)

        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(-10), from: base) == "即将重置")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(2 * 3600 + 14 * 60), from: base) == "2h 14m")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(3 * 86_400 + 5 * 3600), from: base) == "3d 5h")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(15 * 60), from: base) == "15m")
    }

    @Test("Formats window labels from seconds")
    func windowLabels() {
        #expect(TimeFormatting.windowLabel(seconds: 18_000, fallback: "5h") == "5h 窗口")
        #expect(TimeFormatting.windowLabel(seconds: 604_800, fallback: "7d") == "7d 周期")
        #expect(TimeFormatting.windowLabel(seconds: nil, fallback: "默认") == "默认")
    }

    @Test("Parses ISO-8601 strings with and without fractional seconds")
    func iso8601Parsing() {
        #expect(TimeFormatting.parseISO8601("2026-12-28T16:30:00Z") != nil)
        #expect(TimeFormatting.parseISO8601("2026-12-28T16:30:00.123456Z") != nil)
    }

    @Test("Formats compact token counts")
    func compactTokens() {
        #expect(TimeFormatting.compactTokenCount(850) == "850")
        #expect(TimeFormatting.compactTokenCount(15_320) == "15.3K")
        #expect(TimeFormatting.compactTokenCount(2_450_000) == "2.5M")
    }

    @Test("Masks account email preserving first character and @domain")
    func emailPrivacyMasking() {
        #expect(EmailPrivacyFormatter.format("alice.dev@gmail.com", mode: .masked) == "a***@gmail.com")
        #expect(EmailPrivacyFormatter.format("987654321@qq.com", mode: .masked) == "9***@qq.com")
        #expect(EmailPrivacyFormatter.format("x@icloud.com", mode: .masked) == "x***@icloud.com")
        #expect(EmailPrivacyFormatter.format("alice.dev@gmail.com", mode: .full) == "alice.dev@gmail.com")
        #expect(EmailPrivacyFormatter.format("alice.dev@gmail.com", mode: .hidden) == nil)
        #expect(EmailPrivacyFormatter.format("   ", mode: .masked) == nil)
    }
}
