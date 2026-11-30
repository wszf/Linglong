import Foundation
import Domain
import EngineHost

extension SevenZipEngine {
    /// Resolves multi-volume sets and throws `ArchiveError.missingVolume` early if mandatory volumes are absent.
    func resolveAndValidateVolumeSet(for url: URL) throws -> VolumeSetResolution {
        let resolution = VolumeSetResolver.resolve(url: url)
        if let primaryMissing = resolution.missingPrimaryVolumeMessage {
            throw ArchiveError.missingVolume(primaryMissing)
        }
        if !resolution.missingVolumeHints.isEmpty {
            var detail = "缺少分卷：\(resolution.missingVolumeHints.joined(separator: "、"))"
            if let accessWarning = resolution.directoryAccessWarning {
                detail += "（\(accessWarning)）"
            }
            throw ArchiveError.missingVolume(detail)
        }
        return resolution
    }

    public func list(url: URL, password: String? = nil) async throws -> ArchiveListing {
        try await list(url: url, password: password, filenameEncoding: .auto, fallbackEncoding: .gb18030)
    }

    public func list(
        url: URL,
        password: String? = nil,
        filenameEncoding: FilenameEncoding,
        fallbackEncoding: FilenameEncoding = .gb18030
    ) async throws -> ArchiveListing {
        try Task.checkCancellation()

        let volumeSet = try resolveAndValidateVolumeSet(for: url)
        let entryURL = volumeSet.entryVolumeURL
        let detectedFormat = ArchiveFormat.detect(from: entryURL)

        // 1. If extension already indicates compressed tar (.tar.gz/.tgz/.tar.bz2/.tbz/.tbz2/.tar.xz/.txz/.tar.zst/.tzst/.tar.Z/.taz),
        // go straight through the streaming tar pipeline per PLAN.md §4.1.
        if detectedFormat.isCompressedTar {
            return try await listCompressedTar(url: entryURL, format: detectedFormat, volumeURLs: volumeSet.volumeURLs)
        }

        // 2. Standard `7zz l -slt -sccUTF-8 -y ... -- <archive>` (NEVER pass `-mcp=` to 7zz on macOS)
        let pw = SevenZipPasswordDelivery.forReadCommand(password: password)
        var args = ["l", "-slt", "-sccUTF-8", "-y"]
        args.append(contentsOf: pw.extraArguments)
        args.append(contentsOf: ["--", entryURL.path])

        let result = try await runner.run(
            executableURL: engineInfo.executableURL,
            arguments: args,
            stdinData: pw.stdinData
        )

        if let missingDetail = errorMapper.extractMissingVolumeMessage(
            stdout: result.stdoutString,
            stderr: result.stderrString
        ) {
            throw ArchiveError.missingVolume(missingDetail)
        }

        if result.exitCode != 0 {
            if let mapped = errorMapper.mapError(
                exitCode: result.exitCode,
                stdout: result.stdoutString,
                stderr: result.stderrString,
                passwordWasProvided: password != nil
            ) {
                switch mapped {
                case .passwordRequired:
                    // Encrypted header archive opened without password -> return passwordRequired listing
                    return ArchiveListing.passwordRequired(
                        archiveURL: entryURL,
                        format: detectedFormat,
                        volumeURLs: volumeSet.volumeURLs
                    )
                case .warning:
                    // Exit code 1: non-fatal warning, still parse output if present
                    break
                case .corruptedArchive(let detail) where volumeSet.isMultiVolume:
                    let lower = (result.stderrString + "\n" + result.stdoutString).lowercased()
                    if lower.contains("unexpected end") || lower.contains("unavailable data") {
                        var msg = "分卷不完整，可能缺少后续分卷（\(detail)）"
                        if let accessWarning = volumeSet.directoryAccessWarning {
                            msg += "。\(accessWarning)"
                        }
                        throw ArchiveError.missingVolume(msg)
                    }
                    throw mapped
                default:
                    throw mapped
                }
            }
        }

        let parsed = listParser.parse(output: result.stdoutString, archiveURL: entryURL)

        // 3. Relaxed compressed-tar detection (PLAN.md §4.1):
        // Even if filename wasn't `.tar.gz` (e.g. renamed `.gz`/`.bz2`/`.xz`/`.zst`/`.Z`), if outer stream is supported
        // and contains a single `.tar` entry (or probes cleanly as tar), drill into the inner tar!
        if let outerCompression = outerCompressionFormat(for: parsed.format),
           shouldProbeInnerTar(outerEntries: parsed.entries) {
            let compressedFormat = ArchiveFormat.compressedTar(outerCompression)
            if let innerListing = try? await listCompressedTar(url: entryURL, format: compressedFormat, volumeURLs: volumeSet.volumeURLs),
               !innerListing.entries.isEmpty {
                return innerListing
            }
        }

        // 4. Pure-Swift ZIP Central Directory filename encoding detection & decoding (D3).
        // Formats with native Unicode names (7z / RAR / RAR5 / etc.) remain untouched and non-convertible.
        if parsed.format == .zip {
            return applyZipFilenameEncoding(
                archiveURL: entryURL,
                volumeURLs: volumeSet.volumeURLs,
                parsed: parsed,
                selectedEncoding: filenameEncoding,
                fallbackEncoding: fallbackEncoding
            )
        }

        return ArchiveListing(
            archiveURL: entryURL,
            format: parsed.format,
            entries: parsed.entries,
            requiresPasswordToList: false,
            isSolid: parsed.isSolid,
            usesCompressedTarPipeline: false,
            volumeURLs: volumeSet.volumeURLs,
            selectedEncoding: .auto,
            resolvedEncoding: .utf8,
            usedFallbackEncoding: false,
            supportsFilenameEncodingSelection: false,
            looksGarbled: false
        )
    }

