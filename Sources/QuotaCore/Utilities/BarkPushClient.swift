import Foundation

public enum BarkNotificationLevel: String, Sendable, Equatable {
    case active
    case timeSensitive
    case passive
}

public struct BarkEndpoint: Sendable, Equatable {
    public let pushURL: URL
    public let deviceKey: String

    public init(pushURL: URL, deviceKey: String) {
        self.pushURL = pushURL
        self.deviceKey = deviceKey
    }
}

public enum BarkPushError: Error, LocalizedError, Sendable, Equatable {
    case invalidEndpoint(String)
    case serverRejected(statusCode: Int, message: String)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let detail):
            return detail
        case .serverRejected(let code, let message):
            return "Bark 推送被拒绝（HTTP \(code)）：\(message)"
        case .networkFailure(let detail):
            return "Bark 网络请求失败：\(detail)"
        }
    }
}

/// Sends real-time iPhone push notifications via Bark's official JSON POST `/push` API.
public final class BarkPushClient: Sendable {
    private let httpClient: HTTPClient

    public init(httpClient: HTTPClient = URLSessionHTTPClient(timeoutInterval: 12)) {
        self.httpClient = httpClient
    }

    /// Accepts:
    /// - `https://api.day.app/<deviceKey>` or `https://api.day.app/<deviceKey>/`
    /// - `https://api.day.app/<deviceKey>/示例推送内容` (copied directly from Bark app!)
    /// - Self-hosted `https://bark.example.com/<deviceKey>/`
    /// - Bare `<deviceKey>` (defaults to `https://api.day.app`)
    public static func parseEndpoint(from rawInput: String) throws -> BarkEndpoint {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BarkPushError.invalidEndpoint("请先填写 Bark 推送地址或 Device Key。")
        }

        // Bare device key without scheme/host -> default to official api.day.app.
        if !trimmed.contains("://") && !trimmed.contains("/") && !trimmed.contains(".") {
            let pushURL = URL(string: "https://api.day.app/push")!
            return BarkEndpoint(pushURL: pushURL, deviceKey: trimmed)
        }

        let normalizedString = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let url = URL(string: normalizedString),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host, !host.isEmpty else {
            throw BarkPushError.invalidEndpoint("Bark 地址格式不正确，示例：https://api.day.app/你的DeviceKey/")
        }

        let pathSegments = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard let deviceKey = pathSegments.first, !deviceKey.isEmpty, deviceKey.lowercased() != "push" else {
            throw BarkPushError.invalidEndpoint("Bark 地址中缺少 Device Key，请直接从 Bark App 复制带 Key 的链接。")
        }

        var baseComponents = URLComponents()
        baseComponents.scheme = scheme
        baseComponents.host = host
        baseComponents.port = url.port
        baseComponents.path = "/push"

        guard let pushURL = baseComponents.url else {
            throw BarkPushError.invalidEndpoint("无法构造 Bark 推送接口地址。")
        }

        return BarkEndpoint(pushURL: pushURL, deviceKey: deviceKey)
    }

    public func send(
        rawEndpoint: String,
        title: String,
        body: String,
        group: String = "QuotaBar",
        level: BarkNotificationLevel = .active,
        sound: String? = nil
    ) async throws {
        let endpoint = try Self.parseEndpoint(from: rawEndpoint)

        var payload: [String: Any] = [
            "device_key": endpoint.deviceKey,
            "title": title,
            "body": body,
            "group": group,
            "level": level.rawValue,
            "isArchive": 1
        ]
        if let sound = sound?.trimmingCharacters(in: .whitespacesAndNewlines), !sound.isEmpty {
            payload["sound"] = sound
        }

        var request = URLRequest(url: endpoint.pushURL)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let response: HTTPResponse
        do {
            response = try await httpClient.send(request)
        } catch {
            throw BarkPushError.networkFailure(error.localizedDescription)
        }

        guard (200...299).contains(response.statusCode) else {
            let snippet = String(data: response.data.prefix(200), encoding: .utf8) ?? "未知错误"
            throw BarkPushError.serverRejected(statusCode: response.statusCode, message: snippet)
        }

        // Bark API can return HTTP 200 with {"code": 400, "message": "..."} on invalid device_key.
        if let json = try? JSONSerialization.jsonObject(with: response.data) as? [String: Any],
           let code = json["code"] as? Int,
           code != 200 {
            let message = (json["message"] as? String) ?? "返回错误码 \(code)"
            throw BarkPushError.serverRejected(statusCode: code, message: message)
        }
    }

    /// Formats a compact, readable multi-account quota summary for manual push to iPhone.
    public static func formatSummaryBody(
        entries: [(name: String, snapshot: QuotaSnapshot)],
        now: Date = Date()
    ) -> String {
        guard !entries.isEmpty else {
            return "当前暂无已加载的账号额度数据。"
        }

        var lines: [String] = []
        for entry in entries {
            let parts: [String] = entry.snapshot.windows.map { w in
                let pct = Int(w.remainingPercent.rounded())
                if let resetsAt = w.resetsAt, w.remainingPercent < 99.5 {
                    return "\(w.title) \(pct)%（\(TimeFormatting.countdown(until: resetsAt, from: now))后重置）"
                }
                return "\(w.title) \(pct)%"
            }
            lines.append("• \(entry.name)：\(parts.joined(separator: " ｜ "))")
        }
        return lines.joined(separator: "\n")
    }
}
