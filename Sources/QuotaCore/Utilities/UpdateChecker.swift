import Foundation

/// Lightweight Semantic Version representation (`major.minor.patch`).
public struct SemVer: Comparable, Sendable, Equatable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("v") || trimmed.hasPrefix("V")
            ? String(trimmed.dropFirst())
            : trimmed
        // Drop optional pre-release or build metadata suffixes (e.g. "-beta.1").
        let core = stripped.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? stripped
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        self.major = parts[0]
        self.minor = parts.count > 1 ? parts[1] : 0
        self.patch = parts.count > 2 ? parts[2] : 0
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemVer, rhs: SemVer) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Sendable, Equatable {
    public let version: SemVer
    public let tagName: String
    public let htmlURL: URL
    public let releaseNotes: String?
    public let publishedAt: Date?

    public init(
        version: SemVer,
        tagName: String,
        htmlURL: URL,
        releaseNotes: String? = nil,
        publishedAt: Date? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.releaseNotes = releaseNotes
        self.publishedAt = publishedAt
    }
}

public enum UpdateCheckResult: Sendable, Equatable {
    case updateAvailable(ReleaseInfo)
    case upToDate(current: SemVer)
    case noReleasesPublished
}

/// Checks GitHub Releases public API for newer versions of QuotaBar (no code-signing / Sparkle server required).
public final class UpdateChecker: Sendable {
    public static let defaultRepository = "ychmChris/QuotaBar"

    private let repository: String
    private let httpClient: HTTPClient

    public init(
        repository: String = defaultRepository,
        httpClient: HTTPClient = URLSessionHTTPClient(timeoutInterval: 10)
    ) {
        self.repository = repository
        self.httpClient = httpClient
    }

    public var latestReleaseEndpoint: URL {
        URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(repository)/releases")!
    }

    public func checkForUpdate(currentVersionString: String) async throws -> UpdateCheckResult {
        let currentVersion = SemVer(parsing: currentVersionString) ?? SemVer(major: 0, minor: 0, patch: 0)

        var request = URLRequest(url: latestReleaseEndpoint)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("QuotaBar/\(currentVersion.description)", forHTTPHeaderField: "User-Agent")

        let response = try await httpClient.send(request)

        if response.statusCode == 404 {
            return .noReleasesPublished
        }

        guard (200...299).contains(response.statusCode) else {
            throw URLError(.badServerResponse)
        }

        let release = try Self.parseLatestRelease(response.data, fallbackURL: releasesPageURL)
        if release.version > currentVersion {
            return .updateAvailable(release)
        }
        return .upToDate(current: currentVersion)
    }

    private struct GitHubReleasePayload: Decodable {
        let tagName: String
        let htmlURL: String?
        let body: String?
        let publishedAt: String?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case publishedAt = "published_at"
        }
    }

    public static func parseLatestRelease(_ data: Data, fallbackURL: URL) throws -> ReleaseInfo {
        let payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        guard let version = SemVer(parsing: payload.tagName) else {
            throw URLError(.cannotParseResponse)
        }
        let url = payload.htmlURL.flatMap(URL.init(string:)) ?? fallbackURL
        let published = payload.publishedAt.flatMap(TimeFormatting.parseISO8601)
        return ReleaseInfo(
            version: version,
            tagName: payload.tagName,
            htmlURL: url,
            releaseNotes: payload.body,
            publishedAt: published
        )
    }
}
