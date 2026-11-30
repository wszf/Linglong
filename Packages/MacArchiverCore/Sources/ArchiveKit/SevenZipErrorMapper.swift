import Foundation
import Domain

public struct SevenZipErrorMapper: Sendable {
    public init() {}

    /// Map a 7zz exit code and combined stderr/stdout text into an `ArchiveError`.
    /// Exit codes per PLAN.md §2.4:
    /// 0 = success, 1 = non-fatal warning, 2 = fatal error, 7 = CLI error, 8 = OOM, 255 = cancelled.
    public func mapError(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        passwordWasProvided: Bool
    ) -> ArchiveError? {
        switch exitCode {
        case 0:
            return nil
        case 1:
            if let missingDetail = extractMissingVolumeMessage(stdout: stdout, stderr: stderr) {
                return .missingVolume(missingDetail)
            }
            let msg = extractSummaryLine(from: stderr, fallback: stdout)
            return .warning(message: msg.isEmpty ? "部分文件可能被跳过或存在非致命警告" : msg)
        case 7:
            let msg = extractSummaryLine(from: stderr, fallback: stdout)
            return .commandLineError(msg)
        case 8:
            return .outOfMemory
        case 255:
            return .cancelled
        default:
            return classifyFatalError(
                exitCode: exitCode,
                stdout: stdout,
                stderr: stderr,
                passwordWasProvided: passwordWasProvided
            )
        }
    }

    public func extractMissingVolumeMessage(stdout: String, stderr: String) -> String? {
        let combined = stderr + "\n" + stdout
        let lower = combined.lowercased()
        guard lower.contains("missing volume") || lower.contains("cannot find volume") else {
            return nil
        }
        for rawLine in combined.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lineLower = line.lowercased()
            if lineLower.contains("missing volume") || lineLower.contains("cannot find volume") {
                return line
            }
        }
        return "缺少必需的分卷文件"
    }

    public func extractWrongPasswordEntry(from combined: String) -> String? {
        // 7zz prints e.g. "ERROR: Wrong password : b.txt" or "ERROR: Data Error in encrypted file. Wrong password: b.txt"
        for rawLine in combined.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = line.lowercased()
            if lower.contains("wrong password") {
                if let range = line.range(of: "Wrong password :", options: .caseInsensitive) {
                    let entry = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !entry.isEmpty { return entry }
                }
                if let range = line.range(of: "Wrong password:", options: .caseInsensitive) {
                    let entry = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !entry.isEmpty { return entry }
                }
            }
        }
        return nil
    }

    private func classifyFatalError(
        exitCode: Int32,
        stdout: String,
        stderr: String,
        passwordWasProvided: Bool
    ) -> ArchiveError {
        let combined = stderr + "\n" + stdout
        let lower = combined.lowercased()

        // 1. Password / encrypted archive detection
        let indicatesPassword =
            lower.contains("wrong password") ||
            lower.contains("cannot open encrypted archive") ||
            lower.contains("data error in encrypted file") ||
            lower.contains("crc failed in encrypted file")

        if indicatesPassword {
            let entry = extractWrongPasswordEntry(from: combined)
            return passwordWasProvided
                ? .wrongPassword(entryPath: entry)
                : .passwordRequired(entryPath: entry)
        }

        // 1.5 Missing volume (multi-volume split archives)
        if let missingDetail = extractMissingVolumeMessage(stdout: stdout, stderr: stderr) {
            return .missingVolume(missingDetail)
        }

        // 2. Unsupported compression method (e.g. missing codec)
        if lower.contains("unsupported method") {
            let msg = extractSummaryLine(from: stderr, fallback: stdout)
            return .unsupportedMethod(msg)
        }

        // 3. Corrupted / not an archive / unexpected end
        if lower.contains("cannot open the file as archive") ||
            lower.contains("cannot open the file as [") ||
            lower.contains("headers error") ||
            lower.contains("unexpected end of data") ||
            lower.contains("data error") ||
            lower.contains("crc failed") ||
            lower.contains("is not archive") {
            let msg = extractSummaryLine(from: stderr, fallback: stdout)
            return .corruptedArchive(msg)
        }

        // 4. Out of space
        if lower.contains("no space left on device") || lower.contains("there is not enough space") {
            return .ioError("目标磁盘空间不足")
        }

        let summary = extractSummaryLine(from: stderr, fallback: stdout)
        return .processFailed(exitCode: exitCode, message: summary.isEmpty ? "未知错误" : summary)
    }

    private func extractSummaryLine(from stderr: String, fallback stdout: String) -> String {
        let candidates = (stderr + "\n" + stdout)
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let errorLine = candidates.first(where: { $0.hasPrefix("ERROR:") || $0.hasPrefix("System ERROR:") }) {
            return errorLine
        }
        if let warnLine = candidates.first(where: { $0.hasPrefix("WARNING:") }) {
            return warnLine
        }
        return candidates.last ?? ""
    }
}
