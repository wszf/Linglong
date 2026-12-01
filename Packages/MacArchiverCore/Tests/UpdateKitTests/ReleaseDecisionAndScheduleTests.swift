import Foundation
import Testing
@testable import UpdateKit

@Suite("Release Decoding, Decision & Schedule Tests")
struct ReleaseDecisionAndScheduleTests {
    private static let sampleReleaseJSON = """
    {
      "tag_name": "v0.2.0",
      "name": "玲珑 Linglong 0.2.0",
      "body": "## 更新内容\\n- 支持自动更新\\n\\n```bash\\nxattr -dr com.apple.quarantine /Applications/Linglong.app\\n```",
      "html_url": "https://github.com/wszf/Linglong/releases/tag/v0.2.0",
      "published_at": "2026-12-01T08:30:00Z",
      "draft": false,
      "prerelease": false,
      "assets": [
        {
          "name": "Linglong-0.2.0-macOS-arm64.zip",
          "browser_download_url": "https://github.com/wszf/Linglong/releases/download/v0.2.0/Linglong-0.2.0-macOS-arm64.zip",
          "url": "https://api.github.com/repos/wszf/Linglong/releases/assets/101",
          "size": 12345678
        },
        {
          "name": "SHA256SUMS.txt",
          "browser_download_url": "https://github.com/wszf/Linglong/releases/download/v0.2.0/SHA256SUMS.txt",
          "url": "https://api.github.com/repos/wszf/Linglong/releases/assets/102",
          "size": 256
        }
      ]
    }
    """

    @Test("Decodes full GitHub Release JSON and nullable fields")
    func decodesReleaseJSON() throws {
        let release = try GitHubRelease.jsonDecoder().decode(
            GitHubRelease.self,
            from: Data(Self.sampleReleaseJSON.utf8)
        )
        #expect(release.tagName == "v0.2.0")
        #expect(release.name == "玲珑 Linglong 0.2.0")
        #expect(release.body?.contains("支持自动更新") == true)
        #expect(release.publishedAt != nil)
        #expect(release.assets.count == 2)

        let nullableJSON = """
        {
          "tag_name": "v0.2.1",
          "name": null,
          "body": null,
          "html_url": "https://github.com/wszf/Linglong/releases/tag/v0.2.1",
          "published_at": null,
          "draft": false,
          "prerelease": false,
          "assets": []
        }
        """
        let nullable = try GitHubRelease.jsonDecoder().decode(
            GitHubRelease.self,
            from: Data(nullableJSON.utf8)
        )
        #expect(nullable.name == nil)
        #expect(nullable.body == nil)
        #expect(nullable.publishedAt == nil)

        // Also supports fractional seconds ISO-8601
        let fractionalJSON = """
        {
          "tag_name": "v0.2.2",
          "name": "v0.2.2",
          "body": "",
          "html_url": "https://github.com/wszf/Linglong/releases/tag/v0.2.2",
          "published_at": "2026-12-01T08:30:00.123Z",
          "draft": false,
          "prerelease": false,
          "assets": []
        }
        """
        let fractional = try GitHubRelease.jsonDecoder().decode(
            GitHubRelease.self,
            from: Data(fractionalJSON.utf8)
        )
        #expect(fractional.publishedAt != nil)
    }

