import Foundation
import Domain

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

        try? FileManager.default.removeItem(at: url)
    }

    deinit {
        cleanup()
    }
}
