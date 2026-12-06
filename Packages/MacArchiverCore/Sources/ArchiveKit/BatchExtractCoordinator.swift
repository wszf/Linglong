import Foundation
import Domain
import EngineHost

public enum BatchExtractDestinationMode: Sendable, Equatable {
    case currentFolder
    case desktop(URL)
    case customDirectory(URL)
}

public struct UnwritableDestinationContext: Sendable, Equatable {
    public let archiveURL: URL
    public let sourceDirectoryURL: URL
    public let fallbackDownloadsURL: URL
    public let isDownloadsWritable: Bool

    public init(
        archiveURL: URL,
        sourceDirectoryURL: URL,
        fallbackDownloadsURL: URL,
        isDownloadsWritable: Bool
    ) {
        self.archiveURL = archiveURL
        self.sourceDirectoryURL = sourceDirectoryURL
        self.fallbackDownloadsURL = fallbackDownloadsURL
        self.isDownloadsWritable = isDownloadsWritable
    }
}

public enum UnwritableDestinationDecision: Sendable, Equatable {
    case useDownloads
    case chooseDirectory(URL)
    case cancel
}

public typealias UnwritableDestinationHandler = @Sendable (UnwritableDestinationContext) async -> UnwritableDestinationDecision

public struct BatchExtractOptions: Sendable, Equatable {
    public let destinationMode: BatchExtractDestinationMode
    public let rootFolderPolicy: RootFolderPolicy
    public let overwritePolicy: OverwritePolicy
    public let collisionNaming: CollisionNaming
    public let fallbackEncoding: FilenameEncoding
    public let moveToTrashOnSuccess: Bool
    public let fallbackDownloadsDirectory: URL

    public init(
        destinationMode: BatchExtractDestinationMode,
        rootFolderPolicy: RootFolderPolicy = .whenMultipleTopLevel,
        overwritePolicy: OverwritePolicy = .autoRename,
        collisionNaming: CollisionNaming = .parenthesized,
        fallbackEncoding: FilenameEncoding = .gb18030,
        moveToTrashOnSuccess: Bool = false,
        fallbackDownloadsDirectory: URL = ExtractDestinationResolver.defaultDownloadsDirectory()
    ) {
        self.destinationMode = destinationMode
        self.rootFolderPolicy = rootFolderPolicy
        self.overwritePolicy = overwritePolicy
        self.collisionNaming = collisionNaming
        self.fallbackEncoding = fallbackEncoding
        self.moveToTrashOnSuccess = moveToTrashOnSuccess
        self.fallbackDownloadsDirectory = fallbackDownloadsDirectory
    }

    /// Standard options for Quick Extract ("Open-to-Extract"): always targets the archive's parent
    /// directory with smart single-root rules, auto-rename, and `name 2` collision naming.
    public static func quickExtract(
        fallbackEncoding: FilenameEncoding = .gb18030,
        moveToTrashOnSuccess: Bool = false,
        fallbackDownloadsDirectory: URL = ExtractDestinationResolver.defaultDownloadsDirectory()
    ) -> BatchExtractOptions {
        BatchExtractOptions(
            destinationMode: .currentFolder,
            rootFolderPolicy: .whenMultipleTopLevel,
            overwritePolicy: .autoRename,
            collisionNaming: .spaceIndex,
            fallbackEncoding: fallbackEncoding,
            moveToTrashOnSuccess: moveToTrashOnSuccess,
            fallbackDownloadsDirectory: fallbackDownloadsDirectory
        )
    }
}

public struct BatchExtractProgress: Sendable, Equatable {
    public let currentIndex: Int
    public let totalCount: Int
    public let currentArchiveName: String
    public let itemProgress: ArchiveJobProgress

    public init(
        currentIndex: Int,
        totalCount: Int,
        currentArchiveName: String,
        itemProgress: ArchiveJobProgress
    ) {
        self.currentIndex = currentIndex
        self.totalCount = totalCount
        self.currentArchiveName = currentArchiveName
        self.itemProgress = itemProgress
    }
}

