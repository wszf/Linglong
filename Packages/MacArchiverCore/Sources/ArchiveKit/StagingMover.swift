import Foundation
import Darwin
import Domain

public struct ExtractionConflict: Sendable, Equatable {
    public let relativePath: String
    public let destinationURL: URL

    public init(relativePath: String, destinationURL: URL) {
        self.relativePath = relativePath
        self.destinationURL = destinationURL
    }
}

public enum ConflictAction: Sendable, Equatable {
    case overwrite
    case skip
    case autoRename
    case cancel
}

public struct ConflictResolution: Sendable, Equatable {
    public let action: ConflictAction
    public let applyToAll: Bool

    public init(action: ConflictAction, applyToAll: Bool = false) {
        self.action = action
        self.applyToAll = applyToAll
    }
}

public typealias ConflictHandler = @Sendable (ExtractionConflict) async -> ConflictResolution

/// Verifies extracted contents inside private staging via `lstat` + `readlink` (never following symlinks),
/// then safely moves items into the destination directory according to `OverwritePolicy`.
public struct StagingMover: Sendable {
    public init() {}

    /// Recursively walks `stagingRoot` with `lstat` / `readlink`, guaranteeing no symlink escapes `stagingRoot`.
    public func verifyStagingTree(at stagingRoot: URL) throws {
        let canonicalRoot = stagingRoot.resolvingSymlinksInPath().standardizedFileURL
        try walkAndVerify(directory: canonicalRoot, root: canonicalRoot, relativePrefix: "")
    }

    private func walkAndVerify(directory: URL, root: URL, relativePrefix: String) throws {
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        } catch {
            throw ArchiveError.ioError("读取暂存目录失败：\(error.localizedDescription)")
        }

