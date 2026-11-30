import Foundation
import Domain
import EngineHost

/// Unique deduplication key for an opened nested archive entry (prevents duplicate temp extraction on repeated double-clicks).
public struct NestedArchiveKey: Hashable, Sendable {
    public let canonicalOuterArchivePath: String
    public let entryPath: String

    public init(outerArchiveURL: URL, entryPath: String) {
        self.canonicalOuterArchivePath = ArchiveWindowRouter.canonicalFileURL(for: outerArchiveURL).path
        self.entryPath = entryPath
    }
}

/// Process-wide registry tracking active nested-archive private temp directories for fallback cleanup on app termination (D8).
public final class NestedArchiveTempRegistry: @unchecked Sendable {
    public static let shared = NestedArchiveTempRegistry()

    private let lock = NSLock()
    private var directories: [String: PrivateTempDirectory] = [:]

    public init() {}

    public func register(_ dir: PrivateTempDirectory) {
        lock.lock()
        directories[dir.url.path] = dir
        lock.unlock()
    }

    public func unregisterAndCleanup(_ dir: PrivateTempDirectory) {
        lock.lock()
        directories.removeValue(forKey: dir.url.path)
        lock.unlock()
        dir.cleanup()
    }

    public func cleanupAll() {
        lock.lock()
        let all = Array(directories.values)
        directories.removeAll()
        lock.unlock()
        for dir in all {
            dir.cleanup()
        }
    }
}

/// Holds an extracted nested archive inside its own isolated `PrivateTempDirectory`.
/// Each opened nested window owns its own `ExtractedNestedArchive` independently of parent or child windows.
public final class ExtractedNestedArchive: Sendable {
    public let key: NestedArchiveKey
    public let tempArchiveURL: URL
    public let originDirectoryURL: URL
    public let tempDirectory: PrivateTempDirectory
    private let registry: NestedArchiveTempRegistry

    public init(
        key: NestedArchiveKey,
        tempArchiveURL: URL,
        originDirectoryURL: URL,
        tempDirectory: PrivateTempDirectory,
        registry: NestedArchiveTempRegistry = .shared
    ) {
        self.key = key
        self.tempArchiveURL = tempArchiveURL
        self.originDirectoryURL = originDirectoryURL
        self.tempDirectory = tempDirectory
        self.registry = registry
        registry.register(tempDirectory)
    }

    /// Cleans up ONLY this nested archive's private temp directory.
    public func cleanup() {
        registry.unregisterAndCleanup(tempDirectory)
    }
}

/// Manages detection and safe isolated extraction of nested archives (D8).
public struct NestedArchiveManager: Sendable {
    public typealias AvailableSpaceProvider = @Sendable (URL) -> UInt64?

    private let registry: NestedArchiveTempRegistry
    private let availableSpaceProvider: AvailableSpaceProvider

    public init(
        registry: NestedArchiveTempRegistry = .shared,
        availableSpaceProvider: @escaping AvailableSpaceProvider = Self.systemAvailableSpace
    ) {
        self.registry = registry
        self.availableSpaceProvider = availableSpaceProvider
    }

