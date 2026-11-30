import Foundation
import Darwin

/// Propagates macOS `com.apple.quarantine` extended attributes safely across all extraction exits (D10).
/// Strictly uses `XATTR_NOFOLLOW` and `lstat` so symbolic links are NEVER followed outside extraction roots,
/// and never fabricates quarantine attributes when the source archive does not carry one.
public enum QuarantinePropagator {
    public static let attributeName = "com.apple.quarantine"

    /// Reads `com.apple.quarantine` from a single URL without following symlinks (`XATTR_NOFOLLOW`).
    public static func readQuarantine(from url: URL) -> Data? {
        let path = url.path
        let size = Darwin.getxattr(path, attributeName, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }

        var buffer = Data(count: size)
        let readCount = buffer.withUnsafeMutableBytes { rawBuf -> ssize_t in
            guard let ptr = rawBuf.baseAddress else { return -1 }
            return Darwin.getxattr(path, attributeName, ptr, size, 0, XATTR_NOFOLLOW)
        }
        guard readCount == size else { return nil }
        return buffer
    }

    /// Reads `com.apple.quarantine` from any participating volume URL (for multi-volume archives,
    /// if the entry volume or any participating volume carries quarantine, it is inherited).
    public static func readQuarantine(fromAnyOf urls: [URL]) -> Data? {
        for url in urls {
            if let data = readQuarantine(from: url) {
                return data
            }
        }
        return nil
    }

    /// Applies `quarantineData` to a single file or directory using `XATTR_NOFOLLOW`.
    /// Symlinks are explicitly skipped so attributes are NEVER written onto symlink targets.
    @discardableResult
    public static func writeQuarantine(_ quarantineData: Data, toSingleItemAt url: URL) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else { return false }
        let fileType = st.st_mode & S_IFMT
        // Never follow symlinks or write quarantine through a symlink
        guard fileType == S_IFREG || fileType == S_IFDIR else { return false }

        return quarantineData.withUnsafeBytes { rawBuf -> Bool in
            guard let ptr = rawBuf.baseAddress else { return false }
            let rc = Darwin.setxattr(url.path, attributeName, ptr, quarantineData.count, 0, XATTR_NOFOLLOW)
            return rc == 0
        }
    }

    /// Recursively applies `quarantineData` to `rootURL` and all regular files & subdirectories inside it
    /// (including `.app` bundles), strictly using `lstat` + `XATTR_NOFOLLOW` and never descending into symlinks.
    public static func applyQuarantine(_ quarantineData: Data, recursivelyAt rootURL: URL) {
        var st = stat()
        guard Darwin.lstat(rootURL.path, &st) == 0 else { return }
        let fileType = st.st_mode & S_IFMT
        guard fileType == S_IFREG || fileType == S_IFDIR else { return }

        _ = writeQuarantine(quarantineData, toSingleItemAt: rootURL)

        if fileType == S_IFDIR {
            guard let children = try? FileManager.default.contentsOfDirectory(atPath: rootURL.path) else {
                return
            }
            for child in children {
                let childURL = rootURL.appendingPathComponent(child)
                applyQuarantine(quarantineData, recursivelyAt: childURL)
            }
        }
    }

    /// Convenience helper: if any URL in `sourceURLs` carries `com.apple.quarantine`, propagates it recursively
    /// to every URL in `destinationURLs`. No-op if source carries no quarantine attribute.
    public static func propagateIfPresent(from sourceURLs: [URL], to destinationURLs: [URL]) {
        guard let qData = readQuarantine(fromAnyOf: sourceURLs) else { return }
        for dst in destinationURLs {
            applyQuarantine(qData, recursivelyAt: dst)
        }
    }
}