        for name in entries {
            let itemURL = directory.appendingPathComponent(name)
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"

            var st = stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else {
                throw ArchiveError.ioError("lstat 校验失败：\(relPath)")
            }

            let fileType = st.st_mode & S_IFMT
            if fileType == S_IFLNK {
                let target = try readSymlinkTarget(at: itemURL.path)
                try verifyResolvedSymlink(
                    relativePath: relPath,
                    symlinkURL: itemURL,
                    target: target,
                    root: root
                )
            } else if fileType == S_IFDIR {
                try walkAndVerify(directory: itemURL, root: root, relativePrefix: relPath)
            } else if fileType == S_IFREG {
                // Regular file inside staging is safe
                continue
            } else {
                // Disallow special device files / FIFOs from archives
                throw ArchiveError.unsafePath(path: relPath, reason: "禁止解压特殊设备或管道文件")
            }
        }
    }

    private func readSymlinkTarget(at path: String) throws -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let len = Darwin.readlink(path, &buf, Int(PATH_MAX))
        guard len >= 0 else {
            throw ArchiveError.ioError("readlink 失败：\(path)")
        }
        let bytes = buf.prefix(len).map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private func verifyResolvedSymlink(
        relativePath: String,
        symlinkURL: URL,
        target: String,
        root: URL
    ) throws {
        if target.hasPrefix("/") {
            throw ArchiveError.unsafePath(path: relativePath, reason: "暂存区符号链接指向绝对路径「\(target)」")
        }

        // Resolve lexically from symlink's parent and ensure it stays inside `root`.
        let parentURL = symlinkURL.deletingLastPathComponent()
        let resolvedLexical = parentURL.appendingPathComponent(target).standardizedFileURL
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if resolvedLexical.path != root.path && !resolvedLexical.path.hasPrefix(rootPath) {
            throw ArchiveError.unsafePath(path: relativePath, reason: "暂存区符号链接「\(target)」指向解压根目录之外")
        }

        // Also check realpath if target already exists inside staging
        let realResolved = symlinkURL.resolvingSymlinksInPath().standardizedFileURL
        if realResolved.path != root.path && !realResolved.path.hasPrefix(rootPath) {
            throw ArchiveError.unsafePath(path: relativePath, reason: "暂存区符号链接实际解析目标越出解压根目录")
        }
    }

    /// Move verified items from `stagingRoot` into `destinationRoot`, respecting `overwritePolicy`
    /// and never following pre-existing symlinks on the destination side.
    public func moveVerifiedTree(
        from stagingRoot: URL,
        to destinationRoot: URL,
        overwritePolicy: OverwritePolicy,
        conflictHandler: ConflictHandler?
    ) async throws -> Int {
        let fm = FileManager.default
        if !fm.fileExists(atPath: destinationRoot.path) {
            try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        }

        var stickyPolicy = overwritePolicy
        var movedCount = 0

        try await mergeDirectory(
            sourceDir: stagingRoot,
            destDir: destinationRoot,
            relativePrefix: "",
            stickyPolicy: &stickyPolicy,
            conflictHandler: conflictHandler,
            movedCount: &movedCount
        )

        return movedCount
    }

    private func mergeDirectory(
        sourceDir: URL,
        destDir: URL,
        relativePrefix: String,
        stickyPolicy: inout OverwritePolicy,
        conflictHandler: ConflictHandler?,
        movedCount: inout Int
    ) async throws {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: sourceDir.path).sorted()

        for name in names {
            try Task.checkCancellation()

            let srcURL = sourceDir.appendingPathComponent(name)
            let dstURL = destDir.appendingPathComponent(name)
            let relPath = relativePrefix.isEmpty ? name : "\(relativePrefix)/\(name)"

            var srcStat = stat()
            guard Darwin.lstat(srcURL.path, &srcStat) == 0 else { continue }
            let srcIsDir = (srcStat.st_mode & S_IFMT) == S_IFDIR

            var dstStat = stat()
            let dstExists = (Darwin.lstat(dstURL.path, &dstStat) == 0)

            if dstExists {
                let dstType = dstStat.st_mode & S_IFMT

                // Never follow a pre-existing symlink on the destination side!
                if dstType == S_IFLNK {
                    if srcIsDir {
                        throw ArchiveError.unsafePath(
                            path: relPath,
                            reason: "目标位置已存在同名符号链接，拒绝经其写入目录"
                        )
                    }
                }

                // Both are real directories -> merge recursively
                if srcIsDir && dstType == S_IFDIR {
                    try await mergeDirectory(
                        sourceDir: srcURL,
                        destDir: dstURL,
                        relativePrefix: relPath,
                        stickyPolicy: &stickyPolicy,
                        conflictHandler: conflictHandler,
                        movedCount: &movedCount
                    )
                    continue
                }

                // Conflict resolution
                let action: ConflictAction
                switch stickyPolicy {
                case .overwriteAll:
                    action = .overwrite
                case .skip:
                    action = .skip
                case .autoRename:
                    action = .autoRename
                case .ask:
                    if let conflictHandler {
                        let resolution = await conflictHandler(
                            ExtractionConflict(relativePath: relPath, destinationURL: dstURL)
                        )
                        if resolution.applyToAll {
                            switch resolution.action {
                            case .overwrite: stickyPolicy = .overwriteAll
                            case .skip: stickyPolicy = .skip
                            case .autoRename: stickyPolicy = .autoRename
                            case .cancel: break
                            }
                        }
                        action = resolution.action
                    } else {
                        action = .autoRename
                    }
                }

                switch action {
                case .cancel:
                    throw ArchiveError.cancelled
                case .skip:
                    continue
                case .overwrite:
                    try removeDestinationSafely(at: dstURL, isSymlink: dstType == S_IFLNK)
                    try moveOrCopyItem(from: srcURL, to: dstURL)
                    movedCount += 1
                case .autoRename:
                    let uniqueURL = makeUniqueDestinationURL(for: dstURL)
                    try moveOrCopyItem(from: srcURL, to: uniqueURL)
                    movedCount += 1
                }
            } else {
                try moveOrCopyItem(from: srcURL, to: dstURL)
                movedCount += 1
            }
        }
    }

    private func removeDestinationSafely(at url: URL, isSymlink: Bool) throws {
        if isSymlink {
            // Unlink the symlink itself without touching its target
            guard Darwin.unlink(url.path) == 0 else {
                throw ArchiveError.ioError("无法替换目标符号链接：\(url.lastPathComponent)")
            }
        } else {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func moveOrCopyItem(from srcURL: URL, to dstURL: URL) throws {
        let fm = FileManager.default
        do {
            try fm.moveItem(at: srcURL, to: dstURL)
        } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(EXDEV) {
            try fm.copyItem(at: srcURL, to: dstURL)
            try? fm.removeItem(at: srcURL)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain {
            // Cross-volume move on macOS may wrap EXDEV in CocoaError
            if let underlying = err.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EXDEV) {
                try fm.copyItem(at: srcURL, to: dstURL)
                try? fm.removeItem(at: srcURL)
            } else {
                throw ArchiveError.ioError("移动文件「\(srcURL.lastPathComponent)」失败：\(err.localizedDescription)")
            }
        }
    }

    public func makeUniqueDestinationURL(for original: URL) -> URL {
        let dir = original.deletingLastPathComponent()
        let filename = original.lastPathComponent
        let ext = original.pathExtension
        let stem: String
        if !ext.isEmpty && filename.count > ext.count + 1 {
            stem = String(filename.dropLast(ext.count + 1))
        } else {
            stem = filename
        }

        var index = 1
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = dir.appendingPathComponent(candidateName)
            var st = stat()
            if Darwin.lstat(candidate.path, &st) != 0 {
                return candidate
            }
            index += 1
        }
    }
}
