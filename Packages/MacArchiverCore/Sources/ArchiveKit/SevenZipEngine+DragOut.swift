import Foundation
import UniformTypeIdentifiers
import Domain
import EngineHost

/// Resolves promised file names, UTTypes, and staged paths for NSFilePromiseProvider drag-out (PLAN.md §4.3).
public struct DragOutPathResolver: Sendable {
    public init() {}

    /// Basename promised to Finder (strips all archive-internal parent directories).
    public func promisedFileName(for entry: ArchiveEntry) -> String {
        let base = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty || base == "." || base == ".." {
            return "extracted_item"
        }
        return base.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }

    /// UTType identifier supplied to `NSFilePromiseProvider(fileType:delegate:)`.
    public func promisedUTTypeIdentifier(for entry: ArchiveEntry) -> String {
        if entry.isDirectory {
            return UTType.folder.identifier
        }
        let ext = (entry.name as NSString).pathExtension
        if !ext.isEmpty, let utType = UTType(filenameExtension: ext) {
            return utType.identifier
        }
        return UTType.data.identifier
    }

    /// Exact path inside staging where the extracted item lives.
    /// Uses decoded `entry.path` (which `extractToVerifiedStaging` already remapped when needed),
    /// with fallback to `StagingMover.locateRawStagedItem` using `entry.rawPath`.
    public func stagedItemURL(in stagingRoot: URL, for entry: ArchiveEntry) -> URL {
        let components = entry.path.split(separator: "/", omittingEmptySubsequences: true)
        let decodedURL = components.reduce(stagingRoot) { partial, part in
            partial.appendingPathComponent(String(part))
        }
        if FileManager.default.fileExists(atPath: decodedURL.path) {
            return decodedURL
        }
        if let rawURL = StagingMover().locateRawStagedItem(in: stagingRoot, rawPath: entry.rawPath) {
            return rawURL
        }
        return decodedURL
    }
}

extension SevenZipEngine {
    /// Extracts a single file or directory subtree via verified private staging,
    /// then lands `<staging>/<entry.path>` precisely at `promisedURL` (stripping archive parent folders).
    public func extractEntryForPromise(
        archiveURL: URL,
        listing: ArchiveListing,
        entry: ArchiveEntry,
        promisedURL: URL,
        password: String?,
        progress: ArchiveProgressHandler? = nil
    ) async throws {
        try Task.checkCancellation()

        let stagingDir = try await extractToVerifiedStaging(
            archiveURL: archiveURL,
            listing: listing,
            selectedEntryPaths: [entry.path],
            password: password,
            progress: progress
        )
        defer { stagingDir.cleanup() }

        let resolver = DragOutPathResolver()
        let stagedURL = resolver.stagedItemURL(in: stagingDir.url, for: entry)
        let fm = FileManager.default

        let quarantineSources = listing.volumeURLs.isEmpty ? [archiveURL] : listing.volumeURLs
        let quarantineData = QuarantinePropagator.readQuarantine(fromAnyOf: quarantineSources)

        if !fm.fileExists(atPath: stagedURL.path) {
            // Synthetic or empty directory that 7zz didn't materialize when empty
            if entry.isDirectory {
                try fm.createDirectory(at: promisedURL, withIntermediateDirectories: true)
                if let quarantineData {
                    QuarantinePropagator.applyQuarantine(quarantineData, recursivelyAt: promisedURL)
                }
                return
            }
            throw ArchiveError.ioError("未能在暂存区找到拖出条目：\(entry.path)")
        }

        let parentDir = promisedURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: promisedURL.path) {
            try fm.removeItem(at: promisedURL)
        }

        do {
            try fm.moveItem(at: stagedURL, to: promisedURL)
        } catch let err as NSError {
            // Cross-volume move fallback (EXDEV)
            let underlying = err.userInfo[NSUnderlyingErrorKey] as? NSError
            if (err.domain == NSPOSIXErrorDomain && err.code == Int(EXDEV)) ||
                (underlying?.domain == NSPOSIXErrorDomain && underlying?.code == Int(EXDEV)) {
                try fm.copyItem(at: stagedURL, to: promisedURL)
                try? fm.removeItem(at: stagedURL)
            } else {
                throw ArchiveError.ioError("写入拖放目标失败：\(err.localizedDescription)")
            }
        }

        // D10: Propagate `com.apple.quarantine` to dragged-out file/directory using XATTR_NOFOLLOW
        if let quarantineData {
            QuarantinePropagator.applyQuarantine(quarantineData, recursivelyAt: promisedURL)
        }
    }
}
