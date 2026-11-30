import Foundation
import Domain
import EngineHost

public enum BatchExtractDestinationMode: Sendable, Equatable {
    case currentFolder
    case desktop(URL)
    case customDirectory(URL)
}

public struct BatchExtractOptions: Sendable, Equatable {
    public let destinationMode: BatchExtractDestinationMode
    public let rootFolderPolicy: RootFolderPolicy
    public let overwritePolicy: OverwritePolicy
    public let fallbackEncoding: FilenameEncoding
    public let moveToTrashOnSuccess: Bool
    public let fallbackDownloadsDirectory: URL

    public init(
        destinationMode: BatchExtractDestinationMode,
        rootFolderPolicy: RootFolderPolicy = .whenMultipleTopLevel,
        overwritePolicy: OverwritePolicy = .autoRename,
        fallbackEncoding: FilenameEncoding = .gb18030,
        moveToTrashOnSuccess: Bool = false,
        fallbackDownloadsDirectory: URL = ExtractDestinationResolver.defaultDownloadsDirectory()
    ) {
        self.destinationMode = destinationMode
        self.rootFolderPolicy = rootFolderPolicy
        self.overwritePolicy = overwritePolicy
        self.fallbackEncoding = fallbackEncoding
        self.moveToTrashOnSuccess = moveToTrashOnSuccess
        self.fallbackDownloadsDirectory = fallbackDownloadsDirectory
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
    public let errorMessage: String?
    public let usedFallbackEncoding: Bool
    public let extractedRootURLs: [URL]
    public let trashNotice: String?

    public init(
        archiveURL: URL,
        destinationURL: URL?,
        succeeded: Bool,
        errorMessage: String? = nil,
        usedFallbackEncoding: Bool = false,
        extractedRootURLs: [URL] = [],
        trashNotice: String? = nil
    ) {
        self.archiveURL = archiveURL
        self.destinationURL = destinationURL
        self.succeeded = succeeded
        self.errorMessage = errorMessage
        self.usedFallbackEncoding = usedFallbackEncoding
        self.extractedRootURLs = extractedRootURLs
        self.trashNotice = trashNotice
    }
}

public struct BatchExtractSummary: Sendable, Equatable {
    public let outcomes: [BatchExtractItemOutcome]
    public let wasCancelled: Bool

    public var succeededCount: Int { outcomes.filter(\.succeeded).count }
    public var failedCount: Int { outcomes.filter { !$0.succeeded }.count }
    public var anyUsedFallbackEncoding: Bool { outcomes.contains(where: \.usedFallbackEncoding) }
    public var allExtractedRootURLs: [URL] { outcomes.flatMap(\.extractedRootURLs) }
    public var notices: [String] {
        var list: [String] = []
        if anyUsedFallbackEncoding {
            list.append("部分文件名按默认编码解码")
        }
        for outcome in outcomes {
            if let notice = outcome.trashNotice {
                list.append(notice)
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

    public func runBatch(
        urls: [URL],
        options: BatchExtractOptions,
        passwordProvider: @escaping PasswordProvider = { _ in nil },
        shouldRememberLastPassword: (@Sendable () async -> Bool)? = nil,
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

            let entryURL = volumeSet.entryVolumeURL
            let displayName = entryURL.lastPathComponent
            onProgress?(BatchExtractProgress(
                currentIndex: index + 1,
                totalCount: total,
                currentArchiveName: displayName,
                itemProgress: ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在读取…")
            ))

            // Determine destination directory for this archive
            let destinationDir: URL
            switch options.destinationMode {
            case .currentFolder:
                let resolved = ExtractDestinationResolver.resolve(
                    preference: .archiveDirectory,
                    archiveURL: entryURL,
                    originDirectoryURL: nil,
                    lastUsedDirectoryURL: nil,
                    downloadsDirectoryURL: options.fallbackDownloadsDirectory
                )
                destinationDir = resolved.url
            case .desktop(let desktopURL):
                destinationDir = desktopURL
            case .customDirectory(let customURL):
                destinationDir = customURL
            }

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
                    password: usedListPassword ?? storedPassword
                )

                let extractOutcome = try await engine.extractWithPasswordRetry(
                    request: request,
                    conflictHandler: nil,
                    progress: { jobProgress in
                        onProgress?(BatchExtractProgress(
                            currentIndex: index + 1,
                            totalCount: total,
                            currentArchiveName: displayName,
                            itemProgress: jobProgress
                        ))
                    },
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

                outcomes.append(
                    BatchExtractItemOutcome(
                        archiveURL: entryURL,
                        destinationURL: destinationDir,
                        succeeded: true,
                        usedFallbackEncoding: listing.usedFallbackEncoding,
                        extractedRootURLs: extractOutcome.result.extractedRootURLs,
                        trashNotice: trashNotice
                    )
                )
            } catch is CancellationError {
                cancelled = true
                break
            } catch ArchiveError.cancelled {
                cancelled = true
                break
            } catch {
                // Single-archive failure does NOT interrupt remaining items in the batch!
                outcomes.append(
                    BatchExtractItemOutcome(
                        archiveURL: entryURL,
                        destinationURL: destinationDir,
                        succeeded: false,
                        errorMessage: error.localizedDescription
                    )
                )
            }
        }

        return BatchExtractSummary(outcomes: outcomes, wasCancelled: cancelled)
    }
}