    @Test("Evaluates available, up-to-date, skipped, prerelease, draft, two-segment tag, and missing assets")
    func evaluatesUpdateDecisions() throws {
        let release = try GitHubRelease.jsonDecoder().decode(
            GitHubRelease.self,
            from: Data(Self.sampleReleaseJSON.utf8)
        )
        let current = SemanticVersion(major: 0, minor: 1, patch: 0)

        // Newer release available
        let availableDecision = try UpdateCandidate.evaluate(
            release: release,
            currentVersion: current,
            skippedVersion: nil,
            architecture: "arm64"
        )
        guard case .available(let candidate) = availableDecision else {
            Issue.record("Expected .available")
            return
        }
        #expect(candidate.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(candidate.zipAsset.name == "Linglong-0.2.0-macOS-arm64.zip")
        #expect(candidate.checksumAsset.name == "SHA256SUMS.txt")

        // Already up to date
        let upToDate = try UpdateCandidate.evaluate(
            release: release,
            currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            skippedVersion: nil,
            architecture: "arm64"
        )
        #expect(upToDate == .upToDate)

        // Skipped version (background check passes skippedVersion; manual check passes nil)
        let skipped = try UpdateCandidate.evaluate(
            release: release,
            currentVersion: current,
            skippedVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
            architecture: "arm64"
        )
        #expect(skipped == .skipped(SemanticVersion(major: 0, minor: 2, patch: 0)))

        // SemVer prerelease tag is ignored even when GitHub prerelease flag is false
        let leakyBeta = GitHubRelease(
            tagName: "v0.3.0-beta.1",
            name: "Beta",
            body: nil,
            htmlURL: release.htmlURL,
            publishedAt: nil,
            draft: false,
            prerelease: false,
            assets: release.assets
        )
        let betaDecision = try UpdateCandidate.evaluate(
            release: leakyBeta,
            currentVersion: current,
            skippedVersion: nil,
            architecture: "arm64"
        )
        #expect(betaDecision == .upToDate)

        // Draft and GitHub-flagged prerelease are ignored
        let draftRelease = GitHubRelease(
            tagName: "v0.3.0",
            name: nil,
            body: nil,
            htmlURL: release.htmlURL,
            publishedAt: nil,
            draft: true,
            prerelease: false,
            assets: release.assets
        )
        #expect(try UpdateCandidate.evaluate(release: draftRelease, currentVersion: current, skippedVersion: nil, architecture: "arm64") == .upToDate)

        let preflagged = GitHubRelease(
            tagName: "v0.3.0",
            name: nil,
            body: nil,
            htmlURL: release.htmlURL,
            publishedAt: nil,
            draft: false,
            prerelease: true,
            assets: release.assets
        )
        #expect(try UpdateCandidate.evaluate(release: preflagged, currentVersion: current, skippedVersion: nil, architecture: "arm64") == .upToDate)

        // Two-segment tag v0.2 matches Linglong-0.2-macOS-arm64.zip
        let twoSegZip = GitHubRelease.Asset(
            name: "Linglong-0.2-macOS-arm64.zip",
            browserDownloadURL: URL(string: "https://github.com/wszf/Linglong/releases/download/v0.2/Linglong-0.2-macOS-arm64.zip")!,
            url: URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/201")!,
            size: 1000
        )
        let twoSegRelease = GitHubRelease(
            tagName: "v0.2",
            name: nil,
            body: nil,
            htmlURL: URL(string: "https://github.com/wszf/Linglong/releases/tag/v0.2")!,
            publishedAt: nil,
            draft: false,
            prerelease: false,
            assets: [twoSegZip, release.assets[1]]
        )
        let twoSegDecision = try UpdateCandidate.evaluate(
            release: twoSegRelease,
            currentVersion: current,
            skippedVersion: nil,
            architecture: "arm64"
        )
        if case .available(let c) = twoSegDecision {
            #expect(c.zipAsset.name == "Linglong-0.2-macOS-arm64.zip")
            #expect(c.version == SemanticVersion(major: 0, minor: 2, patch: 0))
            #expect(c.title == "玲珑 0.2.0")
        } else {
            Issue.record("Expected two-segment tag to match asset")
        }

        // Missing zip asset throws missingAsset
        let missingZip = GitHubRelease(
            tagName: "v0.4.0",
            name: nil,
            body: nil,
            htmlURL: release.htmlURL,
            publishedAt: nil,
            draft: false,
            prerelease: false,
            assets: [release.assets[1]]
        )
        #expect(throws: UpdateError.missingAsset("Linglong-0.4.0-macOS-arm64.zip")) {
            _ = try UpdateCandidate.evaluate(
                release: missingZip,
                currentVersion: current,
                skippedVersion: nil,
                architecture: "arm64"
            )
        }

        // Missing SHA256SUMS.txt throws missingAsset
        let missingChecksums = GitHubRelease(
            tagName: "v0.2.0",
            name: nil,
            body: nil,
            htmlURL: release.htmlURL,
            publishedAt: nil,
            draft: false,
            prerelease: false,
            assets: [release.assets[0]]
        )
        #expect(throws: UpdateError.missingAsset("SHA256SUMS.txt")) {
            _ = try UpdateCandidate.evaluate(
                release: missingChecksums,
                currentVersion: current,
                skippedVersion: nil,
                architecture: "arm64"
            )
        }
    }

    @Test("UpdateSchedule handles nil, boundary, elapsed, and clock rollback")
    func scheduleDueLogic() {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(UpdateSchedule.isCheckDue(lastCheck: nil, now: base))
        #expect(!UpdateSchedule.isCheckDue(lastCheck: base, now: base.addingTimeInterval(86_399)))
        #expect(UpdateSchedule.isCheckDue(lastCheck: base, now: base.addingTimeInterval(86_400)))
        #expect(UpdateSchedule.isCheckDue(lastCheck: base, now: base.addingTimeInterval(100_000)))
        // Clock moved backwards
        #expect(UpdateSchedule.isCheckDue(lastCheck: base, now: base.addingTimeInterval(-60)))
    }

    @Test("ReleaseNotesParser parses headings, bullets, paragraphs, and fenced code blocks")
    func parsesReleaseNotesMarkdown() {
        let md = """
        ## 玲珑 Linglong 0.2.0

        原生 SwiftUI macOS 压缩包管理器。

        ### 更新内容
        - 支持自动更新
        * 修复编码问题

        ```bash
        xattr -dr com.apple.quarantine /Applications/Linglong.app
        ```
        """
        let blocks = ReleaseNotesParser.parse(md)
        #expect(blocks == [
            .heading(level: 2, text: "玲珑 Linglong 0.2.0"),
            .paragraph(text: "原生 SwiftUI macOS 压缩包管理器。"),
            .heading(level: 3, text: "更新内容"),
            .bullet(text: "支持自动更新"),
            .bullet(text: "修复编码问题"),
            .codeBlock(language: "bash", code: "xattr -dr com.apple.quarantine /Applications/Linglong.app"),
        ])
    }
}
