import Foundation
import Darwin
import Domain
import EngineHost

/// Controls where `SevenZipEngine.extract` places its extraction work directory.
public enum ExtractStagingMode: Sendable, Equatable {
    /// Extracts directly into a same-volume visible work directory inside `destinationURL`
    /// (falling back to a same-volume `0700` hidden staging directory only for archives with
    /// unknown-target symlinks/hardlinks or legacy codepage filename remapping).
    case sameVolumeVisible
    /// Internal mode (e.g. per-entry multi-password extraction) using a same-volume `0700` hidden directory
    /// inside `destinationURL` without creating nested visible folders or touching `/var/folders`.
    case sameVolumeHidden
}

public struct ExtractRequest: Sendable {
    public let archiveURL: URL
    public let listing: ArchiveListing?
    /// Nil = extract all entries. Non-nil = extract only selected paths (preserving archive-internal relative hierarchy).
    public let selectedEntryPaths: Set<String>?
    public let destinationURL: URL
    public let overwritePolicy: OverwritePolicy
    /// Smart extraction root-folder policy (D4). Defaults to `.never` for direct engine callers; UI & D6 default to `.whenMultipleTopLevel`.
    public let rootFolderPolicy: RootFolderPolicy
    public let collisionNaming: CollisionNaming
    public let password: String?
    public let stagingMode: ExtractStagingMode
    /// Optional observer invoked immediately after the extraction work directory is created on disk (before `7zz` starts writing).
    public let onWorkDirectoryCreated: (@Sendable (URL) -> Void)?

    public init(
        archiveURL: URL,
        listing: ArchiveListing? = nil,
        selectedEntryPaths: Set<String>? = nil,
        destinationURL: URL,
        overwritePolicy: OverwritePolicy = .ask,
        rootFolderPolicy: RootFolderPolicy = .never,
        collisionNaming: CollisionNaming = .parenthesized,
        password: String? = nil,
        stagingMode: ExtractStagingMode = .sameVolumeVisible,
        onWorkDirectoryCreated: (@Sendable (URL) -> Void)? = nil
    ) {
        self.archiveURL = archiveURL
        self.listing = listing
        self.selectedEntryPaths = selectedEntryPaths
        self.destinationURL = destinationURL
        self.overwritePolicy = overwritePolicy
        self.rootFolderPolicy = rootFolderPolicy
        self.collisionNaming = collisionNaming
        self.password = password
        self.stagingMode = stagingMode
        self.onWorkDirectoryCreated = onWorkDirectoryCreated
    }

    /// Returns a copy preserving all configuration fields (including `collisionNaming`, `rootFolderPolicy`,
    /// `stagingMode`, and `onWorkDirectoryCreated`) while updating password and optional overrides.
    public func with(
        password: String?,
        listing: ArchiveListing? = nil,
        selectedEntryPaths: Set<String>? = nil,
        destinationURL: URL? = nil,
        overwritePolicy: OverwritePolicy? = nil,
        rootFolderPolicy: RootFolderPolicy? = nil,
        stagingMode: ExtractStagingMode? = nil
    ) -> ExtractRequest {
        ExtractRequest(
            archiveURL: archiveURL,
            listing: listing ?? self.listing,
            selectedEntryPaths: selectedEntryPaths ?? self.selectedEntryPaths,
            destinationURL: destinationURL ?? self.destinationURL,
            overwritePolicy: overwritePolicy ?? self.overwritePolicy,
            rootFolderPolicy: rootFolderPolicy ?? self.rootFolderPolicy,
            collisionNaming: collisionNaming,
            password: password,
            stagingMode: stagingMode ?? self.stagingMode,
            onWorkDirectoryCreated: onWorkDirectoryCreated
        )
    }
}

