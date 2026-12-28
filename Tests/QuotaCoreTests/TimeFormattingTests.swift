import Foundation
import Testing
@testable import QuotaCore

@Suite("TimeFormatting, Localization & UpdateChecker Tests")
struct TimeFormattingTests {
    @Test("Formats countdown across days, hours, minutes, and past dates in zh-Hans and en")
    func countdownFormatting() {
        let base = Date(timeIntervalSince1970: 1_784_500_000)

        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(-10), from: base, language: .zhHans) == "即将重置")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(-10), from: base, language: .en) == "Resetting")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(2 * 3600 + 14 * 60), from: base) == "2h 14m")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(3 * 86_400 + 5 * 3600), from: base) == "3d 5h")
        #expect(TimeFormatting.countdown(until: base.addingTimeInterval(15 * 60), from: base) == "15m")
    }

    @Test("Formats window labels from seconds in zh-Hans and en")
    func windowLabels() {
        #expect(TimeFormatting.windowLabel(seconds: 18_000, fallback: "5h", language: .zhHans) == "5h 窗口")
        #expect(TimeFormatting.windowLabel(seconds: 18_000, fallback: "5h", language: .en) == "5h Window")
        #expect(TimeFormatting.windowLabel(seconds: 604_800, fallback: "7d", language: .zhHans) == "7d 周期")
        #expect(TimeFormatting.windowLabel(seconds: 604_800, fallback: "7d", language: .en) == "7d Limit")
        #expect(TimeFormatting.windowLabel(seconds: nil, fallback: "Default") == "Default")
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

    @Test("SemVer parses and compares version tags cleanly")
    func semVerParsingAndComparison() throws {
        let v010 = try #require(SemVer(parsing: "v0.1.0"))
        let v020 = try #require(SemVer(parsing: "0.2.0"))
        let v021Beta = try #require(SemVer(parsing: "v0.2.1-beta.1"))
        let v10 = try #require(SemVer(parsing: "v1.0"))

        #expect(v010 < v020)
        #expect(v020 < v021Beta)
        #expect(v021Beta < v10)
        #expect(v10.description == "1.0.0")
    }

    @Test("UpdateChecker detects newer GitHub Release, up-to-date state, and 404 empty releases")
    func updateCheckerStates() async throws {
        final class StaticHTTP: HTTPClient, @unchecked Sendable {
            let response: HTTPResponse
            init(_ response: HTTPResponse) { self.response = response }
            func send(_ request: URLRequest) async throws -> HTTPResponse { response }
        }

        let releaseJSON = """
        {
          "tag_name": "v0.3.0",
          "html_url": "https://github.com/ychmChris/QuotaBar/releases/tag/v0.3.0",
          "body": "Universal binary & bilingual UI",
          "published_at": "2026-12-28T12:00:00Z"
        }
        """

        let newerChecker = UpdateChecker(httpClient: StaticHTTP(HTTPResponse(data: Data(releaseJSON.utf8), statusCode: 200)))
        let updateResult = try await newerChecker.checkForUpdate(currentVersionString: "0.2.0")
        if case .updateAvailable(let info) = updateResult {
            #expect(info.tagName == "v0.3.0")
            #expect(info.version == SemVer(major: 0, minor: 3, patch: 0))
            #expect(info.htmlURL.absoluteString == "https://github.com/ychmChris/QuotaBar/releases/tag/v0.3.0")
        } else {
            Issue.record("Expected updateAvailable, got \(updateResult)")
        }

        let upToDateResult = try await newerChecker.checkForUpdate(currentVersionString: "0.3.0")
        #expect(upToDateResult == .upToDate(current: SemVer(major: 0, minor: 3, patch: 0)))

        let emptyChecker = UpdateChecker(httpClient: StaticHTTP(HTTPResponse(data: Data(), statusCode: 404)))
        let emptyResult = try await emptyChecker.checkForUpdate(currentVersionString: "0.2.0")
        #expect(emptyResult == .noReleasesPublished)
    }
}
