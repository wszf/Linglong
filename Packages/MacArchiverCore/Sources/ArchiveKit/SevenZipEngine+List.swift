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
        try Task.checkCancellation()

        let volumeSet = try resolveAndValidateVolumeSet(for: url)
        let entryURL = volumeSet.entryVolumeURL
        let detectedFormat = ArchiveFormat.detect(from: entryURL)

        // 1. If extension already indicates compressed tar (.tar.gz/.tgz/.tar.bz2/.tbz/.tbz2/.tar.xz/.txz/.tar.zst/.tzst/.tar.Z/.taz),
        // go straight through the streaming tar pipeline per PLAN.md §4.1.
        if detectedFormat.isCompressedTar {
            return try await listCompressedTar(url: entryURL, format: detectedFormat, volumeURLs: volumeSet.volumeURLs)
        }

        // 2. Standard `7zz l -slt -sccUTF-8 -y ... -- <archive>`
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

        return ArchiveListing(
            archiveURL: entryURL,
            format: parsed.format,
            entries: parsed.entries,
            requiresPasswordToList: false,
            isSolid: parsed.isSolid,
            usesCompressedTarPipeline: false,
            volumeURLs: volumeSet.volumeURLs
        )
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
