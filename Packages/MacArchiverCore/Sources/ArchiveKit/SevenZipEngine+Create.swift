import Foundation
import Domain
import EngineHost

public struct CreateArchiveRequest: Sendable {
    public let sourceURLs: [URL]
    public let destinationURL: URL
    public let options: CreateArchiveOptions

    public init(
        sourceURLs: [URL],
        destinationURL: URL,
        options: CreateArchiveOptions = CreateArchiveOptions()
    ) {
        self.sourceURLs = sourceURLs
        self.destinationURL = destinationURL
        self.options = options
    }
}

public struct CreateInputPlan: Sendable, Equatable {
    public let workingDirectoryURL: URL?
    public let inputArguments: [String]
}

public struct CreateInputValidator: Sendable {
    public init() {}

    /// Validates source inputs before invoking `7zz a`:
    /// - Rejects empty source lists or missing files.
    /// - Checks for duplicate archive top-level entry names (case-insensitively for APFS) across directories.
    /// - If all sources share one parent directory, uses that directory as `cwd` and passes relative basenames.
    public func preparePlan(for sourceURLs: [URL]) throws -> CreateInputPlan {
        guard !sourceURLs.isEmpty else {
            throw ArchiveError.ioError("请至少选择一个文件或文件夹。")
        }

        let fm = FileManager.default
        let standardized = sourceURLs.map { $0.standardizedFileURL }

        for url in standardized {
            var isDir: ObjCBool = false
            // Check with lstat-compatible existence (allow symlinks themselves to exist)
            var st = stat()
            if Darwin.lstat(url.path, &st) != 0 && !fm.fileExists(atPath: url.path, isDirectory: &isDir) {
                throw ArchiveError.ioError("源文件不存在：\(url.path)")
            }
        }

        // Check for duplicate top-level entry names (especially across different parent directories, PLAN.md §4.4)
        var seenByLowerName: [String: [URL]] = [:]
        for url in standardized {
            let name = url.lastPathComponent
            seenByLowerName[name.lowercased(), default: []].append(url)
        }

        for (_, urls) in seenByLowerName where urls.count > 1 {
            let displayName = urls[0].lastPathComponent
            let paths = urls.map(\.path)
            throw ArchiveError.duplicateEntryName(name: displayName, paths: paths)
        }

        let parentDirs = Set(standardized.map { $0.deletingLastPathComponent().path })
        if parentDirs.count == 1, let commonParent = standardized.first?.deletingLastPathComponent() {
            let relativeNames = standardized.map(\.lastPathComponent)
            return CreateInputPlan(
                workingDirectoryURL: commonParent,
                inputArguments: relativeNames
            )
        }

        return CreateInputPlan(
            workingDirectoryURL: nil,
            inputArguments: standardized.map(\.path)
        )
    }
}

extension SevenZipEngine {
    /// Creates a new `.zip` or `.7z` archive atomically using a sibling temporary file + `replaceItemAt`
    /// so overwriting an existing archive NEVER leaves stale entries or corrupts the original on cancel/error.
    public func create(
        request: CreateArchiveRequest,
        progress: ArchiveProgressHandler? = nil
    ) async throws -> URL {
        try Task.checkCancellation()

        let validator = CreateInputValidator()
        let plan = try validator.preparePlan(for: request.sourceURLs)

        let destinationURL = request.destinationURL.standardizedFileURL
        let parentDir = destinationURL.deletingLastPathComponent()
        let fm = FileManager.default
        if !fm.fileExists(atPath: parentDir.path) {
            try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }

        // Write into a unique temporary file in the same directory so `replaceItemAt` is atomic on the same volume.
        let tempName = ".MacArchiver-tmp-\(UUID().uuidString).\(request.options.format.fileExtension)"
        let tempArchiveURL = parentDir.appendingPathComponent(tempName)
        defer {
            // If tempArchiveURL still exists (failure/cancellation), always remove it without touching destinationURL.
            if fm.fileExists(atPath: tempArchiveURL.path) {
                try? fm.removeItem(at: tempArchiveURL)
            }
        }

        var args: [String] = [
            "a",
            request.options.format.sevenZipTypeFlag,
            "-mx\(request.options.level.rawValue)",
            "-mmt",
            "-bsp1",
            "-bb1",
            "-sccUTF-8",
            "-y",
        ]

        if request.options.storeSymbolicLinks {
            args.append("-snl")
        }

        let pw = SevenZipPasswordDelivery.forCreateCommand(password: request.options.password)
        args.append(contentsOf: pw.extraArguments)

        if request.options.password != nil {
            switch request.options.format {
            case .zip:
                // PLAN.md §4.4: Always use AES-256 for encrypted ZIP, never legacy ZipCrypto.
                args.append("-mem=AES256")
            case .sevenZ:
                if request.options.encryptHeaders {
                    args.append("-mhe=on")
                }
            }
        }

        args.append("--")
        args.append(tempArchiveURL.path)
        args.append(contentsOf: plan.inputArguments)

        let parser = ProgressParser(forceIndeterminate: false)
        let result = try await runner.run(
            executableURL: engineInfo.executableURL,
            arguments: args,
            currentDirectoryURL: plan.workingDirectoryURL,
            stdinData: pw.stdinData,
            preventSleepReason: "MacArchiver 正在创建 \(destinationURL.lastPathComponent)",
            onStdoutChunk: { chunk in
                for update in parser.feed(chunk) {
                    progress?(update)
                }
            }
        )
        for update in parser.flush() {
            progress?(update)
        }

        try Task.checkCancellation()

        if let mapped = errorMapper.mapError(
            exitCode: result.exitCode,
            stdout: result.stdoutString,
            stderr: result.stderrString,
            passwordWasProvided: request.options.password != nil
        ) {
            if case .warning = mapped {
                // Exit code 1: non-fatal warning, proceed with atomic replacement
            } else {
                throw mapped
            }
        }

        guard fm.fileExists(atPath: tempArchiveURL.path) else {
            throw ArchiveError.ioError("7zz 未生成目标压缩包文件")
        }

        do {
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: tempArchiveURL)
            } else {
                try fm.moveItem(at: tempArchiveURL, to: destinationURL)
            }
        } catch {
            throw ArchiveError.ioError("替换目标压缩包失败：\(error.localizedDescription)")
        }

        progress?(ArchiveJobProgress(fractionCompleted: 1.0, currentPath: nil, statusText: "创建完成"))
        return destinationURL
    }
}
