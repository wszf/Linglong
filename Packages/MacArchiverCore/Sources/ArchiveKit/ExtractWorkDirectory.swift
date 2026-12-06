import Foundation
import Darwin
import Domain
import EngineHost

/// Process-wide registry tracking active same-volume extraction work directories so abrupt termination
/// (e.g. Cmd+Q in `applicationWillTerminate`) never leaves incomplete visible folders behind.
public final class ActiveExtractWorkDirRegistry: @unchecked Sendable {
    public static let shared = ActiveExtractWorkDirRegistry()

    private let lock = NSLock()
    private var handles: [UUID: ExtractWorkDirectory] = [:]

    public init() {}

    public var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return handles.count
    }

    public func register(_ handle: ExtractWorkDirectory) {
        lock.lock()
        handles[handle.id] = handle
        lock.unlock()
    }

    public func unregister(_ handle: ExtractWorkDirectory) {
        lock.lock()
        handles.removeValue(forKey: handle.id)
        lock.unlock()
    }

    public func cleanupAll() {
        lock.lock()
        let snapshot = Array(handles.values)
        handles.removeAll()
        lock.unlock()

        for handle in snapshot {
            handle.forceCleanupForTermination()
        }
    }
}

/// Thread-safe handle for a same-volume extraction work directory created atomically inside `destinationURL`.
/// Guarantees TOCTOU-free exclusive ownership via `mkdir(2)` (`withIntermediateDirectories: false`),
/// read-only-safe cleanup, and process-termination registration.
public final class ExtractWorkDirectory: @unchecked Sendable {
    private struct State {
        var currentURL: URL
        var isCommitted: Bool = false
        var isCleanedUp: Bool = false
    }

    public let id = UUID()
    public let parentDirectory: URL
    public let stemName: String
    public let didCollideWithStem: Bool
    public let isHiddenStaging: Bool

    private let registry: ActiveExtractWorkDirRegistry
    private let lock = NSLock()
    private var state: State

    public var currentURL: URL {
        lock.lock()
        defer { lock.unlock() }
        return state.currentURL
    }

