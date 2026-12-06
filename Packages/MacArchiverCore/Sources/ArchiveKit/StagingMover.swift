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

public struct MoveOutcome: Sendable, Equatable {
    public let movedItemCount: Int
    public let skippedItemCount: Int
    public let landedTopLevelURLs: [URL]

    public init(movedItemCount: Int, skippedItemCount: Int, landedTopLevelURLs: [URL]) {
        self.movedItemCount = movedItemCount
        self.skippedItemCount = skippedItemCount
        self.landedTopLevelURLs = landedTopLevelURLs
    }
}

public enum UnsafeSymlinkAction: Sendable, Equatable {
    /// Rejects the entire extraction by throwing `ArchiveError.unsafePath`.
    case reject
    /// Removes offending symlinks via `unlink(2)` and reports warnings while allowing extraction to succeed.
    case removeAndWarn
}

/// Verifies extracted contents inside staging via `lstat` + `readlink` (never following symlinks),
/// then safely moves items into the destination directory according to `OverwritePolicy`.
public struct StagingMover: Sendable {
    /// Forces the cross-volume `copyItem` + metadata-restoration fallback path (primarily for deterministic D10 unit tests).
    public let forceCopyFallback: Bool

    public init(forceCopyFallback: Bool = false) {
        self.forceCopyFallback = forceCopyFallback
    }

    /// Recursively walks `stagingRoot` with `lstat` / `readlink`, guaranteeing no symlink escapes `stagingRoot`.
    /// Rejects any escaping symlink by throwing `ArchiveError.unsafePath`.
    public func verifyStagingTree(at stagingRoot: URL) throws {
        _ = try verifyAndSanitizeStagingTree(at: stagingRoot, onUnsafeSymlink: .reject)
    }

    /// Recursively walks `stagingRoot` with `lstat` / `readlink` and full chained symlink resolution.
    /// - Valid intra-root chained symlinks (such as macOS `.framework` `Versions/Current -> A` chains) are preserved.
    /// - Special device files / FIFOs ALWAYS throw `ArchiveError.unsafePath`.
    /// - Escaping or cyclic symlinks either throw (`.reject`) or are unlinked and returned as warnings (`.removeAndWarn`).
    @discardableResult
    public func verifyAndSanitizeStagingTree(
        at stagingRoot: URL,
        onUnsafeSymlink: UnsafeSymlinkAction
    ) throws -> [String] {
        let canonicalRoot = stagingRoot.resolvingSymlinksInPath().standardizedFileURL
        var unsafeSymlinks: [(url: URL, relativePath: String, reason: String)] = []

        try walkAndInspect(
            directory: canonicalRoot,
            root: canonicalRoot,
            relativePrefix: "",
            unsafeSymlinks: &unsafeSymlinks
        )

        guard !unsafeSymlinks.isEmpty else {
            return []
        }

        switch onUnsafeSymlink {
        case .reject:
            let first = unsafeSymlinks[0]
            throw ArchiveError.unsafePath(path: first.relativePath, reason: first.reason)

        case .removeAndWarn:
            var warnings: [String] = []
            warnings.reserveCapacity(unsafeSymlinks.count)
            for item in unsafeSymlinks {
                try unlinkSymlinkInPotentiallyReadOnlyParent(at: item.url, relativePath: item.relativePath)
                warnings.append("已移除越出解压根目录的符号链接「\(item.relativePath)」：\(item.reason)")
            }
            return warnings
        }
    }

