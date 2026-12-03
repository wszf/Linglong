import Foundation
import Domain
import EngineHost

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

    public init(
        archiveURL: URL,
        listing: ArchiveListing? = nil,
        selectedEntryPaths: Set<String>? = nil,
        destinationURL: URL,
        overwritePolicy: OverwritePolicy = .ask,
        rootFolderPolicy: RootFolderPolicy = .never,
        collisionNaming: CollisionNaming = .parenthesized,
        password: String? = nil
    ) {
        self.archiveURL = archiveURL
        self.listing = listing
        self.selectedEntryPaths = selectedEntryPaths
        self.destinationURL = destinationURL
        self.overwritePolicy = overwritePolicy
        self.rootFolderPolicy = rootFolderPolicy
        self.collisionNaming = collisionNaming
        self.password = password
    }

    /// Returns a copy preserving all configuration fields (including `collisionNaming` and `rootFolderPolicy`)
    /// while updating password and optional overrides.
    public func with(
        password: String?,
        listing: ArchiveListing? = nil,
        selectedEntryPaths: Set<String>? = nil,
        destinationURL: URL? = nil,
        overwritePolicy: OverwritePolicy? = nil,
        rootFolderPolicy: RootFolderPolicy? = nil
    ) -> ExtractRequest {
        ExtractRequest(
            archiveURL: archiveURL,
            listing: listing ?? self.listing,
            selectedEntryPaths: selectedEntryPaths ?? self.selectedEntryPaths,
            destinationURL: destinationURL ?? self.destinationURL,
            overwritePolicy: overwritePolicy ?? self.overwritePolicy,
            rootFolderPolicy: rootFolderPolicy ?? self.rootFolderPolicy,
            collisionNaming: collisionNaming,
            password: password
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

        // 0. Resolve & validate multi-volume set BEFORE listing or creating staging (D2)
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

        // 2. PathGuard Pass 1 (raw 7zz paths) BEFORE extracting anything to staging
        let pathGuard = PathGuard()
        try pathGuard.validateRawPaths(entries: listing.entries, allowLinks: true)

        // 3. Determine required uncompressed bytes & check available disk space
        let targetEntries = resolveSelectedEntries(in: listing, selectedPaths: request.selectedEntryPaths)
        let requiredBytes = targetEntries.reduce(UInt64(0)) { acc, entry in
            entry.isDirectory ? acc : (acc &+ entry.uncompressedSize)
        }
        try checkAvailableDiskSpace(requiredBytes: requiredBytes, at: request.destinationURL)

        // 4. Extract into private 0700 staging directory
        let stagingDir = try PrivateTempDirectory(prefix: "extract")
        defer { stagingDir.cleanup() }

        let extractedWarnings = try await extractIntoStaging(
            archiveURL: entryURL,
            listing: listing,
            targetEntries: request.selectedEntryPaths == nil ? nil : targetEntries,
            stagingDir: stagingDir,
            password: request.password,
            isMultiVolume: volumeSet.isMultiVolume || listing.isMultiVolume,
            progress: progress
        )

        try Task.checkCancellation()

        // 5. Post-extract lstat + readlink verification on raw staging tree
        let mover = StagingMover()
        try mover.verifyStagingTree(at: stagingDir.url)

        // 5.5 PathGuard Pass 2 on decoded paths BEFORE moving to destination (D3),
        // plus staging path remapping when ZIP filenames were decoded from a legacy codepage.
        try pathGuard.validateDecodedPaths(entries: targetEntries, allowLinks: true)

        let remappedDir: PrivateTempDirectory?
        let sourceRootForDestination: URL
        if listing.hasEncodedPathRemapping {
            let remapped = try PrivateTempDirectory(prefix: "remap")
            do {
                try mover.remapVerifiedStagingTree(
                    from: stagingDir.url,
                    to: remapped.url,
                    entries: targetEntries
                )
            } catch {
                remapped.cleanup()
                throw error
            }
            remappedDir = remapped
            sourceRootForDestination = remapped.url
        } else {
            remappedDir = nil
            sourceRootForDestination = stagingDir.url
        }
        defer { remappedDir?.cleanup() }

        // 6. Move verified items into user's destination according to overwritePolicy & smart rootFolderPolicy (D4)
        let archiveStem = ArchiveStemExtractor.stem(for: entryURL)
        let moveOutcome = try await mover.moveVerifiedTreeWithOutcome(
            from: sourceRootForDestination,
            to: request.destinationURL,
            overwritePolicy: request.overwritePolicy,
            rootFolderPolicy: request.rootFolderPolicy,
            archiveStem: archiveStem,
            isSelectedExtraction: request.selectedEntryPaths != nil,
            collisionNaming: request.collisionNaming,
            conflictHandler: conflictHandler
        )

        // 7. Propagate `com.apple.quarantine` from source archive (or any participating split volume)
        // to every landed item & `.app` bundle using XATTR_NOFOLLOW (D10).
        let quarantineSources = volumeSet.volumeURLs.isEmpty ? [entryURL] : volumeSet.volumeURLs
        QuarantinePropagator.propagateIfPresent(
            from: quarantineSources,
            to: moveOutcome.landedTopLevelURLs
        )

        progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "解压完成"))
        return ExtractResult(
            destinationURL: request.destinationURL,
            extractedItemCount: moveOutcome.movedItemCount,
            skippedItemCount: moveOutcome.skippedItemCount,
            extractedRootURLs: moveOutcome.landedTopLevelURLs,
            warnings: extractedWarnings
        )
    }

    /// Extracts all or selected entries directly into a caller-managed private staging directory
    /// after running full PathGuard validation. Used by both normal extraction and C4 drag-out promises.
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
                stagingDir: stagingDir,
                password: password,
                isMultiVolume: volumeSet.isMultiVolume || listing.isMultiVolume,
                progress: progress
            )
            let mover = StagingMover()
            try mover.verifyStagingTree(at: stagingDir.url)

            if listing.hasEncodedPathRemapping {
                let remappedDir = try PrivateTempDirectory(prefix: "stage_remap")
                do {
                    try mover.remapVerifiedStagingTree(
                        from: stagingDir.url,
                        to: remappedDir.url,
                        entries: entriesForRemap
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
        stagingDir: PrivateTempDirectory,
        password: String?,
        isMultiVolume: Bool = false,
        progress: ArchiveProgressHandler?
    ) async throws -> [String] {
        // Prepare UTF-8 listfile if extracting a subset of entries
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
                stagingURL: stagingDir.url,
                listfilePath: listfilePath,
                progress: progress
            )
        }

        // Standard `7zz x`
        // CRITICAL: `-scsUTF-8 -spd -i@<listfile>` MUST come BEFORE `-- <archive>`!
        let pw = SevenZipPasswordDelivery.forReadCommand(password: password)
        var args = ["x", "-bsp1", "-bb1", "-sccUTF-8"]
        if let listfilePath {
            args.append(contentsOf: ["-scsUTF-8", "-spd", "-i@\(listfilePath)"])
        }
        args.append(contentsOf: ["-o\(stagingDir.url.path)", "-aoa", "-y"])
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
        var consumerArgs = ["x", "-ttar", "-si", "-bsp1", "-bb1", "-sccUTF-8"]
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
                throw ArchiveError.missingVolume("分卷不完整，缺少后续分卷或数据不可用")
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
                // Add small headroom (1 MB) if required is huge; exact check ensures Zip Bombs are caught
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
