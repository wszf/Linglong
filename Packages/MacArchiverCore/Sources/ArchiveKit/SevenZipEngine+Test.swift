import Foundation
import Domain
import EngineHost

extension SevenZipEngine {
    /// Tests archive integrity (`7zz t` for regular archives, streaming pipeline `7zz x -so | 7zz t -ttar -si` for compressed tars).
    /// Password errors throw `ArchiveError.passwordRequired` / `.wrongPassword` so callers can prompt & retry.
    /// Integrity/corruption failures return `TestReport(passed: false, ...)`.
    public func test(
        url: URL,
        listing: ArchiveListing? = nil,
        password: String? = nil,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> TestReport {
        try Task.checkCancellation()

        let volumeSet = try resolveAndValidateVolumeSet(for: url)
        let entryURL = volumeSet.entryVolumeURL

        let shouldUseTarPipeline: Bool = {
            if let listing {
                return listing.usesCompressedTarPipeline
            }
            return ArchiveFormat.detect(from: entryURL).isCompressedTar
        }()

        if shouldUseTarPipeline {
            return try await testCompressedTarPipeline(url: entryURL, progress: progress)
        }

        let pw = SevenZipPasswordDelivery.forReadCommand(password: password)
        var args = ["t", "-bsp1", "-bb1", "-sccUTF-8", "-y"]
        args.append(contentsOf: pw.extraArguments)
        args.append(contentsOf: ["--", entryURL.path])

        let parser = ProgressParser(forceIndeterminate: false)
        let result = try await runner.run(
            executableURL: engineInfo.executableURL,
            arguments: args,
            stdinData: pw.stdinData,
            preventSleepReason: "MacArchiver 正在测试 \(entryURL.lastPathComponent)",
            onStdoutChunk: { chunk in
                for update in parser.feed(chunk) {
                    progress?(update)
                }
            }
        )
        for update in parser.flush() {
            progress?(update)
        }

        if let missingDetail = errorMapper.extractMissingVolumeMessage(
            stdout: result.stdoutString,
            stderr: result.stderrString
        ) {
            throw ArchiveError.missingVolume(missingDetail)
        }

        return try buildTestReport(
            archiveURL: entryURL,
            exitCode: result.exitCode,
            stdout: result.stdoutString,
            stderr: result.stderrString,
            passwordWasProvided: password != nil,
            testedInnerTar: false,
            progress: progress
        )
    }

    /// Tests archive integrity with interactive password prompt & retry support.
    public func testWithPasswordRetry(
        url: URL,
        listing: ArchiveListing? = nil,
        initialPassword: String? = nil,
        progress: ArchiveProgressHandler? = nil,
        passwordProvider: PasswordProvider
    ) async throws -> (report: TestReport, passwordUsed: String?) {
        var currentPassword = initialPassword

        while true {
            try Task.checkCancellation()
            do {
                let report = try await test(
                    url: url,
                    listing: listing,
                    password: currentPassword,
                    progress: progress
                )
                return (report, currentPassword)
            } catch ArchiveError.passwordRequired(let entry) {
                let ctx = PasswordPromptContext(
                    archiveURL: url,
                    entryPath: entry,
                    isRetry: false,
                    message: "该压缩包受密码保护，请输入密码以测试完整性。"
                )
                guard let entered = await passwordProvider(ctx) else {
                    throw ArchiveError.cancelled
                }
                currentPassword = entered
            } catch ArchiveError.wrongPassword(let entry) {
                let ctx = PasswordPromptContext(
                    archiveURL: url,
                    entryPath: entry,
                    isRetry: true,
                    message: "密码错误，请重新输入密码以测试完整性。"
                )
                guard let entered = await passwordProvider(ctx) else {
                    throw ArchiveError.cancelled
                }
                currentPassword = entered
            }
        }
    }

    private func testCompressedTarPipeline(
        url: URL,
        progress: ArchiveProgressHandler?
    ) async throws -> TestReport {
        progress?(.indeterminate(statusText: "正在流式测试压缩 TAR 内层完整性…"))

        let producerArgs = ["x", "-so", "-y", "-p", "--", url.path]
        let consumerArgs = ["t", "-ttar", "-si", "-bsp1", "-bb1", "-sccUTF-8", "-y", "-p"]

        let parser = ProgressParser(forceIndeterminate: true)
        let result = try await runner.runPipeline(
            producerURL: engineInfo.executableURL,
            producerArguments: producerArgs,
            consumerURL: engineInfo.executableURL,
            consumerArguments: consumerArgs,
            preventSleepReason: "MacArchiver 正在测试 \(url.lastPathComponent)",
            onConsumerStdoutChunk: { chunk in
                for update in parser.feed(chunk) {
                    progress?(update)
                }
            }
        )
        for update in parser.flush() {
            progress?(update)
        }

        let effectiveExitCode: Int32
        if result.producerExitCode != 0 && result.producerExitCode != 1 {
            effectiveExitCode = result.producerExitCode
        } else {
            effectiveExitCode = result.consumerExitCode
        }

        return try buildTestReport(
            archiveURL: url,
            exitCode: effectiveExitCode,
            stdout: result.consumerStdoutString,
            stderr: result.combinedStderrString,
            passwordWasProvided: false,
            testedInnerTar: true,
            progress: progress
        )
    }

    private func buildTestReport(
        archiveURL: URL,
        exitCode: Int32,
        stdout: String,
        stderr: String,
        passwordWasProvided: Bool,
        testedInnerTar: Bool,
        progress: ArchiveProgressHandler?
    ) throws -> TestReport {
        progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "测试完成"))

