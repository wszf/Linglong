import Foundation

/// GitHub Releases API response model (`/repos/{owner}/{repo}/releases/latest`).
public struct GitHubRelease: Decodable, Sendable, Equatable {
    public struct Asset: Decodable, Sendable, Equatable {
        public let name: String
        public let browserDownloadURL: URL
        public let url: URL
        public let size: Int64

        enum CodingKeys: String, CodingKey {
            case name
            case browserDownloadURL = "browser_download_url"
            case url
            case size
        }

        public init(name: String, browserDownloadURL: URL, url: URL, size: Int64) {
            self.name = name
            self.browserDownloadURL = browserDownloadURL
            self.url = url
            self.size = size
        }
    }

    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let publishedAt: Date?
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }

    public init(
        tagName: String,
        name: String?,
        body: String?,
        htmlURL: URL,
        publishedAt: Date?,
        draft: Bool,
        prerelease: Bool,
        assets: [Asset]
    ) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }

    /// Creates a `JSONDecoder` configured for GitHub API ISO-8601 timestamps (with or without fractional seconds).
    public static func jsonDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) {
                return date
            }
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO-8601 date string: \(string)"
            )
        }
        return decoder
    }
}
