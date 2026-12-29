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

    @Test("Formats compact token counts in Chinese (万/亿) and English (K/M/B)")
    func compactTokens() {
        #expect(TimeFormatting.compactTokenCount(850, language: .en) == "850")
        #expect(TimeFormatting.compactTokenCount(15_320, language: .en) == "15.3K")
        #expect(TimeFormatting.compactTokenCount(2_450_000, language: .en) == "2.5M")
        #expect(TimeFormatting.compactTokenCount(1_250_000_000, language: .en) == "1.25B")

        #expect(TimeFormatting.compactTokenCount(850, language: .zhHans) == "850")
        #expect(TimeFormatting.compactTokenCount(15_320, language: .zhHans) == "1.5万")
        #expect(TimeFormatting.compactTokenCount(2_450_000, language: .zhHans) == "245万")
        #expect(TimeFormatting.compactTokenCount(25_700_000, language: .zhHans) == "2570万")
        #expect(TimeFormatting.compactTokenCount(105_600_000, language: .zhHans) == "1.06亿")
        #expect(TimeFormatting.compactTokenCount(1_250_000_000, language: .zhHans) == "12.5亿")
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

    @Test("TimeFormatting.duration formats minutes, hours, and days concisely")
    func durationFormatting() {
        #expect(TimeFormatting.duration(seconds: 0) == "< 1m")
        #expect(TimeFormatting.duration(seconds: 42 * 60) == "42m")
        #expect(TimeFormatting.duration(seconds: 95 * 60) == "1h 35m")
        #expect(TimeFormatting.duration(seconds: 2 * 86_400 + 4 * 3600) == "2d 4h")
    }

    @Test("QuotaHistoryTracker estimates burn rate, detects window resets, and rejects noise")
    func burnRateEstimation() throws {
        let now = Date(timeIntervalSince1970: 1_790_000_000)

        // 1. Consumed 30% over 30 minutes => 60%/h; 30% remaining => ~30m to empty (before 2h reset).
        let fastSamples = [
            QuotaSample(timestamp: now.addingTimeInterval(-1800), remainingPercent: 60),
            QuotaSample(timestamp: now.addingTimeInterval(-900), remainingPercent: 45),
            QuotaSample(timestamp: now, remainingPercent: 30)
        ]
        let fast = try #require(QuotaHistoryTracker.estimateBurnRate(
            samples: fastSamples,
            currentRemaining: 30,
            resetsAt: now.addingTimeInterval(2 * 3600),
            windowSeconds: 18_000,
            now: now
        ))
        #expect(abs(fast.percentPerHour - 60.0) < 0.5)
        #expect(abs(fast.estimatedSecondsToDepletion - 1800) < 30)
        #expect(fast.depletesBeforeReset == true)

        // 2. Gentle pace: 10% over 60 minutes => 10%/h; 80% remaining => 8h to empty (after 2h reset).
        let gentleSamples = [
            QuotaSample(timestamp: now.addingTimeInterval(-3600), remainingPercent: 90),
            QuotaSample(timestamp: now, remainingPercent: 80)
        ]
        let gentle = try #require(QuotaHistoryTracker.estimateBurnRate(
            samples: gentleSamples,
            currentRemaining: 80,
            resetsAt: now.addingTimeInterval(2 * 3600),
            windowSeconds: 18_000,
            now: now
        ))
        #expect(abs(gentle.percentPerHour - 10.0) < 0.5)
        #expect(gentle.depletesBeforeReset == false)

        // 3. Window reset jump (+80%) inside lookback: only post-reset drop (100% -> 85% over 30m => 30%/h) counts.
        let resetSamples = [
            QuotaSample(timestamp: now.addingTimeInterval(-3600), remainingPercent: 20),
            QuotaSample(timestamp: now.addingTimeInterval(-1800), remainingPercent: 100),
            QuotaSample(timestamp: now, remainingPercent: 85)
        ]
        let postReset = try #require(QuotaHistoryTracker.estimateBurnRate(
            samples: resetSamples,
            currentRemaining: 85,
            resetsAt: now.addingTimeInterval(4 * 3600),
            windowSeconds: 18_000,
            now: now
        ))
        #expect(abs(postReset.percentPerHour - 30.0) < 0.5)

        // 4. Too short (< 3m) or tiny drop (< 2%) or depleted (0%) returns nil.
        let noisy = [
            QuotaSample(timestamp: now.addingTimeInterval(-60), remainingPercent: 50),
            QuotaSample(timestamp: now, remainingPercent: 45)
        ]
        #expect(QuotaHistoryTracker.estimateBurnRate(samples: noisy, currentRemaining: 45, resetsAt: nil, now: now) == nil)
        #expect(QuotaHistoryTracker.estimateBurnRate(samples: fastSamples, currentRemaining: 0, resetsAt: nil, now: now) == nil)
    }

    @Test("QuotaHistoryTracker persists live snapshots and ignores demo snapshots")
    func historyPersistence() throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("quotabar-history-test-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let now = Date(timeIntervalSince1970: 1_790_010_000)
        let tracker = QuotaHistoryTracker(storageURL: tempURL)

        let demoSnap = QuotaSnapshot(
            provider: .codex,
            source: .demo,
            windows: [QuotaWindow(id: "codex-primary", title: "5h", usedPercent: 20)],
            fetchedAt: now
        )
        tracker.record(snapshot: demoSnap, accountKey: "codex:default")
        #expect(tracker.samples(accountKey: "codex:default", windowID: "codex-primary").isEmpty)

        let live1 = QuotaSnapshot(
            provider: .codex,
            source: .desktopApp,
            windows: [QuotaWindow(id: "codex-primary", title: "5h", usedPercent: 20)],
            fetchedAt: now.addingTimeInterval(-600)
        )
        let live2 = QuotaSnapshot(
            provider: .codex,
            source: .desktopApp,
            windows: [QuotaWindow(id: "codex-primary", title: "5h", usedPercent: 35)],
            fetchedAt: now
        )
        tracker.record(snapshot: live1, accountKey: "codex:default")
        tracker.record(snapshot: live2, accountKey: "codex:default")

        // Reload from disk to verify JSON persistence round-trip.
        let reloaded = QuotaHistoryTracker(storageURL: tempURL)
        let points = reloaded.samples(accountKey: "codex:default", windowID: "codex-primary")
        #expect(points.count == 2)
        #expect(points[0].remainingPercent == 80)
        #expect(points[1].remainingPercent == 65)
    }
}
