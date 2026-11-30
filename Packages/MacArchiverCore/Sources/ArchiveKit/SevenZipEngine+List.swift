import Foundation
import Domain
import EngineHost

extension SevenZipEngine {
    public func list(url: URL, password: String? = nil) async throws -> ArchiveListing {
        try Task.checkCancellation()

        let detectedFormat = ArchiveFormat.detect(from: url)

        // 1. If extension already indicates compressed tar (.tar.gz/.tgz/.tar.bz2/.tbz/.tbz2/.tar.xz/.txz),
        // go straight through the streaming tar pipeline per PLAN.md §4.1.
        if detectedFormat.isCompressedTar {
            return try await listCompressedTar(url: url, format: detectedFormat)
        }

        // 2. Standard `7zz l -slt -sccUTF-8 -y ... -- <archive>`
        let pw = SevenZipPasswordDelivery.forReadCommand(password: password)
        var args = ["l", "-slt", "-sccUTF-8", "-y"]
        args.append(contentsOf: pw.extraArguments)
        args.append(contentsOf: ["--", url.path])

        let result = try await runner.run(
            executableURL: engineInfo.executableURL,
            arguments: args,
            stdinData: pw.stdinData
        )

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
                    return ArchiveListing.passwordRequired(archiveURL: url, format: detectedFormat)
                case .warning:
                    // Exit code 1: non-fatal warning, still parse output if present
                    break
                default:
                    throw mapped
                }
            }
        }

        let parsed = listParser.parse(output: result.stdoutString, archiveURL: url)

        // 3. Relaxed compressed-tar detection (PLAN.md §4.1):
        // Even if filename wasn't `.tar.gz` (e.g. renamed `.gz`/`.bz2`/`.xz`), if outer stream is gz/bz2/xz
        // and contains a single `.tar` entry (or probes cleanly as tar), drill into the inner tar!
        if let outerCompression = outerCompressionFormat(for: parsed.format),
           shouldProbeInnerTar(outerEntries: parsed.entries) {
            let compressedFormat = ArchiveFormat.compressedTar(outerCompression)
            if let innerListing = try? await listCompressedTar(url: url, format: compressedFormat),
               !innerListing.entries.isEmpty {
                return innerListing
            }
        }

        return ArchiveListing(
            archiveURL: url,
            format: parsed.format,
            entries: parsed.entries,
            requiresPasswordToList: false,
            isSolid: parsed.isSolid,
            usesCompressedTarPipeline: false
        )
    }

    /// Streams `7zz x -so -y -p -- <outer> | 7zz l -slt -ttar -si -sccUTF-8 -y -p`
    func listCompressedTar(url: URL, format: ArchiveFormat) async throws -> ArchiveListing {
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
            usesCompressedTarPipeline: true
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