    public static func systemAvailableSpace(at url: URL) -> UInt64? {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return nil
        }
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            return UInt64(important)
        }
        if let standard = values.volumeAvailableCapacity, standard > 0 {
            return UInt64(standard)
        }
        return nil
    }

    /// Returns true if `entry` is a regular file whose name matches an archive format openable in MacArchiver.
    public static func isOpenableNestedArchive(entry: ArchiveEntry) -> Bool {
        guard !entry.isDirectory, !entry.isSymbolicLink else { return false }
        let pseudoURL = URL(fileURLWithPath: entry.name)
        return ArchiveFormat.canOpenInApp(url: pseudoURL)
    }

    /// Returns true if `entry` appears to be an unextracted multi-volume split file inside an archive (not supported for direct nested open in this milestone).
    public static func isUnextractedSplitVolume(entry: ArchiveEntry) -> Bool {
        guard !entry.isDirectory else { return false }
        return VolumeSetResolver.isSplitVolumeFileName(entry.name)
    }

    /// Whether opening an archive should be recorded in `NSDocumentController.noteNewRecentDocumentURL`.
    /// Nested temporary archives MUST NOT pollute the system Recent Documents menu.
    public static func shouldRecordRecentDocument(isNestedTemporaryArchive: Bool) -> Bool {
        !isNestedTemporaryArchive
    }

    /// Extracts `entry` from `outerArchiveURL` into an isolated private temporary directory after checking disk space
    /// and running full `PathGuard` validation.
    public func extractNestedArchive(
        engine: SevenZipEngine,
        outerArchiveURL: URL,
        outerOriginDirectoryURL: URL?,
        listing: ArchiveListing,
        entry: ArchiveEntry,
        password: String?,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> ExtractedNestedArchive {
        try Task.checkCancellation()

        if Self.isUnextractedSplitVolume(entry: entry) {
            throw ArchiveError.ioError("暂不支持直接打开压缩包内尚未解压的分卷文件「\(entry.name)」，请先解压整组分卷后再打开。")
        }

        guard !entry.isDirectory else {
            throw ArchiveError.ioError("无法将目录作为嵌套压缩包打开。")
        }

        // Disk space pre-check BEFORE creating nested temp directory (mitigates zip-bomb exhaustion)
        let tempBase = FileManager.default.temporaryDirectory
        let requiredBytes = entry.uncompressedSize
        if requiredBytes > 0, let available = availableSpaceProvider(tempBase) {
            let safetyMargin: UInt64 = 50 * 1024 * 1024 // 50 MiB buffer
            let needed = requiredBytes &+ safetyMargin
            if available < needed {
                throw ArchiveError.insufficientDiskSpace(requiredBytes: requiredBytes, availableBytes: available)
            }
        }

        // Extract entry through verified staging (includes Pass 1 & Pass 2 PathGuard, lstat/readlink, and D3 remapping)
        let stagingDir = try await engine.extractToVerifiedStaging(
            archiveURL: outerArchiveURL,
            listing: listing,
            selectedEntryPaths: [entry.path],
            password: password,
            progress: progress
        )
        defer { stagingDir.cleanup() }

        let resolver = DragOutPathResolver()
        let stagedURL = resolver.stagedItemURL(in: stagingDir.url, for: entry)
        guard FileManager.default.fileExists(atPath: stagedURL.path) else {
            throw ArchiveError.ioError("未能在暂存区找到嵌套压缩包条目：\(entry.path)")
        }

        // Move into its own dedicated private temp directory preserving the decoded filename
        let nestedDir = try PrivateTempDirectory(prefix: "nested")
        let safeFileName = resolver.promisedFileName(for: entry)
        let finalTempURL = nestedDir.fileURL(named: safeFileName)
        do {
            try FileManager.default.moveItem(at: stagedURL, to: finalTempURL)
        } catch {
            nestedDir.cleanup()
            throw ArchiveError.ioError("准备嵌套压缩包临时文件失败：\(error.localizedDescription)")
        }

        // D10: Propagate `com.apple.quarantine` from outer archive to nested temporary archive (XATTR_NOFOLLOW)
        let quarantineSources = listing.volumeURLs.isEmpty ? [outerArchiveURL] : listing.volumeURLs
        QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [finalTempURL])

        // Preserve outermost user source directory (never point to a temp directory!)
        let resolvedOriginDir = (outerOriginDirectoryURL ?? outerArchiveURL.deletingLastPathComponent()).standardizedFileURL
        let key = NestedArchiveKey(outerArchiveURL: outerArchiveURL, entryPath: entry.path)

        return ExtractedNestedArchive(
            key: key,
            tempArchiveURL: finalTempURL,
            originDirectoryURL: resolvedOriginDir,
            tempDirectory: nestedDir,
            registry: registry
        )
    }
}