    /// Re-decodes an existing `ArchiveListing` in memory with a new user-selected encoding without re-running 7zz.
    /// Strictly a no-op for non-ZIP formats (7z, RAR, RAR5, etc.) and for entries with UTF-8 flag / `0x7075`.
    public static func redecode(
        listing: ArchiveListing,
        encoding: FilenameEncoding,
        fallbackEncoding: FilenameEncoding = .gb18030
    ) -> ArchiveListing {
        guard listing.supportsFilenameEncodingSelection else {
            return listing
        }

        let nonSynthetic = listing.entries.filter { !$0.isSynthetic }
        let detector = FilenameEncodingDetector()

        let resolved: FilenameEncoding
        let usedFallback: Bool

        if encoding == .auto {
            let legacySamples = nonSynthetic.compactMap { entry -> Data? in
                guard !entry.isUTF8Filename, let raw = entry.rawFileNameBytes else { return nil }
                if String(data: raw, encoding: .utf8) != nil { return nil }
                return raw
            }
            if legacySamples.isEmpty {
                resolved = .utf8
                usedFallback = false
            } else {
                let det = detector.detectEncoding(forByteSamples: legacySamples, fallbackEncoding: fallbackEncoding)
                resolved = det.resolvedEncoding
                usedFallback = det.usedFallback
            }
        } else {
            resolved = encoding
            usedFallback = false
        }

        let decodedEntries: [ArchiveEntry] = nonSynthetic.map { entry in
            decodeEntry(entry, selectedEncoding: encoding, resolvedEncoding: resolved)
        }

        let looksGarbled = detector.looksGarbled(
            paths: decodedEntries.map(\.path),
            usedFallback: usedFallback
        )

        return ArchiveListing(
            archiveURL: listing.archiveURL,
            format: listing.format,
            entries: decodedEntries,
            requiresPasswordToList: listing.requiresPasswordToList,
            isSolid: listing.isSolid,
            usesCompressedTarPipeline: listing.usesCompressedTarPipeline,
            volumeURLs: listing.volumeURLs,
            selectedEncoding: encoding,
            resolvedEncoding: resolved,
            usedFallbackEncoding: usedFallback,
            supportsFilenameEncodingSelection: true,
            looksGarbled: looksGarbled
        )
    }

    private func applyZipFilenameEncoding(
        archiveURL: URL,
        volumeURLs: [URL],
        parsed: TechnicalListParser.ParsedOutput,
        selectedEncoding: FilenameEncoding,
        fallbackEncoding: FilenameEncoding
    ) -> ArchiveListing {
        let reader = ZipCentralDirectoryReader()
        guard let cdEntries = reader.readEntries(from: archiveURL) else {
            return ArchiveListing(
                archiveURL: archiveURL,
                format: parsed.format,
                entries: parsed.entries,
                requiresPasswordToList: false,
                isSolid: parsed.isSolid,
                usesCompressedTarPipeline: false,
                volumeURLs: volumeURLs,
                selectedEncoding: selectedEncoding,
                resolvedEncoding: .utf8,
                usedFallbackEncoding: false,
                supportsFilenameEncodingSelection: false,
                looksGarbled: false
            )
        }

        // Align 7zz entries with ZIP Central Directory entries by localHeaderOffset (primary) or index (fallback)
        var cdByOffset: [UInt64: [ZipCentralDirectoryEntry]] = [:]
        for cd in cdEntries {
            cdByOffset[cd.localHeaderOffset, default: []].append(cd)
        }
        var consumedOffsetCounts: [UInt64: Int] = [:]

        let attachedEntries: [ArchiveEntry] = parsed.entries.enumerated().map { idx, entry in
            let matchedCD: ZipCentralDirectoryEntry? = {
                if let offset = entry.localHeaderOffset,
                   let candidates = cdByOffset[offset] {
                    let used = consumedOffsetCounts[offset, default: 0]
                    if used < candidates.count {
                        consumedOffsetCounts[offset] = used + 1
                        return candidates[used]
                    }
                }
                if idx < cdEntries.count {
                    return cdEntries[idx]
                }
                return nil
            }()

            guard let cd = matchedCD else {
                return entry
            }

            let isDefinitiveUTF8 = cd.isASCIIOnly || cd.isUTF8Flagged || cd.unicodePathOverride != nil
            return entry.withDecodedPath(
                entry.path,
                rawFileNameBytes: cd.rawFileNameBytes,
                isUTF8Filename: isDefinitiveUTF8,
                unicodePathOverride: cd.unicodePathOverride
            )
        }

        let baseListing = ArchiveListing(
            archiveURL: archiveURL,
            format: parsed.format,
            entries: attachedEntries,
            requiresPasswordToList: false,
            isSolid: parsed.isSolid,
            usesCompressedTarPipeline: false,
            volumeURLs: volumeURLs,
            selectedEncoding: selectedEncoding,
            resolvedEncoding: .utf8,
            usedFallbackEncoding: false,
            supportsFilenameEncodingSelection: true,
            looksGarbled: false
        )

        return Self.redecode(
            listing: baseListing,
            encoding: selectedEncoding,
            fallbackEncoding: fallbackEncoding
        )
    }

