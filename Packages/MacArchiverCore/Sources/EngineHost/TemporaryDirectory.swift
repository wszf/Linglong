import Foundation
import Darwin
import Domain

/// Safely removes directories containing read-only subdirectories (e.g. `0555`/`0444`)
/// by restoring owner `rwx` bits via `lstat` + `chmod` (strictly never following symlinks).
public enum SafeDirectoryRemover {
    @discardableResult
    public static func forceRemoveItem(at url: URL) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0 else {
            return true
        }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return Darwin.unlink(url.path) == 0
        }
        if fileType == S_IFDIR {
            makeDirectoriesWritableRecursively(at: url)
        }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return Darwin.lstat(url.path, &st) != 0
        }
    }

    private static func makeDirectoriesWritableRecursively(at directory: URL) {
        var st = stat()
        guard Darwin.lstat(directory.path, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFDIR else {
            return
        }
        let perms = st.st_mode & 0o7777
        if (perms & 0o700) != 0o700 {
            _ = Darwin.chmod(directory.path, perms | 0o700)
        }

        guard let children = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else {
            return
        }
        for child in children {
            let childURL = directory.appendingPathComponent(child)
            var childStat = stat()
            guard Darwin.lstat(childURL.path, &childStat) == 0 else { continue }
            if (childStat.st_mode & S_IFMT) == S_IFDIR {
                makeDirectoriesWritableRecursively(at: childURL)
            }
        }
    }
}

public final class PrivateTempDirectory: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()
    private var isCleanedUp = false

    public init(prefix: String = "job") throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.wszf.Linglong", isDirectory: true)
        let dirName = "\(prefix)-\(UUID().uuidString)"
        let target = base.appendingPathComponent(dirName, isDirectory: true)

        do {
            try FileManager.default.createDirectory(
                at: base,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
            try FileManager.default.createDirectory(
                at: target,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        } catch {
            throw ArchiveError.ioError("无法创建私有临时目录：\(error.localizedDescription)")
        }

        self.url = target
    }

    public func fileURL(named name: String) -> URL {
        url.appendingPathComponent(name)
    }

    public func cleanup() {
        lock.lock()
        if isCleanedUp {
            lock.unlock()
            return
        }
        isCleanedUp = true
        lock.unlock()

        _ = SafeDirectoryRemover.forceRemoveItem(at: url)
    }

    deinit {
        cleanup()
    }
}
