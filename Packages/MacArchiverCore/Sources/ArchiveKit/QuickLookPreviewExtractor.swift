import Foundation
import Domain
import EngineHost

/// Process-wide registry tracking active Quick Look temporary directories for termination cleanup (D11).
public final class QuickLookTempRegistry: @unchecked Sendable {
    public static let shared = QuickLookTempRegistry()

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

/// Pure decision helper for Spacebar / Quick Look toggling (unit-testable without GUI).
public enum QuickLookToggleDecision: Equatable, Sendable {
    case closePanel
    case openPreview(entry: ArchiveEntry)
    case ignore
}

/// Extracted temporary file prepared for `QLPreviewPanel`, preserving decoded filename & extension and quarantine xattr (D11).
public final class QuickLookPreviewItem: Sendable {
    public let entryPath: String
    public let fileURL: URL
    public let tempDirectory: PrivateTempDirectory
    private let registry: QuickLookTempRegistry

    public init(
        entryPath: String,
        fileURL: URL,
        tempDirectory: PrivateTempDirectory,
        registry: QuickLookTempRegistry = .shared
    ) {
        self.entryPath = entryPath
        self.fileURL = fileURL
        self.tempDirectory = tempDirectory
        self.registry = registry
        registry.register(tempDirectory)
    }

    public func cleanup() {
        registry.unregisterAndCleanup(tempDirectory)
    }
}

/// Extracts single regular archive files into private temporary directories for macOS Quick Look preview (D11).
public struct QuickLookPreviewExtractor: Sendable {
    public typealias AvailableSpaceProvider = @Sendable (URL) -> UInt64?

    private let registry: QuickLookTempRegistry
    private let availableSpaceProvider: AvailableSpaceProvider

    public init(
        registry: QuickLookTempRegistry = .shared,
        availableSpaceProvider: @escaping AvailableSpaceProvider = NestedArchiveManager.systemAvailableSpace
    ) {
        self.registry = registry
        self.availableSpaceProvider = availableSpaceProvider
    }

    /// Only regular, non-synthetic, non-symlink files can be previewed with Quick Look.
    public static func isPreviewable(entry: ArchiveEntry) -> Bool {
        !entry.isDirectory && !entry.isSymbolicLink && !entry.isSynthetic
    }

    /// Generates the safe preview basename preserving the D3 decoded filename and extension so Quick Look picks the right generator.
    public static func previewFileName(for entry: ArchiveEntry) -> String {
        DragOutPathResolver().promisedFileName(for: entry)
    }

    /// Evaluates what Spacebar / Quick Look toggle should do given current UI state.
    public static func decideToggle(
        isPanelVisible: Bool,
        isSearchFieldActive: Bool,
        selectedEntries: [ArchiveEntry]
    ) -> QuickLookToggleDecision {
        if isSearchFieldActive {
            return .ignore
        }
        if isPanelVisible {
            return .closePanel
        }
        guard selectedEntries.count == 1,
              let only = selectedEntries.first,
              isPreviewable(entry: only) else {
            return .ignore
        }
        return .openPreview(entry: only)
    }

    /// Extracts `entry` into an isolated private temp directory with decoded extension, disk-space pre-check,
    /// PathGuard verification, and `com.apple.quarantine` inheritance (`XATTR_NOFOLLOW`).
    public func extractForPreview(
        engine: SevenZipEngine,
        archiveURL: URL,
        listing: ArchiveListing,
        entry: ArchiveEntry,
        password: String?,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> QuickLookPreviewItem {
        try Task.checkCancellation()

        guard Self.isPreviewable(entry: entry) else {
            throw ArchiveError.ioError("目录或符号链接不支持快速查看。")
        }

        // Disk space check before extracting (protects against huge entries)
        let tempBase = FileManager.default.temporaryDirectory
        let requiredBytes = entry.uncompressedSize
        if requiredBytes > 0, let available = availableSpaceProvider(tempBase) {
            let safetyMargin: UInt64 = 50 * 1024 * 1024
            if available < (requiredBytes &+ safetyMargin) {
                throw ArchiveError.insufficientDiskSpace(requiredBytes: requiredBytes, availableBytes: available)
            }
        }

        let stagingDir = try await engine.extractToVerifiedStaging(
            archiveURL: archiveURL,
            listing: listing,
            selectedEntryPaths: [entry.path],
            password: password,
            progress: progress
        )
        defer { stagingDir.cleanup() }

        try Task.checkCancellation()

        let resolver = DragOutPathResolver()
        let stagedURL = resolver.stagedItemURL(in: stagingDir.url, for: entry)
        guard FileManager.default.fileExists(atPath: stagedURL.path) else {
            throw ArchiveError.ioError("未能在暂存区找到预览条目：\(entry.path)")
        }

        let qlDir = try PrivateTempDirectory(prefix: "ql")
        let previewName = Self.previewFileName(for: entry)
        let previewURL = qlDir.fileURL(named: previewName)
        do {
            try FileManager.default.moveItem(at: stagedURL, to: previewURL)
        } catch {
            qlDir.cleanup()
            throw ArchiveError.ioError("准备快速查看临时文件失败：\(error.localizedDescription)")
        }

        // D10 + D11: Inherit `com.apple.quarantine` onto Quick Look temporary file with XATTR_NOFOLLOW
        let quarantineSources = listing.volumeURLs.isEmpty ? [archiveURL] : listing.volumeURLs
        QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [previewURL])

        return QuickLookPreviewItem(
            entryPath: entry.path,
            fileURL: previewURL,
            tempDirectory: qlDir,
            registry: registry
        )
    }
}