extension SevenZipEngine {
    public func extract(
        request: ExtractRequest,
        conflictHandler: ConflictHandler? = nil,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> ExtractResult {
        try Task.checkCancellation()

        // 0. Resolve & validate multi-volume set BEFORE listing or creating work directory (D2)
        let volumeSet = try resolveAndValidateVolumeSet(for: request.archiveURL)
        let entryURL = volumeSet.entryVolumeURL

        // 1. Ensure we have a full listing for PathGuard static pre-check & disk space check
        let listing: ArchiveListing
        if let provided = request.listing, !provided.requiresPasswordToList {
            listing = provided
        } else {
            let fetched = try await list(url: entryURL, password: request.password)
            if fetched.requiresPasswordToList {
                throw ArchiveError.passwordRequired(entryPath: nil)
            }
            listing = fetched
        }

        // 2. PathGuard Pass 1 (raw 7zz paths) & Pass 2 (decoded paths) BEFORE creating any directory on disk
        let pathGuard = PathGuard()
        try pathGuard.validateRawPaths(entries: listing.entries, allowLinks: true)

        let targetEntries = resolveSelectedEntries(in: listing, selectedPaths: request.selectedEntryPaths)
        try pathGuard.validateDecodedPaths(entries: targetEntries, allowLinks: true)

        // 2.5 Fast encrypted-entry pre-check BEFORE creating any visible folder (prevents Finder folder flash)
        if request.password == nil, let firstEncrypted = targetEntries.first(where: \.encrypted) {
            throw ArchiveError.passwordRequired(entryPath: firstEncrypted.path)
        }

        // 3. Determine required uncompressed bytes & check available disk space on destination volume
        let requiredBytes = targetEntries.reduce(UInt64(0)) { acc, entry in
            entry.isDirectory ? acc : (acc &+ entry.uncompressedSize)
        }
        try checkAvailableDiskSpace(requiredBytes: requiredBytes, at: request.destinationURL)

        let archiveStem = ArchiveStemExtractor.stem(for: entryURL)
        let quarantineSources = volumeSet.volumeURLs.isEmpty ? [entryURL] : volumeSet.volumeURLs
        let sourceQuarantineData = QuarantinePropagator.readQuarantine(fromAnyOf: quarantineSources)
        let mover = StagingMover()

        // Archives with unknown-target links (e.g. ZIP/7z symlinks where `list` omits target) use a
        // same-volume 0700 hidden directory so unverified links are never exposed in Finder while still
        // avoiding `/var/folders` and cross-volume copies.
        let hasUnknownLinkTargets = targetEntries.contains { entry in
            (entry.isSymbolicLink && entry.symbolicLinkTarget == nil)
                || (entry.isHardLink && entry.hardLinkTarget == nil)
        }

        var allWarnings: [String] = []
        let workDir: ExtractWorkDirectory

        if listing.hasEncodedPathRemapping {
            // Extract raw legacy-encoded paths into a same-volume 0700 hidden dir, verify, then remap on-volume.
            let rawDir = try ExtractWorkDirectory.createHiddenSameVolume(
                in: request.destinationURL,
                prefix: "raw",
                stem: archiveStem
            )
            defer { rawDir.cleanup() }

            let extractedWarnings = try await extractIntoStaging(
                archiveURL: entryURL,
                listing: listing,
                targetEntries: request.selectedEntryPaths == nil ? nil : targetEntries,
                stagingURL: rawDir.currentURL,
                password: request.password,
                isMultiVolume: volumeSet.isMultiVolume || listing.isMultiVolume,
                progress: progress
            )
            allWarnings.append(contentsOf: extractedWarnings)

            try Task.checkCancellation()

            let rawLinkWarnings = try mover.verifyAndSanitizeStagingTree(
                at: rawDir.currentURL,
                onUnsafeSymlink: .removeAndWarn
            )
            allWarnings.append(contentsOf: rawLinkWarnings)

            if request.stagingMode == .sameVolumeHidden {
                workDir = try ExtractWorkDirectory.createHiddenSameVolume(
                    in: request.destinationURL,
                    prefix: "remap",
                    stem: archiveStem
                )
            } else {
                workDir = try ExtractWorkDirectory.createVisible(
                    in: request.destinationURL,
                    stem: archiveStem,
                    collisionNaming: request.collisionNaming
                )
            }
            if let sourceQuarantineData {
                _ = QuarantinePropagator.writeQuarantine(sourceQuarantineData, toSingleItemAt: workDir.currentURL)
            }
            request.onWorkDirectoryCreated?(workDir.currentURL)

            var isSafetyFailure = false
            defer {
                workDir.cleanup(
                    allowIncompleteFallback: !isSafetyFailure && !workDir.isHiddenStaging,
                    quarantineSources: quarantineSources
                )
            }

            do {
                let remapWarnings = try mover.remapVerifiedStagingTree(
                    from: rawDir.currentURL,
                    to: workDir.currentURL,
                    entries: targetEntries,
                    onUnsafeSymlink: .removeAndWarn
                )
                allWarnings.append(contentsOf: remapWarnings)
                rawDir.cleanup()

                return try await finalizeWorkDirectory(
                    workDir: workDir,
                    request: request,
                    archiveStem: archiveStem,
                    quarantineSources: quarantineSources,
                    mover: mover,
                    initialWarnings: allWarnings,
                    conflictHandler: conflictHandler,
                    progress: progress
                )
            } catch let err as ArchiveError {
                if case .unsafePath = err {
                    isSafetyFailure = true
                }
                throw err
            }
        } else {
            let needsHiddenStaging = (request.stagingMode == .sameVolumeHidden) || hasUnknownLinkTargets
            if needsHiddenStaging {
                workDir = try ExtractWorkDirectory.createHiddenSameVolume(
                    in: request.destinationURL,
                    prefix: "stage",
                    stem: archiveStem
                )
            } else {
                workDir = try ExtractWorkDirectory.createVisible(
                    in: request.destinationURL,
                    stem: archiveStem,
                    collisionNaming: request.collisionNaming
                )
            }
            if let sourceQuarantineData {
                _ = QuarantinePropagator.writeQuarantine(sourceQuarantineData, toSingleItemAt: workDir.currentURL)
            }
            request.onWorkDirectoryCreated?(workDir.currentURL)

            var isSafetyFailure = false
            defer {
                workDir.cleanup(
                    allowIncompleteFallback: !isSafetyFailure && !workDir.isHiddenStaging,
                    quarantineSources: quarantineSources
                )
            }

            do {
                let extractedWarnings = try await extractIntoStaging(
                    archiveURL: entryURL,
                    listing: listing,
                    targetEntries: request.selectedEntryPaths == nil ? nil : targetEntries,
                    stagingURL: workDir.currentURL,
                    password: request.password,
                    isMultiVolume: volumeSet.isMultiVolume || listing.isMultiVolume,
                    progress: progress
                )
                allWarnings.append(contentsOf: extractedWarnings)

                try Task.checkCancellation()

                // Post-extract lstat + readlink chained symlink verification
                let linkWarnings = try mover.verifyAndSanitizeStagingTree(
                    at: workDir.currentURL,
                    onUnsafeSymlink: .removeAndWarn
                )
                allWarnings.append(contentsOf: linkWarnings)

                return try await finalizeWorkDirectory(
                    workDir: workDir,
                    request: request,
                    archiveStem: archiveStem,
                    quarantineSources: quarantineSources,
                    mover: mover,
                    initialWarnings: allWarnings,
                    conflictHandler: conflictHandler,
                    progress: progress
                )
            } catch let err as ArchiveError {
                if case .unsafePath = err {
                    isSafetyFailure = true
                }
                throw err
            }
        }
    }

    /// Unified 4-branch finalization for a verified same-volume work directory:
    /// - Branch A: empty archive -> remove empty work dir, return 0 items.
    /// - Branch B: wrap in root folder -> keep visible work dir in place (or atomically promote hidden staging).
    /// - Branch C: single same-name root folder -> flatten in place without self-collision, re-verify symlinks,
    ///             restore original case (APFS), timestamps/permissions, and propagate quarantine.
    /// - Branch D: single file / differently-named root / `.never` / selected / conflict policies ->
    ///             rename work dir to hidden `.linglong-finalize-<UUID>`, re-verify single-dir boundary,
    ///             and delegate to `StagingMover.moveVerifiedTreeWithOutcome` (same-volume atomic renames).
    func finalizeWorkDirectory(
        workDir: ExtractWorkDirectory,
        request: ExtractRequest,
        archiveStem: String,
        quarantineSources: [URL],
        mover: StagingMover,
        initialWarnings: [String],
        conflictHandler: ConflictHandler?,
        progress: ArchiveProgressHandler?
    ) async throws -> ExtractResult {
        try Task.checkCancellation()

        var allWarnings = initialWarnings
        let workURL = workDir.currentURL
        let topLevelItems = Self.readStagedTopLevelItems(in: workURL)

        // Branch A: Empty archive (or all entries stripped)
        if topLevelItems.isEmpty {
            workDir.cleanup()
            progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
            return ExtractResult(
                destinationURL: request.destinationURL,
                extractedItemCount: 0,
                skippedItemCount: 0,
                extractedRootURLs: [],
                warnings: allWarnings
            )
        }

        let isSelectedExtraction = (request.selectedEntryPaths != nil)
        let effectiveStem = archiveStem.isEmpty ? "Extracted" : archiveStem
        let wrapInRootFolder = SmartExtractPlanner.shouldCreateRootFolder(
            topLevelItems: topLevelItems,
            policy: request.rootFolderPolicy,
            archiveStem: effectiveStem,
            isSelectedExtraction: isSelectedExtraction
        )

        let ignoredMetadataNames: Set<String> = ["__MACOSX", ".DS_Store"]
        let nonMetadataTopLevel = topLevelItems.filter { !ignoredMetadataNames.contains($0.name) }
        let effectiveTopLevel = nonMetadataTopLevel.isEmpty ? topLevelItems : nonMetadataTopLevel

        // Branch B: Keep work directory in place (or promote same-volume hidden staging directly)
        if wrapInRootFolder {
            if !workDir.isHiddenStaging {
                if !workDir.didCollideWithStem || request.overwritePolicy == .autoRename {
                    let finalURL = workDir.currentURL
                    QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [finalURL])
                    let committedURL = workDir.commit()
                    progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
                    return ExtractResult(
                        destinationURL: request.destinationURL,
                        extractedItemCount: topLevelItems.count,
                        skippedItemCount: 0,
                        extractedRootURLs: [committedURL],
                        warnings: allWarnings
                    )
                }
            } else {
                let allowAutoRename = (request.overwritePolicy == .autoRename)
                if let promotedURL = try workDir.promoteHiddenToVisible(
                    named: effectiveStem,
                    collisionNaming: request.collisionNaming,
                    allowAutoRename: allowAutoRename
                ) {
                    QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [promotedURL])
                    let committedURL = workDir.commit()
                    progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
                    return ExtractResult(
                        destinationURL: request.destinationURL,
                        extractedItemCount: topLevelItems.count,
                        skippedItemCount: 0,
                        extractedRootURLs: [committedURL],
                        warnings: allWarnings
                    )
                }
            }
        }

