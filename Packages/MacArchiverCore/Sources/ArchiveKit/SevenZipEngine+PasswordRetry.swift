import Foundation
import Domain
import EngineHost

public struct PasswordPromptContext: Sendable, Equatable {
    public let archiveURL: URL
    public let entryPath: String?
    public let isRetry: Bool
    public let message: String

    public init(archiveURL: URL, entryPath: String?, isRetry: Bool, message: String) {
        self.archiveURL = archiveURL
        self.entryPath = entryPath
        self.isRetry = isRetry
        self.message = message
    }
}

public typealias PasswordProvider = @Sendable (PasswordPromptContext) async -> String?

public struct AuthenticatedExtractOutcome: Sendable, Equatable {
    public let result: ExtractResult
    public let lastSuccessfulPassword: String?

    public init(result: ExtractResult, lastSuccessfulPassword: String?) {
        self.result = result
        self.lastSuccessfulPassword = lastSuccessfulPassword
    }
}

extension SevenZipEngine {
    /// Lists an archive with interactive password retry when headers are encrypted (e.g. 7z `-mhe=on`).
    /// Never loops endlessly on a failed password; returns `(listing, passwordUsed)`.
    public func listWithPasswordRetry(
        url: URL,
        initialPassword: String? = nil,
        filenameEncoding: FilenameEncoding = .auto,
        fallbackEncoding: FilenameEncoding = .gb18030,
        passwordProvider: PasswordProvider
    ) async throws -> (listing: ArchiveListing, passwordUsed: String?) {
        var currentPassword = initialPassword

        while true {
            try Task.checkCancellation()
            do {
                let listing = try await list(
                    url: url,
                    password: currentPassword,
                    filenameEncoding: filenameEncoding,
                    fallbackEncoding: fallbackEncoding
                )
                if listing.requiresPasswordToList {
                    let ctx = PasswordPromptContext(
                        archiveURL: url,
                        entryPath: nil,
                        isRetry: currentPassword != nil,
                        message: currentPassword == nil
                            ? "该压缩包已加密文件头，请输入密码以浏览。"
                            : "密码错误，请重新输入。"
                    )
                    guard let entered = await passwordProvider(ctx) else {
                        throw ArchiveError.cancelled
                    }
                    currentPassword = entered
                    continue
                }
                return (listing, currentPassword)
            } catch ArchiveError.wrongPassword(let entry) {
                let ctx = PasswordPromptContext(
                    archiveURL: url,
                    entryPath: entry,
                    isRetry: true,
                    message: "密码错误，请重新输入。"
                )
                guard let entered = await passwordProvider(ctx) else {
                    throw ArchiveError.cancelled
                }
                currentPassword = entered
            } catch ArchiveError.passwordRequired(let entry) {
                let ctx = PasswordPromptContext(
                    archiveURL: url,
                    entryPath: entry,
                    isRetry: false,
                    message: "需要密码才能浏览此压缩包。"
                )
                guard let entered = await passwordProvider(ctx) else {
                    throw ArchiveError.cancelled
                }
                currentPassword = entered
            }
        }
    }

