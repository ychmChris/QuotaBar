import Foundation
import UserNotifications
import QuotaCore

@MainActor
final class NotificationManager {
    private var lastHealthByWindow: [String: QuotaHealth] = [:]
    private var lastRemainingByWindow: [String: Double] = [:]
    private var didRequestPermission = false
    private let barkClient: BarkPushClient

    init(barkClient: BarkPushClient = BarkPushClient()) {
        self.barkClient = barkClient
    }

    var isSupported: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func requestAuthorizationIfNeeded() {
        guard isSupported, !didRequestPermission else { return }
        didRequestPermission = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func evaluate(
        snapshot: QuotaSnapshot,
        accountKey: String,
        displayTitle: String,
        alternativeAccountHint: String? = nil,
        settings: AppSettings
    ) {
        guard snapshot.source != .demo else { return }

        let canSendLocal = isSupported && settings.notificationsEnabled
        let canSendBark = settings.isBarkReady
        guard canSendLocal || canSendBark else { return }

        if canSendLocal {
            requestAuthorizationIfNeeded()
        }

        for window in snapshot.windows {
            let key = "\(accountKey)::\(window.id)"
            let currentHealth = QuotaHealth.evaluate(
                remainingPercent: window.remainingPercent,
                warningThreshold: settings.warningThresholdPercent,
                criticalThreshold: settings.criticalThresholdPercent
            )

            let previousHealth = lastHealthByWindow[key]
            let previousRemaining = lastRemainingByWindow[key]

            defer {
                lastHealthByWindow[key] = currentHealth
                lastRemainingByWindow[key] = window.remainingPercent
            }

            // Detect quota reset recovery (dropped below 50% previously and now recovered >= 90%).
            if settings.notifyOnReset,
               let prev = previousRemaining,
               prev < 50,
               window.remainingPercent >= 90 {
                let title = "\(displayTitle) 额度已重置"
                let body = "\(window.title) 当前剩余 \(Int(window.remainingPercent.rounded()))%，可以继续使用。"
                deliver(
                    identifier: "reset-\(key)",
                    title: title,
                    body: body,
                    isUrgent: false,
                    canSendLocal: canSendLocal,
                    canSendBark: canSendBark,
                    settings: settings
                )
                continue
            }

            // Alert only when severity worsens to avoid notification spam.
            if shouldAlert(from: previousHealth, to: currentHealth) {
                let resetNote: String
                if let resetsAt = window.resetsAt {
                    resetNote = "，预计 \(TimeFormatting.countdown(until: resetsAt)) 后重置（\(TimeFormatting.resetClockString(for: resetsAt))）"
                } else {
                    resetNote = ""
                }

                let severityLabel: String
                let isUrgent: Bool
                switch currentHealth {
                case .depleted:
                    severityLabel = "已耗尽"
                    isUrgent = true
                case .critical:
                    severityLabel = "严重不足"
                    isUrgent = true
                case .warning:
                    severityLabel = "偏低"
                    isUrgent = false
                case .healthy:
                    continue
                }

                var body = "\(window.title) 剩余 \(Int(window.remainingPercent.rounded()))%\(resetNote)。"
                if isUrgent, let hint = alternativeAccountHint, !hint.isEmpty {
                    body += "\n\(hint)"
                }

                deliver(
                    identifier: "threshold-\(key)-\(currentHealth.rawValue)",
                    title: "\(displayTitle) 额度\(severityLabel)",
                    body: body,
                    isUrgent: isUrgent,
                    canSendLocal: canSendLocal,
                    canSendBark: canSendBark,
                    settings: settings
                )
            }
        }
    }

    func sendTestNotification() {
        guard isSupported else { return }
        requestAuthorizationIfNeeded()
        postLocalNotification(
            identifier: "test-\(UUID().uuidString)",
            title: "QuotaBar 本地通知测试",
            body: "当 Codex 额度低于设定阈值或重置恢复时，你会在这里收到提醒。"
        )
    }

    func sendBarkTest(settings: AppSettings) async throws {
        try await barkClient.send(
            rawEndpoint: settings.barkURL,
            title: "QuotaBar 手机推送已连通",
            body: "当你的 Codex 账号额度低于阈值、耗尽或重置恢复时，iPhone 会第一时间收到推送提醒。",
            level: .active,
            sound: settings.barkSound.isEmpty ? nil : settings.barkSound
        )
    }

    func sendBarkSummary(
        entries: [(name: String, snapshot: QuotaSnapshot)],
        settings: AppSettings
    ) async throws {
        let body = BarkPushClient.formatSummaryBody(entries: entries)
        try await barkClient.send(
            rawEndpoint: settings.barkURL,
            title: "QuotaBar 实时额度摘要",
            body: body,
            level: .active,
            sound: settings.barkSound.isEmpty ? nil : settings.barkSound
        )
    }

    // MARK: - Delivery

    private func deliver(
        identifier: String,
        title: String,
        body: String,
        isUrgent: Bool,
        canSendLocal: Bool,
        canSendBark: Bool,
        settings: AppSettings
    ) {
        if canSendLocal {
            postLocalNotification(identifier: identifier, title: title, body: body)
        }
        if canSendBark {
            let rawURL = settings.barkURL
            let level: BarkNotificationLevel = (isUrgent && settings.barkTimeSensitiveForCritical) ? .timeSensitive : .active
            let sound = settings.barkSound.isEmpty ? nil : settings.barkSound
            let client = barkClient
            Task {
                try? await client.send(
                    rawEndpoint: rawURL,
                    title: title,
                    body: body,
                    level: level,
                    sound: sound
                )
            }
        }
    }

    private func shouldAlert(from previous: QuotaHealth?, to current: QuotaHealth) -> Bool {
        func rank(_ health: QuotaHealth) -> Int {
            switch health {
            case .healthy: 0
            case .warning: 1
            case .critical: 2
            case .depleted: 3
            }
        }
        guard rank(current) > 0 else { return false }
        guard let previous else {
            // On initial fetch after launch, only alert if already critical or depleted.
            return rank(current) >= 2
        }
        return rank(current) > rank(previous)
    }

    private func postLocalNotification(identifier: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}
