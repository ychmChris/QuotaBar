import Foundation

/// A single timestamped remaining-quota percentage sample for trend sparklines and burn-rate estimation.
public struct QuotaSample: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let remainingPercent: Double

    public init(timestamp: Date, remainingPercent: Double) {
        self.timestamp = timestamp
        self.remainingPercent = max(0, min(100, remainingPercent))
    }
}

/// Projected consumption pace and exhaustion estimate derived from recent quota samples.
public struct BurnRateEstimate: Sendable, Equatable {
    /// Average percentage points consumed per hour (always > 0).
    public let percentPerHour: Double
    /// Estimated seconds from `now` until remaining quota reaches 0%.
    public let estimatedSecondsToDepletion: TimeInterval
    /// True when projected exhaustion arrives earlier than the known window reset time.
    public let depletesBeforeReset: Bool

    public init(
        percentPerHour: Double,
        estimatedSecondsToDepletion: TimeInterval,
        depletesBeforeReset: Bool
    ) {
        self.percentPerHour = percentPerHour
        self.estimatedSecondsToDepletion = estimatedSecondsToDepletion
        self.depletesBeforeReset = depletesBeforeReset
    }
}

/// Persists compact per-account/per-window quota history locally (`~/.quotabar/quota-history.json`)
/// and computes smooth trend series + reset-aware consumption burn-rate estimates.
public final class QuotaHistoryTracker: @unchecked Sendable {
    public static var defaultStorageURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".quotabar", isDirectory: true)
            .appendingPathComponent("quota-history.json", isDirectory: false)
    }

    private let storageURL: URL
    private let maxAgeSeconds: TimeInterval
    private let maxSamplesPerSeries: Int
    private let lock = NSLock()
    private var seriesByKey: [String: [QuotaSample]]

    public init(
        storageURL: URL = QuotaHistoryTracker.defaultStorageURL,
        maxAgeSeconds: TimeInterval = 48 * 3600,
        maxSamplesPerSeries: Int = 160
    ) {
        self.storageURL = storageURL
        self.maxAgeSeconds = maxAgeSeconds
        self.maxSamplesPerSeries = maxSamplesPerSeries
        self.seriesByKey = Self.loadFromDisk(at: storageURL)
    }

    public static func seriesKey(accountKey: String, windowID: String) -> String {
        "\(accountKey)::\(windowID)"
    }

    /// Records all windows from a live quota snapshot (demo snapshots are ignored).
    public func record(snapshot: QuotaSnapshot, accountKey: String) {
        guard snapshot.source != .demo else { return }

        lock.lock()
        var didMutate = false
        let cutoff = snapshot.fetchedAt.addingTimeInterval(-maxAgeSeconds)

        for window in snapshot.windows {
            let key = Self.seriesKey(accountKey: accountKey, windowID: window.id)
            var samples = (seriesByKey[key] ?? []).filter { $0.timestamp >= cutoff }
            let newSample = QuotaSample(timestamp: snapshot.fetchedAt, remainingPercent: window.remainingPercent)

            if let last = samples.last {
                let dt = newSample.timestamp.timeIntervalSince(last.timestamp)
                let delta = abs(newSample.remainingPercent - last.remainingPercent)
                if dt < 0 {
                    continue
                }
                // Collapse rapid duplicate samples unless percentage actually moved.
                if dt < 60 && delta < 0.5 {
                    samples[samples.count - 1] = newSample
                } else {
                    samples.append(newSample)
                }
            } else {
                samples.append(newSample)
            }

            if samples.count > maxSamplesPerSeries {
                samples = Array(samples.suffix(maxSamplesPerSeries))
            }
            seriesByKey[key] = samples
            didMutate = true
        }

        let snapshotToSave = didMutate ? seriesByKey : nil
        lock.unlock()

        if let snapshotToSave {
            saveToDisk(snapshotToSave)
        }
    }

    /// Returns recent chronological samples for sparkline rendering.
    public func samples(
        accountKey: String,
        windowID: String,
        lookbackSeconds: TimeInterval? = nil,
        now: Date = Date()
    ) -> [QuotaSample] {
        let key = Self.seriesKey(accountKey: accountKey, windowID: windowID)
        lock.lock()
        let raw = seriesByKey[key] ?? []
        lock.unlock()

        guard let lookbackSeconds else { return raw }
        let cutoff = now.addingTimeInterval(-lookbackSeconds)
        return raw.filter { $0.timestamp >= cutoff }
    }

    /// Computes a reset-aware burn rate and exhaustion ETA for the specified window.
    public func estimateBurnRate(
        accountKey: String,
        window: QuotaWindow,
        now: Date = Date()
    ) -> BurnRateEstimate? {
        let raw = samples(accountKey: accountKey, windowID: window.id)
        return Self.estimateBurnRate(
            samples: raw,
            currentRemaining: window.remainingPercent,
            resetsAt: window.resetsAt,
            windowSeconds: window.windowSeconds,
            now: now
        )
    }

    /// Pure, deterministic burn-rate & exhaustion ETA estimator.
    ///
    /// - Detects window resets (upward jumps ≥ 12%) and ignores pre-reset samples.
    /// - Uses active consumption within a recent lookback window (90m for short windows, 6h for weekly windows).
    /// - Requires at least 3 minutes of span and ≥ 2% net consumption so minor noise never causes false alerts.
    public static func estimateBurnRate(
        samples: [QuotaSample],
        currentRemaining: Double,
        resetsAt: Date?,
        windowSeconds: TimeInterval? = nil,
        now: Date = Date()
    ) -> BurnRateEstimate? {
        guard currentRemaining > 0.5 else { return nil }

        let isLongWindow = (windowSeconds ?? 0) > 86_400
        let lookback: TimeInterval = isLongWindow ? (6 * 3600) : (90 * 60)
        let cutoff = now.addingTimeInterval(-lookback)

        var recent = samples
            .filter { $0.timestamp >= cutoff && $0.timestamp <= now.addingTimeInterval(60) }
            .sorted { $0.timestamp < $1.timestamp }

        // Ensure current observation is represented at the tail.
        if let last = recent.last {
            if now.timeIntervalSince(last.timestamp) >= 10 || abs(last.remainingPercent - currentRemaining) >= 0.5 {
                recent.append(QuotaSample(timestamp: now, remainingPercent: currentRemaining))
            }
        } else {
            return nil
        }

        guard recent.count >= 2 else { return nil }

        // Walk backward to stop right after the most recent quota window reset (sharp upward jump).
        var segmentStartIndex = 0
        for idx in stride(from: recent.count - 1, through: 1, by: -1) {
            let jump = recent[idx].remainingPercent - recent[idx - 1].remainingPercent
            if jump >= 12.0 {
                segmentStartIndex = idx
                break
            }
        }

        let segment = Array(recent[segmentStartIndex...])
        guard let first = segment.first, let last = segment.last, segment.count >= 2 else {
            return nil
        }

        // Start from the earliest point in this post-reset segment where usage began dropping.
        var baseline = first
        for candidate in segment.dropLast() {
            if candidate.remainingPercent > baseline.remainingPercent {
                baseline = candidate
            }
        }

        let elapsed = last.timestamp.timeIntervalSince(baseline.timestamp)
        let consumed = baseline.remainingPercent - last.remainingPercent

        // Require at least 3 minutes and ≥ 2% real consumption to avoid noisy spikes.
        guard elapsed >= 180, consumed >= 2.0 else { return nil }

        let percentPerHour = consumed / (elapsed / 3600.0)
        guard percentPerHour >= 1.0 else { return nil }

        let secondsToEmpty = (currentRemaining / percentPerHour) * 3600.0
        guard secondsToEmpty.isFinite, secondsToEmpty > 0 else { return nil }

        let depletesBeforeReset: Bool
        if let resetsAt {
            let secondsUntilReset = resetsAt.timeIntervalSince(now)
            depletesBeforeReset = secondsUntilReset > 60 && secondsToEmpty < (secondsUntilReset - 60)
        } else {
            depletesBeforeReset = false
        }

        return BurnRateEstimate(
            percentPerHour: percentPerHour,
            estimatedSecondsToDepletion: secondsToEmpty,
            depletesBeforeReset: depletesBeforeReset
        )
    }

    // MARK: - Persistence

    private static func loadFromDisk(at url: URL) -> [String: [QuotaSample]] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([String: [QuotaSample]].self, from: data)) ?? [:]
    }

    private func saveToDisk(_ map: [String: [QuotaSample]]) {
        let dir = storageURL.deletingLastPathComponent()
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(map) else { return }
        try? data.write(to: storageURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storageURL.path)
    }
}