public struct BatchExtractItemOutcome: Sendable, Equatable {
    public let archiveURL: URL
    public let destinationURL: URL?
    public let succeeded: Bool
    public let wasCancelled: Bool
    public let errorMessage: String?
    public let usedFallbackEncoding: Bool
    public let extractedRootURLs: [URL]
    public let trashNotice: String?
    public let didFallbackToDownloads: Bool
    public let warnings: [String]

    public init(
        archiveURL: URL,
        destinationURL: URL?,
        succeeded: Bool,
        wasCancelled: Bool = false,
        errorMessage: String? = nil,
        usedFallbackEncoding: Bool = false,
        extractedRootURLs: [URL] = [],
        trashNotice: String? = nil,
        didFallbackToDownloads: Bool = false,
        warnings: [String] = []
    ) {
        self.archiveURL = archiveURL
        self.destinationURL = destinationURL
        self.succeeded = succeeded
        self.wasCancelled = wasCancelled
        self.errorMessage = errorMessage
        self.usedFallbackEncoding = usedFallbackEncoding
        self.extractedRootURLs = extractedRootURLs
        self.trashNotice = trashNotice
        self.didFallbackToDownloads = didFallbackToDownloads
        self.warnings = warnings
    }
}

public struct BatchExtractSummary: Sendable, Equatable {
    public let outcomes: [BatchExtractItemOutcome]
    public let wasCancelled: Bool

    public var succeededCount: Int { outcomes.filter(\.succeeded).count }
    public var failedCount: Int { outcomes.filter { !$0.succeeded && !$0.wasCancelled }.count }
    public var anyUsedFallbackEncoding: Bool { outcomes.contains(where: \.usedFallbackEncoding) }
    public var allExtractedRootURLs: [URL] { outcomes.flatMap(\.extractedRootURLs) }
    public var notices: [String] {
        var list: [String] = []
        if outcomes.contains(where: \.didFallbackToDownloads) {
            list.append(outcomes.count > 1 ? "原目录不可写，部分项目已解压至「下载」" : "原目录不可写，已解压至「下载」")
        }
        if anyUsedFallbackEncoding {
            list.append("部分文件名按默认编码解码")
        }
        for outcome in outcomes {
            if let notice = outcome.trashNotice {
                list.append(notice)
            }
            for warning in outcome.warnings where !list.contains(warning) {
                list.append(warning)
            }
        }
        return list
    }

    public init(outcomes: [BatchExtractItemOutcome], wasCancelled: Bool = false) {
        self.outcomes = outcomes
        self.wasCancelled = wasCancelled
    }
}

/// Serial batch extraction coordinator for Finder Services & headless multi-archive queues (D6).
/// Reuses `SevenZipEngine`, `VolumeSetResolver`, `ExtractDestinationResolver`, and `ArchiveTrasher` exclusively.
public struct BatchExtractCoordinator: Sendable {
    public let engine: SevenZipEngine
    public let trasher: ArchiveTrasher
    public let passwordStore: (any PasswordStore)?

    public init(
        engine: SevenZipEngine,
        trasher: ArchiveTrasher = ArchiveTrasher(),
        passwordStore: (any PasswordStore)? = nil
    ) {
        self.engine = engine
        self.trasher = trasher
        self.passwordStore = passwordStore
    }

    /// Resolves multi-volume sets and deduplicates by canonical entry volume URL so multi-selecting
    /// `a.part1.rar`, `a.part2.rar`, `a.part3.rar` only enqueues one extraction job.
    public static func deduplicateArchiveURLs(_ urls: [URL]) -> [VolumeSetResolution] {
        var seenCanonicalEntry: Set<String> = []
        var unique: [VolumeSetResolution] = []

        for url in urls {
            let resolution = VolumeSetResolver.resolve(url: url)
            let canonicalKey = ArchiveWindowRouter.canonicalFileURL(for: resolution.entryVolumeURL).path
            if seenCanonicalEntry.insert(canonicalKey).inserted {
                unique.append(resolution)
            }
        }
        return unique
    }