        // Branch C: Single same-name root directory in-place flatten (avoids `stem/stem/` nesting)
        if !workDir.isHiddenStaging,
           !wrapInRootFolder,
           !isSelectedExtraction,
           effectiveTopLevel.count == 1,
           effectiveTopLevel[0].isDirectory,
           effectiveTopLevel[0].name.caseInsensitiveCompare(effectiveStem) == .orderedSame,
           (!workDir.didCollideWithStem || request.overwritePolicy == .autoRename) {
            let innerName = effectiveTopLevel[0].name
            let fm = FileManager.default

            // Remove top-level macOS metadata artifacts under smart mode before flattening
            if request.rootFolderPolicy == .whenMultipleTopLevel && !nonMetadataTopLevel.isEmpty {
                for item in topLevelItems where ignoredMetadataNames.contains(item.name) {
                    _ = SafeDirectoryRemover.forceRemoveItem(at: workURL.appendingPathComponent(item.name))
                }
            }

            let innerURL = workURL.appendingPathComponent(innerName)
            var innerStat = stat()
            let hasInnerStat = (Darwin.lstat(innerURL.path, &innerStat) == 0)
            let originalMode: mode_t = hasInnerStat ? (innerStat.st_mode & 0o7777) : 0

            // Rename inner directory to a unique hidden name first to prevent `foo/foo/` and `foo/Foo/` self-collision
            let tempInnerURL = workURL.appendingPathComponent(".linglong-flatten-\(UUID().uuidString)")
            do {
                try fm.moveItem(at: innerURL, to: tempInnerURL)
            } catch {
                throw ArchiveError.ioError("展开根目录「\(innerName)」失败：\(error.localizedDescription)")
            }

            if hasInnerStat && (originalMode & 0o700) != 0o700 {
                _ = Darwin.chmod(tempInnerURL.path, originalMode | 0o700)
            }

            let childNames: [String]
            do {
                childNames = try fm.contentsOfDirectory(atPath: tempInnerURL.path).sorted()
            } catch {
                throw ArchiveError.ioError("读取展开目录内容失败：\(error.localizedDescription)")
            }

            var movedChildrenCount = 0
            for child in childNames {
                try Task.checkCancellation()
                let src = tempInnerURL.appendingPathComponent(child)
                let dst = workURL.appendingPathComponent(child)
                do {
                    try fm.moveItem(at: src, to: dst)
                    movedChildrenCount += 1
                } catch {
                    throw ArchiveError.ioError("展开文件「\(child)」失败：\(error.localizedDescription)")
                }
            }
            _ = SafeDirectoryRemover.forceRemoveItem(at: tempInnerURL)

            // P0-1: Re-verify ALL symlinks anchored at the flattened root (relative depth decreased by 1!)
            let postFlattenWarnings = try mover.verifyAndSanitizeStagingTree(
                at: workURL,
                onUnsafeSymlink: .removeAndWarn
            )
            allWarnings.append(contentsOf: postFlattenWarnings)

            // P2-1: Preserve exact archive directory casing on APFS when no collision occurred
            if !workDir.didCollideWithStem && innerName != workDir.currentURL.lastPathComponent {
                workDir.renameCaseOnly(to: innerName)
            }

            let finalURL = workDir.currentURL
            QuarantinePropagator.propagateIfPresent(from: quarantineSources, to: [finalURL])

            if hasInnerStat {
                var times = [innerStat.st_mtimespec, innerStat.st_mtimespec]
                _ = Darwin.utimensat(AT_FDCWD, finalURL.path, &times, AT_SYMLINK_NOFOLLOW)
                if originalMode != 0 {
                    _ = Darwin.chmod(finalURL.path, originalMode)
                }
            }

            let committedURL = workDir.commit()
            progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
            return ExtractResult(
                destinationURL: request.destinationURL,
                extractedItemCount: max(1, movedChildrenCount),
                skippedItemCount: 0,
                extractedRootURLs: [committedURL],
                warnings: allWarnings
            )
        }