    /// Locates an item extracted by 7zz inside `stagingRoot` using `rawPath`.
    /// First tries `/` path components preserving literal `\` (how 7zz 26.05 extracts Shift-JIS/GBK `0x5C` names on APFS),
    /// then falls back to splitting on both `/` and `\` in case 7zz treated `0x5C` as a directory separator.
    public func locateRawStagedItem(in stagingRoot: URL, rawPath: String) -> URL? {
        let trimmedSlash = rawPath.hasSuffix("/") ? String(rawPath.dropLast()) : rawPath
        let slashParts = trimmedSlash.split(separator: "/", omittingEmptySubsequences: true)
        if !slashParts.isEmpty {
            let direct = slashParts.reduce(stagingRoot) { $0.appendingPathComponent(String($1)) }
            var st = stat()
            if Darwin.lstat(direct.path, &st) == 0 {
                return direct
            }
        }

        let unified = ArchiveEntry.normalizePath(rawPath)
        let unifiedParts = unified.split(separator: "/", omittingEmptySubsequences: true)
        if !unifiedParts.isEmpty {
            let splitURL = unifiedParts.reduce(stagingRoot) { $0.appendingPathComponent(String($1)) }
            var st = stat()
            if Darwin.lstat(splitURL.path, &st) == 0 {
                return splitURL
            }
        }
        return nil
    }

    /// Remaps verified extracted items from `<rawStagingRoot>/<rawPath>` into `<remappedRoot>/<decodedPath>`
    /// (handling GBK/Shift-JIS/Big5 re-decoded paths and `0x5C` trail-byte artifacts), cleans up empty leftover
    /// directories in `rawStagingRoot`, and re-verifies `remappedRoot` with `verifyAndSanitizeStagingTree`.
    @discardableResult
    public func remapVerifiedStagingTree(
        from rawStagingRoot: URL,
        to remappedRoot: URL,
        entries: [ArchiveEntry],
        onUnsafeSymlink: UnsafeSymlinkAction = .reject
    ) throws -> [String] {
        let fm = FileManager.default
        if !fm.fileExists(atPath: remappedRoot.path) {
            try fm.createDirectory(at: remappedRoot, withIntermediateDirectories: true)
        }

        let nonSynthetic = entries.filter { !$0.isSynthetic }
        let fileEntries = nonSynthetic.filter { !$0.isDirectory }
        let dirEntries = nonSynthetic.filter { $0.isDirectory }

        // 1. Move files and symlinks from their raw 7zz staging path to their decoded path
        for entry in fileEntries {
            guard let srcURL = locateRawStagedItem(in: rawStagingRoot, rawPath: entry.rawPath) else {
                continue
            }
            let dstParts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            guard !dstParts.isEmpty else { continue }
            let dstURL = dstParts.reduce(remappedRoot) { $0.appendingPathComponent(String($1)) }
            let dstParent = dstURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: dstParent.path) {
                try fm.createDirectory(at: dstParent, withIntermediateDirectories: true)
            }
            var dstStat = stat()
            if Darwin.lstat(dstURL.path, &dstStat) == 0 {
                let isLink = (dstStat.st_mode & S_IFMT) == S_IFLNK
                try removeDestinationSafely(at: dstURL, isSymlink: isLink)
            }
            try moveOrCopyItem(from: srcURL, to: dstURL)
        }

        // 2. Materialize explicit directory entries (preserving empty directories)
        for dir in dirEntries {
            let dstParts = dir.path.split(separator: "/", omittingEmptySubsequences: true)
            guard !dstParts.isEmpty else { continue }
            let dstURL = dstParts.reduce(remappedRoot) { $0.appendingPathComponent(String($1)) }
            if !fm.fileExists(atPath: dstURL.path) {
                try fm.createDirectory(at: dstURL, withIntermediateDirectories: true)
            }
        }

        // 3. Clean up any empty directories left behind in rawStagingRoot (e.g. from 0x5C split paths)
        pruneEmptyDirectories(under: rawStagingRoot)

