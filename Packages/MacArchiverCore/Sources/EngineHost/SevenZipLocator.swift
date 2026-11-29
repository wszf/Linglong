import Foundation
import Domain

public struct SevenZipEngineInfo: Sendable, Equatable {
    public let executableURL: URL
    public let versionBanner: String
    public let architectures: [String]
    public let codecs: Set<String>

    public init(
        executableURL: URL,
        versionBanner: String,
        architectures: [String],
        codecs: Set<String>
    ) {
        self.executableURL = executableURL
        self.versionBanner = versionBanner
        self.architectures = architectures
        self.codecs = codecs
    }

    public var hasFullRarDecoders: Bool {
        codecs.contains("Rar5") && codecs.contains("Rar3") && codecs.contains("Rar2") && codecs.contains("Rar1")
    }
}

public struct SevenZipLocator: Sendable {
    public static let requiredRarCodecs: [String] = ["Rar1", "Rar2", "Rar3", "Rar5"]

    /// Bundled helper location: `MacArchiver.app/Contents/Helpers/7zz`.
    public static func bundledHelperURL(in bundle: Bundle = .main) -> URL {
        bundle.bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Helpers", isDirectory: true)
            .appendingPathComponent("7zz", isDirectory: false)
    }

    /// Resolve and strictly validate `7zz`.
    /// Order:
    /// 1. Explicit custom URL (debug/test override, still strictly validated)
    /// 2. Bundled `Contents/Helpers/7zz`
    /// NEVER falls back to Homebrew or `$PATH`.
    public static func locateAndVerify(
        customExecutableURL: URL? = nil,
        bundle: Bundle = .main
    ) throws -> SevenZipEngineInfo {
        let candidate: URL
        if let customExecutableURL {
            candidate = customExecutableURL
        } else {
            candidate = bundledHelperURL(in: bundle)
        }

        return try verifyExecutable(at: candidate)
    }

    /// Verify that a `7zz` binary exists, is executable, supports `arm64`,
    /// and its `7zz i` `Codecs:` section contains `Rar1`, `Rar2`, `Rar3`, and `Rar5`.
    public static func verifyExecutable(at url: URL) throws -> SevenZipEngineInfo {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ArchiveError.helperNotFound(url.path)
        }
        guard fm.isExecutableFile(atPath: url.path) else {
            throw ArchiveError.helperInvalid("文件不可执行：\(url.path)")
        }

        // 1. Check architectures via /usr/bin/lipo -archs
        let lipoResult = try runSyncUtility(executablePath: "/usr/bin/lipo", arguments: ["-archs", url.path])
        guard lipoResult.exitCode == 0 else {
            throw ArchiveError.helperInvalid("无法读取架构信息（lipo 退出码 \(lipoResult.exitCode)）")
        }
        let archs = lipoResult.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        guard archs.contains("arm64") else {
            throw ArchiveError.helperInvalid("7zz 二进制不包含 arm64 架构（检测到：\(archs.joined(separator: ", "))）")
        }

        // 2. Run `7zz i` and parse ONLY the `Codecs:` section (not `Formats:`)
        let infoResult = try runSyncUtility(executablePath: url.path, arguments: ["i"])
        guard infoResult.exitCode == 0 else {
            throw ArchiveError.helperInvalid("运行 7zz i 失败（退出码 \(infoResult.exitCode)）")
        }

        let codecs = parseCodecsSection(from: infoResult.stdout)
        let missing = requiredRarCodecs.filter { !codecs.contains($0) }
        if !missing.isEmpty {
            throw ArchiveError.helperInvalid(
                "7zz 的 Codecs 段缺少官方 RAR 解码器：\(missing.joined(separator: ", "))（请使用 7-zip.org 官方构建，不要使用 Homebrew 构建）"
            )
        }

        let banner = extractBanner(from: infoResult.stdout)
        return SevenZipEngineInfo(
            executableURL: url,
            versionBanner: banner,
            architectures: archs,
            codecs: codecs
        )
    }

    /// Parse codec names exclusively from the `Codecs:` section of `7zz i` output.
    public static func parseCodecsSection(from output: String) -> Set<String> {
        var inCodecs = false
        var codecs: Set<String> = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "Codecs:" {
                inCodecs = true
                continue
            }
            if inCodecs {
                // Next top-level section header (e.g., "Hashers:", "Formats:", "Libs:")
                if !line.hasPrefix(" ") && !line.hasPrefix("\t") && trimmed.hasSuffix(":") && !trimmed.isEmpty {
                    break
                }
                if trimmed.isEmpty {
                    continue
                }
                // Codec lines look like: "     D     40305 Rar5"
                if let lastToken = trimmed.split(whereSeparator: \.isWhitespace).last {
                    codecs.insert(String(lastToken))
                }
            }
        }

        return codecs
    }

    private static func extractBanner(from output: String) -> String {
        for line in output.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("7-Zip") {
                return trimmed
            }
        }
        return "7-Zip"
    }

    private struct SyncResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    private static func runSyncUtility(executablePath: String, arguments: [String]) throws -> SyncResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            throw ArchiveError.helperInvalid("无法启动 \(executablePath)：\(error.localizedDescription)")
        }

        let group = DispatchGroup()
        let lock = NSLock()
        nonisolated(unsafe) var outData = Data()
        nonisolated(unsafe) var errData = Data()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            outData = data
            lock.unlock()
            group.leave()
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            errData = data
            lock.unlock()
            group.leave()
        }

        process.waitUntilExit()
        group.wait()

        return SyncResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self)
        )
    }
}