        // Branch D: Move/lift/merge via StagingMover on the same volume
        // First rename a visible work directory to `.linglong-finalize-<UUID>` to release `<stem>` (fixes single-file
        // stem collisions like `app.log.gz`, `LICENSE.gz` number-skipping, and `.ask`/`.overwriteAll`/`.skip` conflicts).
        let stagingSourceURL: URL
        if !workDir.isHiddenStaging {
            stagingSourceURL = try workDir.renameToHiddenFinalize()
        } else {
            stagingSourceURL = workDir.currentURL
        }

        // P0-1: When promoting a single top-level directory out of staging into destination,
        // re-verify symlinks anchored at that single directory's own boundary before moving!
        if !wrapInRootFolder,
           !isSelectedExtraction,
           effectiveTopLevel.count == 1,
           effectiveTopLevel[0].isDirectory {
            let innerDirURL = stagingSourceURL.appendingPathComponent(effectiveTopLevel[0].name)
            let postPromoteWarnings = try mover.verifyAndSanitizeStagingTree(
                at: innerDirURL,
                onUnsafeSymlink: .removeAndWarn
            )
            allWarnings.append(contentsOf: postPromoteWarnings)
        }

        let moveOutcome = try await mover.moveVerifiedTreeWithOutcome(
            from: stagingSourceURL,
            to: request.destinationURL,
            overwritePolicy: request.overwritePolicy,
            rootFolderPolicy: request.rootFolderPolicy,
            archiveStem: effectiveStem,
            isSelectedExtraction: isSelectedExtraction,
            collisionNaming: request.collisionNaming,
            conflictHandler: conflictHandler
        )