        // 4. Re-verify the remapped tree with lstat/readlink before anything reaches user destination
        return try verifyAndSanitizeStagingTree(at: remappedRoot, onUnsafeSymlink: onUnsafeSymlink)
    }

    private func pruneEmptyDirectories(under directory: URL) {
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for child in children {
            let childURL = directory.appendingPathComponent(child)
            var st = stat()
            guard Darwin.lstat(childURL.path, &st) == 0,
                  (st.st_mode & S_IFMT) == S_IFDIR else {
                continue
            }
            pruneEmptyDirectories(under: childURL)
            if let remaining = try? fm.contentsOfDirectory(atPath: childURL.path), remaining.isEmpty {
                try? fm.removeItem(at: childURL)
            }
        }
    }

    private func walkAndInspect(
        directory: URL,
        root: URL,
        relativePrefix: String,
        unsafeSymlinks: inout [(url: URL, relativePath: String, reason: String)]
    ) throws {
        let entries: [String]
        do {
            entries = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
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
                if let failureReason = try validateSymlinkChain(
                    relativePath: relPath,
                    symlinkURL: itemURL,
                    target: target,
                    root: root
                ) {
                    unsafeSymlinks.append((url: itemURL, relativePath: relPath, reason: failureReason))
                }
            } else if fileType == S_IFDIR {
                try walkAndInspect(
                    directory: itemURL,
                    root: root,
                    relativePrefix: relPath,
                    unsafeSymlinks: &unsafeSymlinks
                )
            } else if fileType == S_IFREG {
                // Regular file inside staging is safe
                continue
            } else {
                // Disallow special device files / FIFOs from archives unconditionally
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

    /// Validates a symlink both lexically and via deterministic component-by-component chained resolution
    /// (following intermediate symlinks up to 40 hops, even when the final target does not exist).
    /// Returns `nil` if safe (strictly within `root`), or a human-readable Chinese reason if unsafe.
    private func validateSymlinkChain(
        relativePath: String,
        symlinkURL: URL,
        target: String,
        root: URL
    ) throws -> String? {
        if target.isEmpty {
            return "符号链接目标为空"
        }
        if target.contains("\0") {
            return "符号链接目标包含非法空字节"
        }
        if target.hasPrefix("/") || target.hasPrefix("\\") {
            return "符号链接指向绝对路径「\(target)」"
        }
        if target.count >= 2 {
            let chars = Array(target)
            if chars[0].isASCII && chars[0].isLetter && chars[1] == ":" {
                return "符号链接指向含盘符路径「\(target)」"
            }
        }

        let parentComponents = relativePath
            .split(separator: "/", omittingEmptySubsequences: true)
            .dropLast()
            .map(String.init)

        // 1. Pure lexical resolution from symlink's parent directory
        var lexicalStack = parentComponents
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                if lexicalStack.isEmpty {
                    return "符号链接「\(target)」指向解压根目录之外"
                }
                lexicalStack.removeLast()
            } else {
                lexicalStack.append(String(part))
            }
        }

        // 2. Component-by-component chained symlink resolution inside `root`
        // Allows legitimate macOS framework chains (e.g. `MoleCore -> Versions/Current/MoleCore`, `Current -> A`)
        // while catching chained escapes (e.g. `a -> b/file` where `b -> ../../etc`) and cycles.
        var currentStack = parentComponents
        var pending = target.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var hops = 0
        let maxHops = 40

        while !pending.isEmpty {
            let comp = pending.removeFirst()
            if comp.isEmpty || comp == "." {
                continue
            }
            if comp == ".." {
                if currentStack.isEmpty {
                    return "符号链接「\(target)」经链式解析越出解压根目录"
                }
                currentStack.removeLast()
                continue
            }

            currentStack.append(comp)
            let candidateURL = currentStack.reduce(root) { $0.appendingPathComponent($1) }
            var st = stat()
            if Darwin.lstat(candidateURL.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK {
                hops += 1
                if hops > maxHops {
                    return "符号链接「\(target)」存在循环引用或链式层级过深"
                }
                let nextTarget = try readSymlinkTarget(at: candidateURL.path)
                if nextTarget.isEmpty || nextTarget.contains("\0") || nextTarget.hasPrefix("/") || nextTarget.hasPrefix("\\") {
                    return "符号链接「\(target)」经链式指向绝对或非法目标「\(nextTarget)」"
                }
                // Resolve `nextTarget` relative to the intermediate symlink's parent directory
                currentStack.removeLast()
                let nextParts = nextTarget.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
                pending.insert(contentsOf: nextParts, at: 0)
            }
        }

        // 3. Defense-in-depth check via OS `resolvingSymlinksInPath`
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let realResolved = symlinkURL.resolvingSymlinksInPath().standardizedFileURL
        if realResolved.path != root.path && !realResolved.path.hasPrefix(rootPath) {
            return "符号链接实际解析目标越出解压根目录"
        }

        return nil
    }

    private func unlinkSymlinkInPotentiallyReadOnlyParent(at symlinkURL: URL, relativePath: String) throws {
        if Darwin.unlink(symlinkURL.path) == 0 {
            return
        }
        let parentURL = symlinkURL.deletingLastPathComponent()
        var parentStat = stat()
        if Darwin.lstat(parentURL.path, &parentStat) == 0,
           (parentStat.st_mode & S_IFMT) == S_IFDIR {
            let originalMode = parentStat.st_mode & 0o7777
            let writableMode = originalMode | 0o700
            if writableMode != originalMode {
                _ = Darwin.chmod(parentURL.path, writableMode)
                defer { _ = Darwin.chmod(parentURL.path, originalMode) }
                if Darwin.unlink(symlinkURL.path) == 0 {
                    return
                }
            }
        }
        throw ArchiveError.unsafePath(path: relativePath, reason: "无法移除不安全的符号链接")
    }

    /// Move verified items from `stagingRoot` into `destinationRoot`, respecting `overwritePolicy`
    /// and never following pre-existing symlinks on the destination side.
    public func moveVerifiedTree(
        from stagingRoot: URL,
        to destinationRoot: URL,
        overwritePolicy: OverwritePolicy,
        collisionNaming: CollisionNaming = .parenthesized,
        conflictHandler: ConflictHandler?
    ) async throws -> Int {
        let outcome = try await moveVerifiedTreeWithOutcome(
            from: stagingRoot,
            to: destinationRoot,
            overwritePolicy: overwritePolicy,
            rootFolderPolicy: .never,
            archiveStem: nil,
            isSelectedExtraction: false,
            collisionNaming: collisionNaming,
            conflictHandler: conflictHandler
        )
        return outcome.movedItemCount
    }

    /// Smart-extraction aware staging mover (D4).
    /// Applies `rootFolderPolicy`, handles root-folder collisions per `overwritePolicy`,
    /// tracks `skippedItemCount` (for D5), and returns actual landed top-level URLs (for Finder Reveal).
    public func moveVerifiedTreeWithOutcome(
        from stagingRoot: URL,
        to destinationRoot: URL,
        overwritePolicy: OverwritePolicy,
        rootFolderPolicy: RootFolderPolicy,
        archiveStem: String?,
        isSelectedExtraction: Bool,
        collisionNaming: CollisionNaming = .parenthesized,
        conflictHandler: ConflictHandler?
    ) async throws -> MoveOutcome {
        let fm = FileManager.default
        if !fm.fileExists(atPath: destinationRoot.path) {
            try fm.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        }

        let topLevelNames = (try? fm.contentsOfDirectory(atPath: stagingRoot.path).sorted()) ?? []
        let topLevelItems: [StagedTopLevelItem] = topLevelNames.compactMap { name in
            let itemURL = stagingRoot.appendingPathComponent(name)
            var st = stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else { return nil }
            return StagedTopLevelItem(name: name, isDirectory: (st.st_mode & S_IFMT) == S_IFDIR)
        }

        var stickyPolicy = overwritePolicy
        var movedCount = 0
        var skippedCount = 0

        let effectiveStem = (archiveStem?.isEmpty == false) ? archiveStem! : "Extracted"
        let wrapInRootFolder = SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: topLevelItems,
            policy: rootFolderPolicy,
            archiveStem: effectiveStem,
            isSelectedExtraction: isSelectedExtraction
        )

        if wrapInRootFolder {
            let proposedRoot = destinationRoot.appendingPathComponent(effectiveStem, isDirectory: true)
            var existingStat = stat()
            let rootExists = (Darwin.lstat(proposedRoot.path, &existingStat) == 0)
            let actualTargetRoot: URL

            if rootExists {
                let existingType = existingStat.st_mode & S_IFMT
                let action = await resolveConflictAction(
                    relativePath: effectiveStem,
                    destinationURL: proposedRoot,
                    stickyPolicy: &stickyPolicy,
                    conflictHandler: conflictHandler
                )
                switch action {
                case .cancel:
                    throw ArchiveError.cancelled
                case .skip:
                    return MoveOutcome(movedItemCount: 0, skippedItemCount: 1, landedTopLevelURLs: [])
                case .autoRename:
                    actualTargetRoot = makeUniqueDestinationURL(
                        for: proposedRoot,
                        isDirectory: true,
                        style: collisionNaming
                    )
                    try fm.createDirectory(at: actualTargetRoot, withIntermediateDirectories: true)
                case .overwrite:
                    if existingType == S_IFDIR {
                        actualTargetRoot = proposedRoot
                    } else {
                        try removeDestinationSafely(at: proposedRoot, isSymlink: existingType == S_IFLNK)
                        try fm.createDirectory(at: proposedRoot, withIntermediateDirectories: true)
                        actualTargetRoot = proposedRoot
                    }
                }
            } else {
                try fm.createDirectory(at: proposedRoot, withIntermediateDirectories: true)
                actualTargetRoot = proposedRoot
            }

            var ignoredTopURLs: [URL] = []
            try await mergeDirectory(
                sourceDir: stagingRoot,
                destDir: actualTargetRoot,
                relativePrefix: "",
                stickyPolicy: &stickyPolicy,
                collisionNaming: collisionNaming,
                isSelectedExtraction: isSelectedExtraction,
                skipTopLevelMetadata: false,
                conflictHandler: conflictHandler,
                movedCount: &movedCount,
                skippedCount: &skippedCount,
                topLevelLandedURLs: &ignoredTopURLs,
                recordTopLevel: false
            )
            return MoveOutcome(
                movedItemCount: movedCount,
                skippedItemCount: skippedCount,
                landedTopLevelURLs: [actualTargetRoot]
            )
        } else {
            let ignoredMetadataNames: Set<String> = ["__MACOSX", ".DS_Store"]
            let hasNonMetadataTopLevel = topLevelItems.contains { !ignoredMetadataNames.contains($0.name) }
            let skipTopLevelMetadata = (rootFolderPolicy == .whenMultipleTopLevel)
                && !isSelectedExtraction
                && hasNonMetadataTopLevel

            var topLevelLanded: [URL] = []
            try await mergeDirectory(
                sourceDir: stagingRoot,
                destDir: destinationRoot,
                relativePrefix: "",
                stickyPolicy: &stickyPolicy,
                collisionNaming: collisionNaming,
                isSelectedExtraction: isSelectedExtraction,
                skipTopLevelMetadata: skipTopLevelMetadata,
                conflictHandler: conflictHandler,
                movedCount: &movedCount,
                skippedCount: &skippedCount,
                topLevelLandedURLs: &topLevelLanded,
                recordTopLevel: true
            )
            let meaningful = topLevelLanded.filter {
                $0.lastPathComponent != "__MACOSX" && $0.lastPathComponent != ".DS_Store"
            }
            return MoveOutcome(
                movedItemCount: movedCount,
                skippedItemCount: skippedCount,
                landedTopLevelURLs: meaningful.isEmpty ? topLevelLanded : meaningful
            )
        }
    }

    private func resolveConflictAction(
        relativePath: String,
        destinationURL: URL,
        stickyPolicy: inout OverwritePolicy,
        conflictHandler: ConflictHandler?
    ) async -> ConflictAction {
        switch stickyPolicy {
        case .overwriteAll:
            return .overwrite
        case .skip:
            return .skip
        case .autoRename:
            return .autoRename
        case .ask:
            if let conflictHandler {
                let resolution = await conflictHandler(
                    ExtractionConflict(relativePath: relativePath, destinationURL: destinationURL)
                )
                if resolution.applyToAll {
                    switch resolution.action {
                    case .overwrite: stickyPolicy = .overwriteAll
                    case .skip: stickyPolicy = .skip
                    case .autoRename: stickyPolicy = .autoRename
                    case .cancel: break
                    }
                }
                return resolution.action
            } else {
                return .autoRename
            }
        }
    }

    private func mergeDirectory(
        sourceDir: URL,
        destDir: URL,
        relativePrefix: String,
        stickyPolicy: inout OverwritePolicy,
        collisionNaming: CollisionNaming,
        isSelectedExtraction: Bool,
        skipTopLevelMetadata: Bool,
        conflictHandler: ConflictHandler?,
        movedCount: inout Int,
        skippedCount: inout Int,
        topLevelLandedURLs: inout [URL],
        recordTopLevel: Bool
    ) async throws {
        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: sourceDir.path).sorted()

        for name in names {
            try Task.checkCancellation()

            if recordTopLevel && skipTopLevelMetadata && (name == "__MACOSX" || name == ".DS_Store") {
                continue
            }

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

                // Both are real directories:
                // Under full-archive autoRename at top level, rename the entire directory instead of
                // merging into the user's pre-existing folder (preserving original contents, mtime, and xattrs).
                if srcIsDir && dstType == S_IFDIR {
                    if recordTopLevel && !isSelectedExtraction && stickyPolicy == .autoRename {
                        let uniqueURL = makeUniqueDestinationURL(
                            for: dstURL,
                            isDirectory: true,
                            style: collisionNaming
                        )
                        try moveOrCopyItem(from: srcURL, to: uniqueURL)
                        movedCount += 1
                        topLevelLandedURLs.append(uniqueURL)
                        continue
                    }

                    if recordTopLevel {
                        topLevelLandedURLs.append(dstURL)
                    }
                    try await mergeDirectory(
                        sourceDir: srcURL,
                        destDir: dstURL,
                        relativePrefix: relPath,
                        stickyPolicy: &stickyPolicy,
                        collisionNaming: collisionNaming,
                        isSelectedExtraction: isSelectedExtraction,
                        skipTopLevelMetadata: false,
                        conflictHandler: conflictHandler,
                        movedCount: &movedCount,
                        skippedCount: &skippedCount,
                        topLevelLandedURLs: &topLevelLandedURLs,
                        recordTopLevel: false
                    )
                    applyTimestampAndMode(from: srcStat, to: dstURL)
                    continue
                }

                // Conflict resolution
                let action = await resolveConflictAction(
                    relativePath: relPath,
                    destinationURL: dstURL,
                    stickyPolicy: &stickyPolicy,
                    conflictHandler: conflictHandler
                )

                switch action {
                case .cancel:
                    throw ArchiveError.cancelled
                case .skip:
                    skippedCount += 1
                    continue
                case .overwrite:
                    try removeDestinationSafely(at: dstURL, isSymlink: dstType == S_IFLNK)
                    try moveOrCopyItem(from: srcURL, to: dstURL)
                    movedCount += 1
                    if recordTopLevel {
                        topLevelLandedURLs.append(dstURL)
                    }
                case .autoRename:
                    let uniqueURL = makeUniqueDestinationURL(
                        for: dstURL,
                        isDirectory: srcIsDir,
                        style: collisionNaming
                    )
                    try moveOrCopyItem(from: srcURL, to: uniqueURL)
                    movedCount += 1
                    if recordTopLevel {
                        topLevelLandedURLs.append(uniqueURL)
                    }
                }
            } else {
                try moveOrCopyItem(from: srcURL, to: dstURL)
                movedCount += 1
                if recordTopLevel {
                    topLevelLandedURLs.append(dstURL)
                }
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
        if forceCopyFallback {
            try copyItemPreservingMetadata(from: srcURL, to: dstURL)
            try? FileManager.default.removeItem(at: srcURL)
            return
        }

        let fm = FileManager.default
        do {
            try fm.moveItem(at: srcURL, to: dstURL)
        } catch let err as NSError where err.domain == NSPOSIXErrorDomain && err.code == Int(EXDEV) {
            try copyItemPreservingMetadata(from: srcURL, to: dstURL)
            try? fm.removeItem(at: srcURL)
        } catch let err as NSError where err.domain == NSCocoaErrorDomain {
            // Cross-volume move on macOS may wrap EXDEV in CocoaError
            if let underlying = err.userInfo[NSUnderlyingErrorKey] as? NSError,
               underlying.domain == NSPOSIXErrorDomain && underlying.code == Int(EXDEV) {
                try copyItemPreservingMetadata(from: srcURL, to: dstURL)
                try? fm.removeItem(at: srcURL)
            } else {
                throw ArchiveError.ioError("移动文件「\(srcURL.lastPathComponent)」失败：\(err.localizedDescription)")
            }
        }
    }

    /// Cross-volume copy fallback that explicitly restores `mtime` and Unix permissions (and preserves quarantine xattr)
    /// across regular files and directory subtrees without following symlinks (D10).
    private func copyItemPreservingMetadata(from srcURL: URL, to dstURL: URL) throws {
        let snapshot = captureMetadataTree(at: srcURL)
        try FileManager.default.copyItem(at: srcURL, to: dstURL)
        restoreMetadataTree(snapshot, onto: dstURL)
    }

    private struct MetadataNode {
        let relativePath: String
        let mtimeSpec: timespec
        let posixMode: mode_t
        let isDirectory: Bool
    }

    private func captureMetadataTree(at rootURL: URL) -> [MetadataNode] {
        var result: [MetadataNode] = []

        func walk(_ url: URL, rel: String) {
            var st = stat()
            guard Darwin.lstat(url.path, &st) == 0 else { return }
            let fileType = st.st_mode & S_IFMT
            guard fileType == S_IFREG || fileType == S_IFDIR else { return }

            if fileType == S_IFDIR {
                if let children = try? FileManager.default.contentsOfDirectory(atPath: url.path) {
                    for child in children {
                        let childRel = rel.isEmpty ? child : "\(rel)/\(child)"
                        walk(url.appendingPathComponent(child), rel: childRel)
                    }
                }
            }
            // Post-order so directories have their mtimes restored AFTER their children are touched
            result.append(MetadataNode(
                relativePath: rel,
                mtimeSpec: st.st_mtimespec,
                posixMode: st.st_mode & 0o7777,
                isDirectory: fileType == S_IFDIR
            ))
        }

        walk(rootURL, rel: "")
        return result
    }

    private func restoreMetadataTree(_ nodes: [MetadataNode], onto rootURL: URL) {
        for node in nodes {
            let targetURL = node.relativePath.isEmpty
                ? rootURL
                : rootURL.appendingPathComponent(node.relativePath)

            var st = stat()
            guard Darwin.lstat(targetURL.path, &st) == 0 else { continue }
            let fileType = st.st_mode & S_IFMT
            guard fileType == S_IFREG || fileType == S_IFDIR else { continue }

            // Restore mtime without following symlinks
            var times = [node.mtimeSpec, node.mtimeSpec]
            _ = Darwin.utimensat(AT_FDCWD, targetURL.path, &times, AT_SYMLINK_NOFOLLOW)
            // Restore POSIX permissions if non-zero (keep owner readable/writable on dirs during walk)
            if node.posixMode != 0 {
                _ = Darwin.chmod(targetURL.path, node.posixMode)
            }
        }
    }

    private func applyTimestampAndMode(from srcStat: stat, to dstURL: URL) {
        var dstStat = stat()
        guard Darwin.lstat(dstURL.path, &dstStat) == 0 else { return }
        let fileType = dstStat.st_mode & S_IFMT
        guard fileType == S_IFREG || fileType == S_IFDIR else { return }

        var times = [srcStat.st_mtimespec, srcStat.st_mtimespec]
        _ = Darwin.utimensat(AT_FDCWD, dstURL.path, &times, AT_SYMLINK_NOFOLLOW)
    }

    public func makeUniqueDestinationURL(
        for original: URL,
        isDirectory: Bool = false,
        style: CollisionNaming = .parenthesized
    ) -> URL {
        let dir = original.deletingLastPathComponent()
        let filename = original.lastPathComponent

        var index = style.startingIndex
        while true {
            let candidateName = CollisionNamer.candidateName(
                filename: filename,
                index: index,
                style: style,
                isDirectory: isDirectory
            )
            let candidate = dir.appendingPathComponent(candidateName)
            var st = stat()
            if Darwin.lstat(candidate.path, &st) != 0 {
                return candidate
            }
            index += 1
        }
    }
}