    /// Extracts a single deduplicated archive/volume set, returning an item outcome that distinguishes
    /// cancellation (`wasCancelled`) from failure and exposes unwritable-source fallback metadata and warnings.
    public func extractSingle(
        volumeSet: VolumeSetResolution,
        options: BatchExtractOptions,
        passwordProvider: @escaping PasswordProvider = { _ in nil },
        shouldRememberLastPassword: (@Sendable () async -> Bool)? = nil,
        onDestinationResolved: (@Sendable (ResolvedExtractDestination) -> Void)? = nil,
        unwritableDestinationHandler: UnwritableDestinationHandler? = nil,
        onProgress: (@Sendable (ArchiveJobProgress) -> Void)? = nil
    ) async -> BatchExtractItemOutcome {
        let entryURL = volumeSet.entryVolumeURL
        let displayName = entryURL.lastPathComponent

        let destinationDir: URL
        let didFallbackToDownloads: Bool
        switch options.destinationMode {
        case .currentFolder:
            let resolved = QuickExtractDestinationPolicy.resolveDestination(
                archiveURL: entryURL,
                downloadsDirectoryURL: options.fallbackDownloadsDirectory
            )
            if resolved.didFallbackFromUnwritableSource || resolved.requiresUserPrompt {
                if let unwritableDestinationHandler {
                    let ctx = UnwritableDestinationContext(
                        archiveURL: entryURL,
                        sourceDirectoryURL: entryURL.deletingLastPathComponent().standardizedFileURL,
                        fallbackDownloadsURL: options.fallbackDownloadsDirectory,
                        isDownloadsWritable: !resolved.requiresUserPrompt
                    )
                    let decision = await unwritableDestinationHandler(ctx)
                    switch decision {
                    case .useDownloads:
                        if resolved.requiresUserPrompt {
                            return BatchExtractItemOutcome(
                                archiveURL: entryURL,
                                destinationURL: nil,
                                succeeded: false,
                                errorMessage: "原压缩包所在目录及「下载」文件夹均不可写，请选择其他目标位置。"
                            )
                        }
                        destinationDir = resolved.url
                        didFallbackToDownloads = true
                        onDestinationResolved?(resolved)
                    case .chooseDirectory(let chosenURL):
                        destinationDir = chosenURL
                        didFallbackToDownloads = false
                        onDestinationResolved?(
                            ResolvedExtractDestination(
                                url: chosenURL,
                                requiresUserPrompt: false,
                                didFallbackFromUnwritableSource: false
                            )
                        )
                    case .cancel:
                        return BatchExtractItemOutcome(
                            archiveURL: entryURL,
                            destinationURL: nil,
                            succeeded: false,
                            wasCancelled: true
                        )
                    }
                } else {
                    if resolved.requiresUserPrompt {
                        return BatchExtractItemOutcome(
                            archiveURL: entryURL,
                            destinationURL: nil,
                            succeeded: false,
                            errorMessage: "原压缩包所在目录及「下载」文件夹均不可写，无法完成解压。"
                        )
                    }
                    destinationDir = resolved.url
                    didFallbackToDownloads = resolved.didFallbackFromUnwritableSource
                    onDestinationResolved?(resolved)
                }
            } else {
                destinationDir = resolved.url
                didFallbackToDownloads = false
                onDestinationResolved?(resolved)
            }
        case .desktop(let desktopURL):
            destinationDir = desktopURL
            didFallbackToDownloads = false
        case .customDirectory(let customURL):
            destinationDir = customURL
            didFallbackToDownloads = false
        }

        if Task.isCancelled {
            return BatchExtractItemOutcome(
                archiveURL: entryURL,
                destinationURL: destinationDir,
                succeeded: false,
                wasCancelled: true,
                didFallbackToDownloads: didFallbackToDownloads
            )
        }

        onProgress?(ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在读取…"))

        do {
            let fingerprint = passwordStore != nil ? ArchiveFingerprint.compute(for: entryURL) : nil
            let storedPassword = fingerprint.flatMap { passwordStore?.retrievePassword(forFingerprint: $0) }

            let (listing, usedListPassword) = try await engine.listWithPasswordRetry(
                url: entryURL,
                initialPassword: storedPassword,
                filenameEncoding: .auto,
                fallbackEncoding: options.fallbackEncoding,
                passwordProvider: passwordProvider
            )

            let request = ExtractRequest(
                archiveURL: entryURL,
                listing: listing,
                selectedEntryPaths: nil,
                destinationURL: destinationDir,
                overwritePolicy: options.overwritePolicy,
                rootFolderPolicy: options.rootFolderPolicy,
                collisionNaming: options.collisionNaming,
                password: usedListPassword ?? storedPassword
            )

            let extractOutcome = try await engine.extractWithPasswordRetry(
                request: request,
                conflictHandler: nil,
                progress: onProgress,
                passwordProvider: passwordProvider
            )

            // Save/update password ONLY after extraction succeeded AND user opted to remember it (D9)
            if let finalPassword = extractOutcome.lastSuccessfulPassword,
               !finalPassword.isEmpty,
               let fp = fingerprint,
               let passwordStore,
               let shouldRemember = shouldRememberLastPassword,
               await shouldRemember() {
                passwordStore.savePassword(finalPassword, forFingerprint: fp, archiveLabel: displayName)
            }

            var trashNotice: String?
            if options.moveToTrashOnSuccess {
                let trashResult = trasher.trashIfEligible(
                    requested: true,
                    volumeURLs: listing.volumeURLs,
                    result: extractOutcome.result,
                    isSelectedOnly: false,
                    isNestedTemporaryArchive: false
                )
                trashNotice = trashResult.nonFatalWarning ?? trashResult.skippedReason
            }

            return BatchExtractItemOutcome(
                archiveURL: entryURL,
                destinationURL: destinationDir,
                succeeded: true,
                usedFallbackEncoding: listing.usedFallbackEncoding,
                extractedRootURLs: extractOutcome.result.extractedRootURLs,
                trashNotice: trashNotice,
                didFallbackToDownloads: didFallbackToDownloads,
                warnings: extractOutcome.result.warnings
            )
        } catch is CancellationError {
            return BatchExtractItemOutcome(
                archiveURL: entryURL,
                destinationURL: destinationDir,
                succeeded: false,
                wasCancelled: true,
                didFallbackToDownloads: didFallbackToDownloads
            )
        } catch ArchiveError.cancelled {
            return BatchExtractItemOutcome(
                archiveURL: entryURL,
                destinationURL: destinationDir,
                succeeded: false,
                wasCancelled: true,
                didFallbackToDownloads: didFallbackToDownloads
            )
        } catch {
            return BatchExtractItemOutcome(
                archiveURL: entryURL,
                destinationURL: destinationDir,
                succeeded: false,
                errorMessage: error.localizedDescription,
                didFallbackToDownloads: didFallbackToDownloads
            )
        }
    }

    public func runBatch(
        urls: [URL],
        options: BatchExtractOptions,
        passwordProvider: @escaping PasswordProvider = { _ in nil },
        shouldRememberLastPassword: (@Sendable () async -> Bool)? = nil,
        unwritableDestinationHandler: UnwritableDestinationHandler? = nil,
        onProgress: (@Sendable (BatchExtractProgress) -> Void)? = nil
    ) async -> BatchExtractSummary {
        let queue = Self.deduplicateArchiveURLs(urls)
        let total = queue.count
        var outcomes: [BatchExtractItemOutcome] = []
        outcomes.reserveCapacity(total)
        var cancelled = false

        for (index, volumeSet) in queue.enumerated() {
            if Task.isCancelled {
                cancelled = true
                break
            }

            let displayName = volumeSet.entryVolumeURL.lastPathComponent
            let outcome = await extractSingle(
                volumeSet: volumeSet,
                options: options,
                passwordProvider: passwordProvider,
                shouldRememberLastPassword: shouldRememberLastPassword,
                unwritableDestinationHandler: unwritableDestinationHandler,
                onProgress: { jobProgress in
                    onProgress?(BatchExtractProgress(
                        currentIndex: index + 1,
                        totalCount: total,
                        currentArchiveName: displayName,
                        itemProgress: jobProgress
                    ))
                }
            )

            if outcome.wasCancelled {
                cancelled = true
                break
            }
            outcomes.append(outcome)
        }

        return BatchExtractSummary(outcomes: outcomes, wasCancelled: cancelled)
    }
}
