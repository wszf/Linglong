import Foundation
import Domain

public struct ArchiveTrashOutcome: Sendable, Equatable {
    public let trashedURLs: [URL]
    public let skippedReason: String?
    public let nonFatalWarning: String?

    public init(
        trashedURLs: [URL] = [],
        skippedReason: String? = nil,
        nonFatalWarning: String? = nil
    ) {
        self.trashedURLs = trashedURLs
        self.skippedReason = skippedReason
        self.nonFatalWarning = nonFatalWarning
    }
}

/// Safely moves fully-extracted source archives (or exact multi-volume sets) to macOS Trash via `FileManager.trashItem`.
/// Strictly forbids `removeItem` fallback, partial/selected extraction trashing, nested archive trashing, or trashing on warnings/skips (D5).
public struct ArchiveTrasher: Sendable {
    public typealias TrashHandler = @Sendable (URL) throws -> Void

    private let trashHandler: TrashHandler

    public init(trashHandler: @escaping TrashHandler = Self.systemTrashItem) {
        self.trashHandler = trashHandler
    }

    public static func systemTrashItem(at url: URL) throws {
        var resultingURL: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
    }

    public func trashIfEligible(
        requested: Bool,
        volumeURLs: [URL],
        result: ExtractResult,
        isSelectedOnly: Bool,
        isNestedTemporaryArchive: Bool
    ) -> ArchiveTrashOutcome {
        guard requested else {
            return ArchiveTrashOutcome()
        }

        // Hard prohibitions per PLAN_FEATURES.md §3 D5
        if isSelectedOnly {
            return ArchiveTrashOutcome(
                skippedReason: "仅解压选中项时不会将原压缩包移入废纸篓，原文件已保留。"
            )
        }
        if isNestedTemporaryArchive {
            return ArchiveTrashOutcome(
                skippedReason: "嵌套压缩包不支持移入废纸篓，外层原文件已保留。"
            )
        }

        // Strict "all succeeded" check: full extraction, zero warnings, zero skipped items, non-zero extracted items
        if !result.warnings.isEmpty {
            return ArchiveTrashOutcome(
                skippedReason: "解压过程存在警告，为避免数据丢失已保留原压缩包。"
            )
        }
        if result.skippedItemCount > 0 {
            return ArchiveTrashOutcome(
                skippedReason: "有 \(result.skippedItemCount) 项因冲突被跳过，未全量解压，已保留原压缩包。"
            )
        }
        if result.extractedItemCount <= 0 {
            return ArchiveTrashOutcome(
                skippedReason: "本次未产出解压文件，已保留原压缩包。"
            )
        }

        // Deduplicate exact participating volume URLs (never globbing or touching unrelated siblings)
        var seenCanonical: Set<String> = []
        var uniqueVolumes: [URL] = []
        for url in volumeURLs {
            let canonical = url.resolvingSymlinksInPath().standardizedFileURL.path
            if seenCanonical.insert(canonical).inserted {
                uniqueVolumes.append(url.standardizedFileURL)
            }
        }

        var trashed: [URL] = []
        var failedNames: [String] = []

        for volURL in uniqueVolumes {
            do {
                try trashHandler(volURL)
                trashed.append(volURL)
            } catch {
                // STRICT D5 RULE: NEVER fall back to `FileManager.removeItem`! Preserve the file and warn.
                failedNames.append(volURL.lastPathComponent)
            }
        }

        if !failedNames.isEmpty {
            return ArchiveTrashOutcome(
                trashedURLs: trashed,
                nonFatalWarning: "无法将「\(failedNames.joined(separator: "、"))」移到废纸篓（所在卷可能不支持废纸篓），原文件已安全保留，未执行永久删除。"
            )
        }

        return ArchiveTrashOutcome(trashedURLs: trashed)
    }
}