    public var isCommitted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return state.isCommitted
    }

    private init(
        url: URL,
        parentDirectory: URL,
        stemName: String,
        didCollideWithStem: Bool,
        isHiddenStaging: Bool,
        registry: ActiveExtractWorkDirRegistry
    ) {
        self.parentDirectory = parentDirectory
        self.stemName = stemName
        self.didCollideWithStem = didCollideWithStem
        self.isHiddenStaging = isHiddenStaging
        self.registry = registry
        self.state = State(currentURL: url)
        registry.register(self)
    }

    /// Atomically creates a user-visible work directory `<parentURL>/<stem>` (or collision-numbered variant)
    /// using `mkdir(2)` retry so pre-existing directories or concurrent extractions are NEVER reused or deleted.
    public static func createVisible(
        in parentURL: URL,
        stem: String,
        collisionNaming: CollisionNaming,
        registry: ActiveExtractWorkDirRegistry = .shared
    ) throws -> ExtractWorkDirectory {
        try ensureParentDirectoryExists(at: parentURL)

        let sanitizedStem = stem.isEmpty ? "Extracted" : stem
        let fm = FileManager.default
        let primaryURL = parentURL.appendingPathComponent(sanitizedStem, isDirectory: true)

        do {
            try fm.createDirectory(at: primaryURL, withIntermediateDirectories: false)
            return ExtractWorkDirectory(
                url: primaryURL,
                parentDirectory: parentURL,
                stemName: sanitizedStem,
                didCollideWithStem: false,
                isHiddenStaging: false,
                registry: registry
            )
        } catch let error as NSError {
            guard isFileExistsError(error) else {
                throw mapDirectoryCreationError(error, directory: parentURL)
            }
        }

        var index = collisionNaming.startingIndex
        let maxAttempts = 10_000
        for _ in 0..<maxAttempts {
            let candidateName = CollisionNamer.candidateName(
                filename: sanitizedStem,
                index: index,
                style: collisionNaming,
                isDirectory: true
            )
            let candidateURL = parentURL.appendingPathComponent(candidateName, isDirectory: true)
            do {
                try fm.createDirectory(at: candidateURL, withIntermediateDirectories: false)
                return ExtractWorkDirectory(
                    url: candidateURL,
                    parentDirectory: parentURL,
                    stemName: sanitizedStem,
                    didCollideWithStem: true,
                    isHiddenStaging: false,
                    registry: registry
                )
            } catch let error as NSError {
                if isFileExistsError(error) {
                    index += 1
                    continue
                }
                throw mapDirectoryCreationError(error, directory: parentURL)
            }
        }

        throw ArchiveError.ioError("无法在目标目录「\(parentURL.lastPathComponent)」创建唯一工作文件夹。")
    }

    /// Atomically creates a same-volume `0700` hidden staging directory inside `parentURL`
    /// (used for archives containing unknown-target symlinks or legacy encoding remapping so unverified
    /// entries are never exposed in Finder while still staying on the same volume with zero cross-volume copy).
    public static func createHiddenSameVolume(
        in parentURL: URL,
        prefix: String,
        stem: String = "Extracted",
        registry: ActiveExtractWorkDirRegistry = .shared
    ) throws -> ExtractWorkDirectory {
        try ensureParentDirectoryExists(at: parentURL)

        let fm = FileManager.default
        let dirName = ".linglong-\(prefix)-\(UUID().uuidString)"
        let targetURL = parentURL.appendingPathComponent(dirName, isDirectory: true)
        do {
            try fm.createDirectory(
                at: targetURL,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            _ = Darwin.chmod(targetURL.path, 0o700)
        } catch let error as NSError {
            throw mapDirectoryCreationError(error, directory: parentURL)
        }

        return ExtractWorkDirectory(
            url: targetURL,
            parentDirectory: parentURL,
            stemName: stem.isEmpty ? "Extracted" : stem,
            didCollideWithStem: false,
            isHiddenStaging: true,
            registry: registry
        )
    }

    /// Ensures `parentURL` exists as a real directory (not a regular file or dangling symlink).
    public static func ensureParentDirectoryExists(at parentURL: URL) throws {
        var lst = stat()
        if Darwin.lstat(parentURL.path, &lst) == 0 {
            let ltype = lst.st_mode & S_IFMT
            if ltype == S_IFDIR {
                return
            }
            if ltype == S_IFLNK {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: parentURL.path, isDirectory: &isDir), isDir.boolValue {
                    return
                }
                throw ArchiveError.ioError("目标路径「\(parentURL.lastPathComponent)」是无效的符号链接，无法写入。")
            }
            throw ArchiveError.ioError("目标路径「\(parentURL.lastPathComponent)」不是文件夹，无法写入。")
        }

        do {
            try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)
        } catch let error as NSError {
            throw mapDirectoryCreationError(error, directory: parentURL)
        }
    }

    /// Atomically renames this work directory to a same-volume hidden finalization name
    /// (`.linglong-finalize-<UUID>`), freeing the `<stem>` path before `StagingMover` lifts or merges items.
    @discardableResult
    public func renameToHiddenFinalize() throws -> URL {
        lock.lock()
        guard !state.isCommitted, !state.isCleanedUp else {
            let url = state.currentURL
            lock.unlock()
            return url
        }
        let oldURL = state.currentURL
        let hiddenURL = parentDirectory.appendingPathComponent(
            ".linglong-finalize-\(UUID().uuidString)",
            isDirectory: true
        )
        lock.unlock()

        do {
            try FileManager.default.moveItem(at: oldURL, to: hiddenURL)
        } catch {
            throw ArchiveError.ioError("整理临时工作目录失败：\(error.localizedDescription)")
        }

        lock.lock()
        state.currentURL = hiddenURL
        lock.unlock()
        return hiddenURL
    }

    /// Promotes a same-volume hidden staging directory to a visible user directory without ever overwriting
    /// an existing file, symlink, or empty directory (`RENAME_EXCL`). Restores standard directory mode (`0755`).
    /// When `allowAutoRename` is false and `<parent>/<name>` already exists, returns `nil` so the caller
    /// can delegate conflict handling to `StagingMover`.
    public func promoteHiddenToVisible(
        named name: String,
        collisionNaming: CollisionNaming,
        allowAutoRename: Bool
    ) throws -> URL? {
        lock.lock()
        guard !state.isCommitted, !state.isCleanedUp else {
            let url = state.currentURL
            lock.unlock()
            return url
        }
        let oldURL = state.currentURL
        lock.unlock()

        let primaryURL = parentDirectory.appendingPathComponent(name, isDirectory: true)
        if try exclusiveRename(from: oldURL, to: primaryURL) {
            _ = Darwin.chmod(primaryURL.path, 0o755)
            lock.lock()
            state.currentURL = primaryURL
            lock.unlock()
            return primaryURL
        }

        guard allowAutoRename else {
            return nil
        }

        var index = collisionNaming.startingIndex
        let maxAttempts = 10_000
        for _ in 0..<maxAttempts {
            let candidateName = CollisionNamer.candidateName(
                filename: name,
                index: index,
                style: collisionNaming,
                isDirectory: true
            )
            let candidateURL = parentDirectory.appendingPathComponent(candidateName, isDirectory: true)
            if try exclusiveRename(from: oldURL, to: candidateURL) {
                _ = Darwin.chmod(candidateURL.path, 0o755)
                lock.lock()
                state.currentURL = candidateURL
                lock.unlock()
                return candidateURL
            }
            index += 1
        }

        throw ArchiveError.ioError("无法在目标目录「\(parentDirectory.lastPathComponent)」生成唯一目标文件夹。")
    }

    /// Performs an APFS/HFS+ case-only rename in the same parent directory (e.g. `foo` -> `FOO`).
    public func renameCaseOnly(to exactName: String) {
        lock.lock()
        guard !state.isCommitted, !state.isCleanedUp else {
            lock.unlock()
            return
        }
        let oldURL = state.currentURL
        lock.unlock()

        guard oldURL.lastPathComponent != exactName,
              oldURL.lastPathComponent.caseInsensitiveCompare(exactName) == .orderedSame else {
            return
        }

        let targetURL = parentDirectory.appendingPathComponent(exactName, isDirectory: true)
        if Darwin.rename(oldURL.path, targetURL.path) == 0 {
            lock.lock()
            state.currentURL = targetURL
            lock.unlock()
        }
    }

    /// Marks the work directory as finalized and unregisters it from termination cleanup.
    @discardableResult
    public func commit() -> URL {
        lock.lock()
        state.isCommitted = true
        let finalURL = state.currentURL
        lock.unlock()

        registry.unregister(self)
        return finalURL
    }

    /// Force-deletes an uncommitted work directory (including `0555`/`0444` read-only subdirectories).
    /// Only if deletion still fails on a non-safety failure of a visible directory does it propagate
    /// quarantine and fall back to a unique `<stem>（未完成）` rename.
    public func cleanup(
        allowIncompleteFallback: Bool = false,
        quarantineSources: [URL] = []
    ) {
        lock.lock()
        if state.isCommitted || state.isCleanedUp {
            lock.unlock()
            return
        }
        state.isCleanedUp = true
        let urlToRemove = state.currentURL
        lock.unlock()

        registry.unregister(self)

        if SafeDirectoryRemover.forceRemoveItem(at: urlToRemove) {
            return
        }

        guard allowIncompleteFallback, !isHiddenStaging else {
            return
        }

        // Propagate quarantine before leaving any fallback incomplete folder on disk
        if !quarantineSources.isEmpty {
            QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [urlToRemove])
        }

        let baseIncomplete = "\(stemName)（未完成）"
        let primaryFallback = parentDirectory.appendingPathComponent(baseIncomplete, isDirectory: true)
        if (try? exclusiveRename(from: urlToRemove, to: primaryFallback)) == true {
            return
        }

        for index in 2..<1000 {
            let candidateName = CollisionNamer.candidateName(
                filename: baseIncomplete,
                index: index,
                style: .spaceIndex,
                isDirectory: true
            )
            let candidateURL = parentDirectory.appendingPathComponent(candidateName, isDirectory: true)
            if (try? exclusiveRename(from: urlToRemove, to: candidateURL)) == true {
                return
            }
        }
    }

    /// Termination cleanup invoked by `ActiveExtractWorkDirRegistry.cleanupAll()` (never renames to incomplete).
    public func forceCleanupForTermination() {
        cleanup(allowIncompleteFallback: false, quarantineSources: [])
    }

    deinit {
        cleanup(allowIncompleteFallback: false, quarantineSources: [])
    }

    private func exclusiveRename(from src: URL, to dst: URL) throws -> Bool {
        if Darwin.renamex_np(src.path, dst.path, UInt32(RENAME_EXCL)) == 0 {
            return true
        }
        let err = errno
        if err == EEXIST {
            return false
        }
        if err == ENOTSUP || err == ENOSYS || err == EINVAL {
            // Fallback for filesystems that do not support RENAME_EXCL (e.g. certain network/FAT volumes)
            var st = stat()
            if Darwin.lstat(dst.path, &st) == 0 {
                return false
            }
            if Darwin.rename(src.path, dst.path) == 0 {
                return true
            }
            if errno == EEXIST || errno == ENOTEMPTY {
                return false
            }
            throw ArchiveError.ioError("重命名工作目录失败：\(String(cString: strerror(errno)))")
        }
        throw ArchiveError.ioError("重命名工作目录失败：\(String(cString: strerror(err)))")
    }

    private static func isFileExistsError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EEXIST) {
            return true
        }
        return false
    }

    private static func mapDirectoryCreationError(_ error: NSError, directory: URL) -> ArchiveError {
        let posixCode: Int32? = {
            if error.domain == NSPOSIXErrorDomain {
                return Int32(error.code)
            }
            if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain {
                return Int32(underlying.code)
            }
            if error.domain == NSCocoaErrorDomain {
                switch error.code {
                case NSFileWriteNoPermissionError:
                    return EACCES
                case NSFileWriteVolumeReadOnlyError:
                    return EROFS
                default:
                    break
                }
            }
            return nil
        }()

        if let code = posixCode {
            switch code {
            case EACCES, EPERM:
                return .ioError("无法在目标目录「\(directory.lastPathComponent)」创建文件夹（权限不足或受系统隐私保护限制），请检查权限或选择其他解压位置。")
            case EROFS:
                return .ioError("目标目录「\(directory.lastPathComponent)」位于只读卷，无法写入，请选择其他解压位置。")
            default:
                break
            }
        }

        return .ioError("无法在目标目录「\(directory.lastPathComponent)」创建工作文件夹：\(error.localizedDescription)")
    }
}
