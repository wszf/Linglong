import Foundation

/// Install location writability status for the currently running `.app` bundle.
public enum InstallLocationStatus: Sendable, Equatable {
    case writable
    case readOnlyLocation
    case notWritable(String)
}

/// Manages private update staging directories (`~/Library/Caches/com.wszf.Linglong/Updates/<uuid>`),
/// persistent install log path, disk-space checks, and install-location preflight checks.
public enum UpdateStaging {
    public static let bundleCachesFolderName = "com.wszf.Linglong"
    public static let updatesSubfolderName = "Updates"
    public static let logsFolderName = "Linglong"
    public static let logFileName = "update.log"

    public static func stagingRootURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Caches", isDirectory: true)
            .appendingPathComponent(bundleCachesFolderName, isDirectory: true)
            .appendingPathComponent(updatesSubfolderName, isDirectory: true)
    }

    public static func installLogFileURL(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Logs", isDirectory: true)
            .appendingPathComponent(logsFolderName, isDirectory: true)
            .appendingPathComponent(logFileName, isDirectory: false)
    }

    /// Creates a `0o700` staging directory under `rootURL` (default `~/Library/Caches/com.wszf.Linglong/Updates/<uuid>`).
    public static func createStagingDirectory(
        under rootURL: URL = stagingRootURL(),
        id: UUID = UUID()
    ) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(
            at: rootURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: rootURL.path)

        let dir = rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Ensures `~/Library/Logs/Linglong` exists with `0o700` permissions and returns the log file URL.
    public static func prepareInstallLogFile(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> URL {
        let logFile = installLogFileURL(homeDirectory: homeDirectory)
        let logDir = logFile.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(
            at: logDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: logDir.path)
        return logFile
    }

    /// Removes stale update staging directories left behind by previous sessions.
    public static func cleanupStaleDirectories(
        under rootURL: URL = stagingRootURL(),
        keeping activeDirectory: URL? = nil
    ) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else {
            return
        }

        let keptPath = activeDirectory?.standardizedFileURL.path
        for item in items {
            if let keptPath, item.standardizedFileURL.path == keptPath {
                continue
            }
            try? fm.removeItem(at: item)
        }
    }

    /// Checks whether `appURL` can be replaced in place:
    /// 1. App Translocation or read-only volume -> `.readOnlyLocation`
    /// 2. Target `.app` immutable / not writable or parent directory fails probe create/remove -> `.notWritable`
    public static func checkInstallLocation(appURL: URL) -> InstallLocationStatus {
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        if resolvedApp.path.contains("/AppTranslocation/") {
            return .readOnlyLocation
        }

        if let values = try? resolvedApp.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return .readOnlyLocation
        }

        let parentDir = resolvedApp.deletingLastPathComponent()
        if let parentValues = try? parentDir.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           parentValues.volumeIsReadOnly == true {
            return .readOnlyLocation
        }

        let fm = FileManager.default
        // Check target .app itself is not immutable (uchg/schg) and appears writable.
        if let attrs = try? fm.attributesOfItem(atPath: resolvedApp.path) {
            if (attrs[.immutable] as? Bool) == true {
                return .notWritable(resolvedApp.path)
            }
        }
        if !fm.isWritableFile(atPath: resolvedApp.path) {
            return .notWritable(parentDir.path)
        }

        // Probe parent directory with an actual temporary directory create + remove so ACLs/permissions
        // (e.g. root-owned /Applications) are accurately detected.
        let probeURL = parentDir.appendingPathComponent(".linglong-write-probe-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: probeURL, withIntermediateDirectories: false)
            try? fm.removeItem(at: probeURL)
        } catch {
            return .notWritable(parentDir.path)
        }

        return .writable
    }

    /// Verifies that the volume containing `directoryURL` has at least `requiredBytes` available.
    public static func checkAvailableDiskSpace(at directoryURL: URL, requiredBytes: Int64) throws {
        guard requiredBytes > 0 else { return }
        let values = try directoryURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ])
        let available: Int64?
        if let important = values.volumeAvailableCapacityForImportantUsage {
            available = important
        } else if let standard = values.volumeAvailableCapacity {
            available = Int64(standard)
        } else {
            available = nil
        }

        if let available, available < requiredBytes {
            throw UpdateError.insufficientDiskSpace(requiredBytes: requiredBytes, availableBytes: available)
        }
    }
}