        if exitCode == 0 {
            return TestReport(
                archiveURL: archiveURL,
                passed: true,
                failedEntries: [],
                firstError: nil,
                warnings: [],
                testedInnerTar: testedInnerTar
            )
        }

        let combined = stderr + "\n" + stdout
        let parsed = parseTestDiagnostics(from: combined)

        if exitCode == 1 {
            return TestReport(
                archiveURL: archiveURL,
                passed: true,
                failedEntries: [],
                firstError: nil,
                warnings: parsed.warnings.isEmpty ? ["存在非致命警告"] : parsed.warnings,
                testedInnerTar: testedInnerTar
            )
        }

        // Map exit code so password/cancel/OOM/CLI errors still throw properly
        if let mapped = errorMapper.mapError(
            exitCode: exitCode,
            stdout: stdout,
            stderr: stderr,
            passwordWasProvided: passwordWasProvided
        ) {
            switch mapped {
            case .passwordRequired, .wrongPassword, .cancelled, .outOfMemory, .commandLineError:
                throw mapped
            default:
                let firstErr = parsed.firstError ?? mapped.localizedDescription
                return TestReport(
                    archiveURL: archiveURL,
                    passed: false,
                    failedEntries: parsed.failedEntries,
                    firstError: firstErr,
                    warnings: parsed.warnings,
                    testedInnerTar: testedInnerTar
                )
            }
        }

        return TestReport(
            archiveURL: archiveURL,
            passed: false,
            failedEntries: parsed.failedEntries,
            firstError: parsed.firstError ?? "完整性测试失败（退出码 \(exitCode)）",
            warnings: parsed.warnings,
            testedInnerTar: testedInnerTar
        )
    }

    private struct TestDiagnostics {
        let failedEntries: [String]
        let firstError: String?
        let warnings: [String]
    }

    private func parseTestDiagnostics(from combined: String) -> TestDiagnostics {
        var failedEntries: [String] = []
        var firstError: String?
        var warnings: [String] = []

        for rawLine in combined.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }

            if line.hasPrefix("WARNING:") {
                warnings.append(line)
                continue
            }

            if line.hasPrefix("ERROR:") {
                if firstError == nil {
                    firstError = line
                }
                // Extract entry name after " : " (e.g. "ERROR: Data Error : large.bin" or "ERROR: CRC Failed : docs/a.txt")
                if let sepRange = line.range(of: " : ") {
                    let entry = String(line[sepRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !entry.isEmpty && !failedEntries.contains(entry) {
                        failedEntries.append(entry)
                    }
                }
            } else if line.contains("Headers Error") || line.contains("Unexpected end of data") || line.contains("Can not open the file as archive") {
                if firstError == nil {
                    firstError = line
                }
            }
        }

        return TestDiagnostics(
            failedEntries: failedEntries,
            firstError: firstError,
            warnings: warnings
        )
    }
}