    private static func decodeEntry(
        _ entry: ArchiveEntry,
        selectedEncoding: FilenameEncoding,
        resolvedEncoding: FilenameEncoding
    ) -> ArchiveEntry {
        // 1. Info-ZIP 0x7075 Unicode Path extra field always takes precedence
        if let unicodeOverride = entry.unicodePathOverride, !unicodeOverride.isEmpty {
            return entry.withDecodedPath(ArchiveEntry.normalizePath(unicodeOverride))
        }

        // 2. Entries with UTF-8 flag (bit 11) or pure ASCII are definitively Unicode
        guard let rawBytes = entry.rawFileNameBytes else {
            return entry
        }
        if entry.isUTF8Filename {
            if let utf8 = String(data: rawBytes, encoding: .utf8), !utf8.isEmpty {
                return entry.withDecodedPath(ArchiveEntry.normalizePath(utf8))
            }
            return entry
        }

        // 3. In auto mode, already-valid UTF-8 bytes stay untouched
        if selectedEncoding == .auto, let validUTF8 = String(data: rawBytes, encoding: .utf8), !validUTF8.isEmpty {
            return entry.withDecodedPath(ArchiveEntry.normalizePath(validUTF8))
        }

        // 4. Decode whole raw byte sequence FIRST with target codepage so 0x5C trail bytes (e.g. Shift-JIS 表 / GBK)
        // decode into the real Unicode character BEFORE any backslash separator normalization!
        if let decoded = resolvedEncoding.decode(rawBytes), !decoded.isEmpty {
            let normalized = ArchiveEntry.normalizePath(decoded)
            if !normalized.isEmpty {
                return entry.withDecodedPath(normalized)
            }
        }

        return entry
    }

    /// Streams `7zz x -so -y -p -- <outer> | 7zz l -slt -ttar -si -sccUTF-8 -y -p`
    func listCompressedTar(url: URL, format: ArchiveFormat, volumeURLs: [URL]? = nil) async throws -> ArchiveListing {
        let producerArgs = ["x", "-so", "-y", "-p", "--", url.path]
        let consumerArgs = ["l", "-slt", "-ttar", "-si", "-sccUTF-8", "-y", "-p"]

        let result = try await runner.runPipeline(
            producerURL: engineInfo.executableURL,
            producerArguments: producerArgs,
            consumerURL: engineInfo.executableURL,
            consumerArguments: consumerArgs
        )

        if result.producerExitCode != 0 && result.producerExitCode != 1 {
            if let mapped = errorMapper.mapError(
                exitCode: result.producerExitCode,
                stdout: "",
                stderr: String(decoding: result.producerStderr, as: UTF8.self),
                passwordWasProvided: false
            ) {
                throw mapped
            }
        }

        if result.consumerExitCode != 0 && result.consumerExitCode != 1 {
            if let mapped = errorMapper.mapError(
                exitCode: result.consumerExitCode,
                stdout: result.consumerStdoutString,
                stderr: result.combinedStderrString,
                passwordWasProvided: false
            ) {
                throw mapped
            }
        }

        let parsed = listParser.parse(
            output: result.consumerStdoutString,
            archiveURL: url,
            overrideFormat: format
        )

        return ArchiveListing(
            archiveURL: url,
            format: format,
            entries: parsed.entries,
            requiresPasswordToList: false,
            isSolid: false,
            usesCompressedTarPipeline: true,
            volumeURLs: volumeURLs
        )
    }

    private func outerCompressionFormat(for format: ArchiveFormat) -> OuterCompressionFormat? {
        switch format {
        case .gz: return .gz
        case .bz2: return .bz2
        case .xz: return .xz
        case .zst: return .zst
        case .z: return .z
        default: return nil
        }
    }

    private func shouldProbeInnerTar(outerEntries: [ArchiveEntry]) -> Bool {
        guard outerEntries.count == 1, let only = outerEntries.first else {
            return false
        }
        return only.path.lowercased().hasSuffix(".tar")
    }
}