    /// Extracts an archive with interactive password prompts, wrong-password retry,
    /// and multi-password ZIP support (re-prompts when a cached password fails on a subsequent entry).
    /// Unencrypted archives succeed on the first pass without ever invoking `passwordProvider`.
    public func extractWithPasswordRetry(
        request: ExtractRequest,
        conflictHandler: ConflictHandler? = nil,
        progress: ArchiveProgressHandler? = nil,
        passwordProvider: PasswordProvider
    ) async throws -> AuthenticatedExtractOutcome {
        var currentPassword = request.password
        var knownPasswords: [String] = []
        if let initial = request.password, !initial.isEmpty {
            knownPasswords.append(initial)
        }
        var lastFailedEntry: String?

        while true {
            try Task.checkCancellation()
            let attemptRequest = request.with(password: currentPassword)

            do {
                let result = try await extract(
                    request: attemptRequest,
                    conflictHandler: conflictHandler,
                    progress: progress
                )
                return AuthenticatedExtractOutcome(
                    result: result,
                    lastSuccessfulPassword: currentPassword
                )
            } catch let error as ArchiveError {
                let failedEntry: String?
                let isRetry: Bool

                switch error {
                case .passwordRequired(let entry):
                    failedEntry = entry
                    isRetry = false
                case .wrongPassword(let entry):
                    failedEntry = entry
                    isRetry = true
                default:
                    throw error
                }

                // Detect multi-password ZIP: we already tried at least one password that failed on a different entry,
                // OR we have multiple distinct passwords for entries in the same archive.
                let isMultiPasswordScenario: Bool = {
                    if let prev = lastFailedEntry, let curr = failedEntry, prev != curr, !knownPasswords.isEmpty {
                        return true
                    }
                    if knownPasswords.count >= 2, failedEntry != nil {
                        return true
                    }
                    return false
                }()

                if isMultiPasswordScenario {
                    return try await extractMultiPasswordPerEntry(
                        request: request,
                        initialPasswords: knownPasswords,
                        conflictHandler: conflictHandler,
                        progress: progress,
                        passwordProvider: passwordProvider
                    )
                }

                lastFailedEntry = failedEntry
                let promptMsg: String
                if let failedEntry, !failedEntry.isEmpty {
                    promptMsg = isRetry
                        ? "密码错误（条目：\(failedEntry)），请重新输入密码。"
                        : "条目「\(failedEntry)」受密码保护，请输入密码。"
                } else {
                    promptMsg = isRetry
                        ? "密码错误，请重新输入密码。"
                        : "该压缩包受密码保护，请输入密码。"
                }

                let ctx = PasswordPromptContext(
                    archiveURL: request.archiveURL,
                    entryPath: failedEntry,
                    isRetry: isRetry,
                    message: promptMsg
                )
                guard let entered = await passwordProvider(ctx) else {
                    throw ArchiveError.cancelled
                }
                currentPassword = entered
                if !knownPasswords.contains(entered) {
                    knownPasswords.append(entered)
                }
            }
        }
    }

