import Foundation

/// A validated update candidate resolved from a GitHub Release.
public struct UpdateCandidate: Sendable, Equatable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let notes: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let zipAsset: GitHubRelease.Asset
    public let checksumAsset: GitHubRelease.Asset

    public init(
        version: SemanticVersion,
        tagName: String,
        title: String,
        notes: String,
        htmlURL: URL,
        publishedAt: Date?,
        zipAsset: GitHubRelease.Asset,
        checksumAsset: GitHubRelease.Asset
    ) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.zipAsset = zipAsset
        self.checksumAsset = checksumAsset
    }
}

public enum UpdateDecision: Sendable, Equatable {
    case upToDate
    case skipped(SemanticVersion)
    case available(UpdateCandidate)
}

public extension UpdateCandidate {
    static var currentArchitecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "arm64"
        #endif
    }

    static let checksumAssetName = "SHA256SUMS.txt"

    /// Evaluates whether a GitHub Release should be offered as an update over `currentVersion`.
    /// Drafts, GitHub-flagged prereleases, and SemVer prerelease tags (e.g. `v0.2.0-beta.1`) are ignored.
    static func evaluate(
        release: GitHubRelease,
        currentVersion: SemanticVersion,
        skippedVersion: SemanticVersion?,
        architecture: String = currentArchitecture
    ) throws -> UpdateDecision {
        if release.draft || release.prerelease {
            return .upToDate
        }

        guard let candidateVersion = SemanticVersion(release.tagName) else {
            throw UpdateError.invalidRelease
        }

        // Defense in depth: ignore SemVer prerelease tags even if GitHub release lacked --prerelease.
        if candidateVersion.isPrerelease {
            return .upToDate
        }

        if candidateVersion <= currentVersion {
            return .upToDate
        }

        if let skippedVersion, skippedVersion == candidateVersion {
            return .skipped(candidateVersion)
        }

        let rawVersionString = stripLeadingVersionPrefix(release.tagName)
        let primaryZipName = "Linglong-\(rawVersionString)-macOS-\(architecture).zip"
        let canonicalZipName = "Linglong-\(candidateVersion.description)-macOS-\(architecture).zip"

        let zipAsset = release.assets.first(where: { $0.name == primaryZipName })
            ?? release.assets.first(where: { $0.name == canonicalZipName })

        guard let zipAsset else {
            throw UpdateError.missingAsset(primaryZipName)
        }

        guard let checksumAsset = release.assets.first(where: { $0.name == checksumAssetName }) else {
            throw UpdateError.missingAsset(checksumAssetName)
        }

        let resolvedTitle: String
        if let name = release.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            resolvedTitle = name
        } else {
            resolvedTitle = "玲珑 \(candidateVersion.description)"
        }

        let candidate = UpdateCandidate(
            version: candidateVersion,
            tagName: release.tagName,
            title: resolvedTitle,
            notes: release.body ?? "",
            htmlURL: release.htmlURL,
            publishedAt: release.publishedAt,
            zipAsset: zipAsset,
            checksumAsset: checksumAsset
        )
        return .available(candidate)
    }

    private static func stripLeadingVersionPrefix(_ tag: String) -> String {
        if tag.hasPrefix("v") || tag.hasPrefix("V") {
            return String(tag.dropFirst())
        }
        return tag
    }
}