        QuarantinePropagator.propagateIfPresent(
            from: quarantineSources,
            to: moveOutcome.landedTopLevelURLs
        )
        workDir.cleanup()

        progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
        return ExtractResult(
            destinationURL: request.destinationURL,
            extractedItemCount: moveOutcome.movedItemCount,
            skippedItemCount: moveOutcome.skippedItemCount,
            extractedRootURLs: moveOutcome.landedTopLevelURLs,
            warnings: allWarnings
        )
    }

    private static func readStagedTopLevelItems(in directory: URL) -> [StagedTopLevelItem] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()) ?? []
        return names.compactMap { name in
            let itemURL = directory.appendingPathComponent(name)
            var st = stat()
            guard Darwin.lstat(itemURL.path, &st) == 0 else { return nil }
            return StagedTopLevelItem(name: name, isDirectory: (st.st_mode & S_IFMT) == S_IFDIR)
        }
    }

    /// Extracts all or selected entries directly into a caller-managed private staging directory
    /// after running full PathGuard validation. Used by Quick Look, nested archives, and drag-out promises.
    public func extractToVerifiedStaging(
        archiveURL: URL,
        listing: ArchiveListing,
        selectedEntryPaths: Set<String>?,
        password: String?,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> PrivateTempDirectory {
        try Task.checkCancellation()

        let volumeSet = try resolveAndValidateVolumeSet(for: archiveURL)
        let entryURL = volumeSet.entryVolumeURL

        let pathGuard = PathGuard()
        try pathGuard.validateRawPaths(entries: listing.entries, allowLinks: true)

        let targetEntries: [ArchiveEntry]? = selectedEntryPaths.map {
            resolveSelectedEntries(in: listing, selectedPaths: $0)
        }
        let entriesForRemap = targetEntries ?? listing.entries
        try pathGuard.validateDecodedPaths(entries: entriesForRemap, allowLinks: true)

        let stagingDir = try PrivateTempDirectory(prefix: "stage")
        do {
            _ = try await extractIntoStaging(
                archiveURL: entryURL,
                listing: listing,
                targetEntries: targetEntries,
                stagingURL: stagingDir.url,
                password: password,
                isMultiVolume: volumeSet.isMultiVolume || listing.isMultiVolume,
                progress: progress
            )
            let mover = StagingMover()
            _ = try mover.verifyAndSanitizeStagingTree(at: stagingDir.url, onUnsafeSymlink: .removeAndWarn)

            if listing.hasEncodedPathRemapping {
                let remappedDir = try PrivateTempDirectory(prefix: "stage_remap")
                do {
                    _ = try mover.remapVerifiedStagingTree(
                        from: stagingDir.url,
                        to: remappedDir.url,
                        entries: entriesForRemap,
                        onUnsafeSymlink: .removeAndWarn
                    )
                    stagingDir.cleanup()
                    return remappedDir
                } catch {
                    remappedDir.cleanup()
                    throw error
                }
            }
            return stagingDir
        } catch {
            stagingDir.cleanup()
            throw error
        }
    }

    private func extractIntoStaging(
        archiveURL: URL,
        listing: ArchiveListing,
        targetEntries: [ArchiveEntry]?,
        stagingURL: URL,
        password: String?,
        isMultiVolume: Bool = false,
        progress: ArchiveProgressHandler?
    ) async throws -> [String] {
        // Prepare UTF-8 listfile if extracting a subset of entries (tiny parameter file stays in PrivateTempDirectory)
        let listfileDir: PrivateTempDirectory?
        let listfilePath: String?
        if let targetEntries {
            let lfDir = try PrivateTempDirectory(prefix: "listfile")
            let lfURL = lfDir.fileURL(named: "include.txt")
            let lines = targetEntries
                .filter { !$0.isSynthetic }
                .map { $0.rawPath }
            let content = lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
            try content.write(to: lfURL, atomically: true, encoding: .utf8)
            listfileDir = lfDir
            listfilePath = lfURL.path
        } else {
            listfileDir = nil
            listfilePath = nil
        }
        defer { listfileDir?.cleanup() }

        if listing.usesCompressedTarPipeline {
            return try await extractCompressedTarPipeline(
                archiveURL: archiveURL,
                stagingURL: stagingURL,
                listfilePath: listfilePath,
                progress: progress
            )
        }

        // Standard `7zz x`
        // CRITICAL: `-snld20` allows legitimate chained symlinks (e.g. macOS `.framework` `Versions/Current -> A`)
        // while Linglong's own post-extract `verifyAndSanitizeStagingTree` validates every symlink chain.
        // CRITICAL: `-scsUTF-8 -spd -i@<listfile>` MUST come BEFORE `-- <archive>`!
        let pw = SevenZipPasswordDelivery.forReadCommand(password: password)
        var args = ["x", "-snld20", "-bsp1", "-bb1", "-sccUTF-8"]
        if let listfilePath {
            args.append(contentsOf: ["-scsUTF-8", "-spd", "-i@\(listfilePath)"])
        }
        args.append(contentsOf: ["-o\(stagingURL.path)", "-aoa", "-y"])
        args.append(contentsOf: pw.extraArguments)
        args.append(contentsOf: ["--", archiveURL.path])

        let parser = ProgressParser(forceIndeterminate: false)
        let result = try await runner.run(
            executableURL: engineInfo.executableURL,
            arguments: args,
            stdinData: pw.stdinData,
            preventSleepReason: "玲珑正在解压 \(archiveURL.lastPathComponent)",
            onStdoutChunk: { chunk in
                for update in parser.feed(chunk) {
                    progress?(update)
                }
            }
        )
        for update in parser.flush() {
            progress?(update)
        }

        return try handleExtractionExit(
            exitCode: result.exitCode,
            stdout: result.stdoutString,
            stderr: result.stderrString,
            passwordWasProvided: password != nil,
            isMultiVolume: isMultiVolume
        )
    }

    private func extractCompressedTarPipeline(
        archiveURL: URL,
        stagingURL: URL,
        listfilePath: String?,
        progress: ArchiveProgressHandler?
    ) async throws -> [String] {
        // Compressed tar pipeline consumer reads from stdin without total byte count,
        // so use indeterminate progress rather than leaving progress stuck at 0%.
        progress?(.indeterminate(statusText: "正在流式解压压缩 TAR…"))

        let producerArgs = ["x", "-so", "-y", "-p", "--", archiveURL.path]
        var consumerArgs = ["x", "-ttar", "-si", "-snld20", "-bsp1", "-bb1", "-sccUTF-8"]
        if let listfilePath {
            consumerArgs.append(contentsOf: ["-scsUTF-8", "-spd", "-i@\(listfilePath)"])
        }
        consumerArgs.append(contentsOf: ["-o\(stagingURL.path)", "-aoa", "-y", "-p"])

        let parser = ProgressParser(forceIndeterminate: true)
        let result = try await runner.runPipeline(
            producerURL: engineInfo.executableURL,
            producerArguments: producerArgs,
            consumerURL: engineInfo.executableURL,
            consumerArguments: consumerArgs,
            preventSleepReason: "玲珑正在解压 \(archiveURL.lastPathComponent)",
            onConsumerStdoutChunk: { chunk in
                for update in parser.feed(chunk) {
                    progress?(update)
                }
            }
        )
        for update in parser.flush() {
            progress?(update)
        }

        if result.producerExitCode != 0 && result.producerExitCode != 1 {
            if let err = errorMapper.mapError(
                exitCode: result.producerExitCode,
                stdout: "",
                stderr: String(decoding: result.producerStderr, as: UTF8.self),
                passwordWasProvided: false
            ) {
                throw err
            }
        }

        return try handleExtractionExit(
            exitCode: result.consumerExitCode,
            stdout: result.consumerStdoutString,
            stderr: result.combinedStderrString,
            passwordWasProvided: false
        )
    }

    private func handleExtractionExit(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        passwordWasProvided: Bool,
        isMultiVolume: Bool = false
    ) throws -> [String] {
        // Strict D2 invariant: if ANY missing volume indicator is present (even on exit code 1),
        // throw immediately so staging is NEVER moved into the user's destination directory.
        if let missingDetail = errorMapper.extractMissingVolumeMessage(stdout: stdout, stderr: stderr) {
            throw ArchiveError.missingVolume(missingDetail)
        }

        guard let mapped = errorMapper.mapError(
            exitCode: exitCode,
            stdout: stdout,
            stderr: stderr,
            passwordWasProvided: passwordWasProvided
        ) else {
            return []
        }

        if isMultiVolume {
            let lower = (stderr + "\n" + stdout).lowercased()
            if lower.contains("unexpected end") || lower.contains("unavailable data") {
                throw ArchiveError.missingVolume("缺少后续分卷或数据不可用")
            }
        }

        if case .warning(let message) = mapped {
            return [message]
        }
        throw mapped
    }

    /// Expands selected paths (including directory subtrees) into matching `ArchiveEntry` list.
    func resolveSelectedEntries(
        in listing: ArchiveListing,
        selectedPaths: Set<String>?
    ) -> [ArchiveEntry] {
        guard let selectedPaths else {
            return listing.entries
        }
        let normalizedSelection = Set(selectedPaths.map { ArchiveEntry.normalizePath($0) })
        return listing.entries.filter { entry in
            if normalizedSelection.contains(entry.path) {
                return true
            }
            for sel in normalizedSelection {
                if entry.path.hasPrefix(sel + "/") {
                    return true
                }
            }
            return false
        }
    }

    private func checkAvailableDiskSpace(requiredBytes: UInt64, at destinationURL: URL) throws {
        guard requiredBytes > 0 else { return }

        // Find nearest existing ancestor for volume query
        var probeURL = destinationURL
        let fm = FileManager.default
        while !fm.fileExists(atPath: probeURL.path) {
            let parent = probeURL.deletingLastPathComponent()
            if parent.path == probeURL.path { break }
            probeURL = parent
        }

        if let values = try? probeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let available: Int64? = values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map { Int64($0) }
            if let available, available >= 0 {
                let availUInt = UInt64(available)
                // Exact check ensures Zip Bombs are caught before writing
                if requiredBytes > availUInt {
                    throw ArchiveError.insufficientDiskSpace(
                        requiredBytes: requiredBytes,
                        availableBytes: availUInt
                    )
                }
            }
        }
    }
}
