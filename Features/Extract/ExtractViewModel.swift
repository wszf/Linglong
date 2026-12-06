import Foundation
import AppKit
import Observation
import Domain
import ArchiveKit

@MainActor
@Observable
final class ExtractViewModel {
    struct PendingConflict: Identifiable {
        let id = UUID()
        let conflict: ExtractionConflict
        let continuation: CheckedContinuation<ConflictResolution, Never>
    }

    private static let lastDestinationKey = "Linglong.lastExtractDestinationPath"
    private static let legacyLastDestinationKey = "MacArchiver.lastExtractDestinationPath"

    private static func storedLastDestinationPath() -> String? {
        AppSettingsStore.migrateLegacyKeysIfNeeded(in: .standard)
        return UserDefaults.standard.string(forKey: lastDestinationKey)
            ?? UserDefaults.standard.string(forKey: legacyLastDestinationKey)
    }


    var isPresentingOptions = false
    var extractSelectedOnly = false
    var destinationURL: URL
    var overwritePolicy: OverwritePolicy = .ask
    var rootFolderPolicy: RootFolderPolicy = .whenMultipleTopLevel
    var revealInFinderWhenDone = true
    var moveArchiveToTrashAfterExtract = false
    var destinationFallbackNotice: String?

    private(set) var isExtracting = false
    private(set) var progress = ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "准备解压…")
    var pendingConflict: PendingConflict?
    var applyConflictToAll = false

    var lastResult: ExtractResult?
    var lastError: String?
    var lastNotice: String?

    private var extractTask: Task<Void, Never>?

    init() {
        if let saved = Self.storedLastDestinationPath(),
           FileManager.default.fileExists(atPath: saved) {
            self.destinationURL = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            self.destinationURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        }
    }

    func presentOptions(
        selectedOnly: Bool,
        archiveURL: URL? = nil,
        originDirectoryURL: URL? = nil,
        settings: AppSettingsStore? = nil
    ) {
        self.extractSelectedOnly = selectedOnly
        self.lastError = nil
        self.lastNotice = nil
        self.lastResult = nil
        self.destinationFallbackNotice = nil

        if let settings {
            self.rootFolderPolicy = settings.defaultRootFolderPolicy
            self.revealInFinderWhenDone = settings.revealInFinderWhenDone
            self.moveArchiveToTrashAfterExtract = selectedOnly ? false : settings.moveArchiveToTrashAfterExtract
        } else if selectedOnly {
            self.moveArchiveToTrashAfterExtract = false
        }

        if let archiveURL {
            let lastUsed = Self.storedLastDestinationPath().map {
                URL(fileURLWithPath: $0, isDirectory: true)
            }
            let pref = settings?.defaultDestinationPreference ?? .archiveDirectory
            let resolved = ExtractDestinationResolver.resolve(
                preference: pref,
                archiveURL: archiveURL,
                originDirectoryURL: originDirectoryURL,
                lastUsedDirectoryURL: lastUsed
            )
            self.destinationURL = resolved.url
            if resolved.didFallbackFromUnwritableSource {
                self.destinationFallbackNotice = "原压缩包所在目录只读或不可写，已自动回落至「\(resolved.url.lastPathComponent)」。"
            }
            if resolved.requiresUserPrompt {
                if !chooseDestinationDirectory() {
                    return
                }
            }
        }

        self.isPresentingOptions = true
    }

    @discardableResult
    func chooseDestinationDirectory() -> Bool {
        let panel = NSOpenPanel()
        panel.title = "选择解压目标目录"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = destinationURL

        if panel.runModal() == .OK, let url = panel.url {
            self.destinationURL = url
            self.destinationFallbackNotice = nil
            UserDefaults.standard.set(url.path, forKey: Self.lastDestinationKey)
            return true
        }
        return false
    }

    func startExtraction(
        engine: SevenZipEngine,
        archiveURL: URL,
        listing: ArchiveListing,
        selectedPaths: Set<String>?,
        password: String?,
        isNestedTemporaryArchive: Bool = false,
        passwordProvider: @escaping PasswordProvider,
        onPasswordUpdated: (@MainActor (String?) -> Void)? = nil
    ) {
        UserDefaults.standard.set(destinationURL.path, forKey: Self.lastDestinationKey)
        isPresentingOptions = false
        isExtracting = true
        lastError = nil
        lastNotice = nil
        lastResult = nil
        applyConflictToAll = false
        progress = listing.usesCompressedTarPipeline
            ? .indeterminate(statusText: "正在流式解压…")
            : ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在准备…")

        let isSelectedOnly = extractSelectedOnly
        let request = ExtractRequest(
            archiveURL: archiveURL,
            listing: listing,
            selectedEntryPaths: isSelectedOnly ? selectedPaths : nil,
            destinationURL: destinationURL,
            overwritePolicy: overwritePolicy,
            rootFolderPolicy: rootFolderPolicy,
            password: password
        )
        let shouldReveal = revealInFinderWhenDone
        let shouldTrash = moveArchiveToTrashAfterExtract && !isSelectedOnly && !isNestedTemporaryArchive
        let volumesToTrash = listing.volumeURLs

        extractTask = Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await engine.extractWithPasswordRetry(
                    request: request,
                    conflictHandler: { [weak self] conflict in
                        guard let self else {
                            return ConflictResolution(action: .cancel, applyToAll: false)
                        }
                        return await self.promptConflict(conflict)
                    },
                    progress: { [weak self] update in
                        Task { @MainActor [weak self] in
                            self?.progress = update
                        }
                    },
                    passwordProvider: passwordProvider
                )
                guard !Task.isCancelled else { return }
                self.isExtracting = false
                self.lastResult = outcome.result
                if let usedPassword = outcome.lastSuccessfulPassword {
                    onPasswordUpdated?(usedPassword)
                }

                var noticeParts: [String] = []
                if !outcome.result.warnings.isEmpty {
                    noticeParts.append(contentsOf: outcome.result.warnings)
                }

                // D5: Safe post-extraction trash via FileManager.trashItem only (never removeItem)
                if shouldTrash {
                    let trashOutcome = ArchiveTrasher().trashIfEligible(
                        requested: true,
                        volumeURLs: volumesToTrash,
                        result: outcome.result,
                        isSelectedOnly: isSelectedOnly,
                        isNestedTemporaryArchive: isNestedTemporaryArchive
                    )
                    if let warning = trashOutcome.nonFatalWarning {
                        noticeParts.append(warning)
                    } else if let skipped = trashOutcome.skippedReason {
                        noticeParts.append(skipped)
                    }
                }

                if !noticeParts.isEmpty {
                    self.lastNotice = noticeParts.joined(separator: "\n")
                }

                if shouldReveal {
                    let urlsToReveal = outcome.result.extractedRootURLs.isEmpty
                        ? [outcome.result.destinationURL]
                        : outcome.result.extractedRootURLs
                    NSWorkspace.shared.activateFileViewerSelecting(urlsToReveal)
                }
            } catch is CancellationError {
                self.isExtracting = false
            } catch ArchiveError.cancelled {
                self.isExtracting = false
            } catch {
                self.isExtracting = false
                self.lastError = error.localizedDescription
            }
        }
    }

    func cancelExtraction() {
        if let pending = pendingConflict {
            pendingConflict = nil
            pending.continuation.resume(returning: ConflictResolution(action: .cancel, applyToAll: false))
        }
        extractTask?.cancel()
        extractTask = nil
    }

    func resolveConflict(action: ConflictAction) {
        guard let pending = pendingConflict else { return }
        let applyAll = applyConflictToAll
        pendingConflict = nil
        pending.continuation.resume(returning: ConflictResolution(action: action, applyToAll: applyAll))
    }

    private func promptConflict(_ conflict: ExtractionConflict) async -> ConflictResolution {
        await withCheckedContinuation { continuation in
            self.pendingConflict = PendingConflict(conflict: conflict, continuation: continuation)
        }
    }
}