    /// Fallback for multi-password ZIP archives where different entries use different passwords.
    /// Extracts each file entry into a shared same-volume work directory inside `request.destinationURL`
    /// trying known working passwords first, then runs the unified 4-branch finalization so smart root-folder,
    /// collision naming, symlink verification, and quarantine apply uniformly with zero `/var/folders` copies.
    private func extractMultiPasswordPerEntry(
        request: ExtractRequest,
        initialPasswords: [String],
        conflictHandler: ConflictHandler?,
        progress: ArchiveProgressHandler?,
        passwordProvider: PasswordProvider
    ) async throws -> AuthenticatedExtractOutcome {
        let volumeSet = try resolveAndValidateVolumeSet(for: request.archiveURL)
        let entryURL = volumeSet.entryVolumeURL

        let listing: ArchiveListing
        if let provided = request.listing, !provided.requiresPasswordToList {
            listing = provided
        } else {
            listing = try await list(url: entryURL, password: initialPasswords.first)
        }

        let pathGuard = PathGuard()
        try pathGuard.validateRawPaths(entries: listing.entries, allowLinks: true)

        let targets = resolveSelectedEntries(in: listing, selectedPaths: request.selectedEntryPaths)
            .filter { !$0.isSynthetic }
        try pathGuard.validateDecodedPaths(entries: targets, allowLinks: true)

        let fileTargets = targets.filter { !$0.isDirectory }
        let dirTargets = targets.filter { $0.isDirectory }

        let archiveStem = ArchiveStemExtractor.stem(for: entryURL)
        let quarantineSources = volumeSet.volumeURLs.isEmpty ? [entryURL] : volumeSet.volumeURLs
        let sourceQuarantineData = QuarantinePropagator.readQuarantine(fromAnyOf: quarantineSources)
        let hasUnknownLinkTargets = targets.contains { entry in
            (entry.isSymbolicLink && entry.symbolicLinkTarget == nil)
                || (entry.isHardLink && entry.hardLinkTarget == nil)
        }

        let workDir: ExtractWorkDirectory
        if request.stagingMode == .sameVolumeHidden || hasUnknownLinkTargets {
            workDir = try ExtractWorkDirectory.createHiddenSameVolume(
                in: request.destinationURL,
                prefix: "multipw",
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

        var knownPasswords = initialPasswords
        var allWarnings: [String] = []
        var lastUsedPassword: String? = knownPasswords.last

        do {
            // Materialize explicit empty directories inside the same-volume work directory first
            let fm = FileManager.default
            for dir in dirTargets {
                let dirURL = workDir.currentURL.appendingPathComponent(dir.path)
                try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            }

            for (index, entry) in fileTargets.enumerated() {
                try Task.checkCancellation()
                let baseFraction = Double(index) / Double(max(1, fileTargets.count))
                progress?(ArchiveJobProgress(fractionCompleted: baseFraction, currentPath: entry.path, statusText: nil))

                var succeeded = false
                // First try each known password (never repeating the same failed password for this entry)
                var triedForThisEntry: Set<String> = []
                for candidate in knownPasswords {
                    triedForThisEntry.insert(candidate)
                    do {
                        let perEntryRequest = ExtractRequest(
                            archiveURL: request.archiveURL,
                            listing: listing,
                            selectedEntryPaths: [entry.path],
                            destinationURL: workDir.currentURL,
                            overwritePolicy: .overwriteAll,
                            rootFolderPolicy: .never,
                            collisionNaming: request.collisionNaming,
                            password: candidate,
                            stagingMode: .sameVolumeHidden,
                            onWorkDirectoryCreated: nil
                        )
                        let res = try await extract(
                            request: perEntryRequest,
                            conflictHandler: nil,
                            progress: nil
                        )
                        allWarnings.append(contentsOf: res.warnings)
                        lastUsedPassword = candidate
                        succeeded = true
                        break
                    } catch ArchiveError.wrongPassword, ArchiveError.passwordRequired {
                        continue
                    }
                }

                // If no known password worked for this entry, prompt user specifically for this entry
                var retryCount = 0
                while !succeeded {
                    try Task.checkCancellation()
                    let ctx = PasswordPromptContext(
                        archiveURL: request.archiveURL,
                        entryPath: entry.path,
                        isRetry: retryCount > 0 || !triedForThisEntry.isEmpty,
                        message: retryCount > 0
                            ? "密码错误（条目：\(entry.path)），请重试。"
                            : "条目「\(entry.path)」使用了不同的密码，请输入密码。"
                    )
                    guard let entered = await passwordProvider(ctx) else {
                        throw ArchiveError.cancelled
                    }
                    retryCount += 1

                    do {
                        let perEntryRequest = ExtractRequest(
                            archiveURL: request.archiveURL,
                            listing: listing,
                            selectedEntryPaths: [entry.path],
                            destinationURL: workDir.currentURL,
                            overwritePolicy: .overwriteAll,
                            rootFolderPolicy: .never,
                            collisionNaming: request.collisionNaming,
                            password: entered,
                            stagingMode: .sameVolumeHidden,
                            onWorkDirectoryCreated: nil
                        )
                        let res = try await extract(
                            request: perEntryRequest,
                            conflictHandler: nil,
                            progress: nil
                        )
                        allWarnings.append(contentsOf: res.warnings)
                        if !knownPasswords.contains(entered) {
                            knownPasswords.append(entered)
                        }
                        lastUsedPassword = entered
                        succeeded = true
                    } catch ArchiveError.wrongPassword, ArchiveError.passwordRequired {
                        continue
                    }
                }
            }

            let mover = StagingMover()
            let verifyWarnings = try mover.verifyAndSanitizeStagingTree(
                at: workDir.currentURL,
                onUnsafeSymlink: .removeAndWarn
            )
            allWarnings.append(contentsOf: verifyWarnings)

            let finalResult = try await finalizeWorkDirectory(
                workDir: workDir,
                request: request,
                archiveStem: archiveStem,
                quarantineSources: quarantineSources,
                mover: mover,
                initialWarnings: allWarnings,
                conflictHandler: conflictHandler,
                progress: progress
            )

            return AuthenticatedExtractOutcome(
                result: finalResult,
                lastSuccessfulPassword: lastUsedPassword
            )
        } catch let err as ArchiveError {
            if case .unsafePath = err {
                isSafetyFailure = true
            }
            throw err
        }
    }
}
