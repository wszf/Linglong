import Foundation
import AppKit
import Observation
import OSLog
import Domain
import EngineHost
import ArchiveKit

public enum EntrySortKey: String, Sendable {
    case name
    case size
    case packedSize
    case modified
}

@MainActor
@Observable
final class ArchiveSession: Identifiable {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "session")

    let id: UUID
    let engine: SevenZipEngine?
    let settings: AppSettingsStore
    let passwordStore: any PasswordStore
    let extractVM = ExtractViewModel()
    let testVM = TestArchiveViewModel()
    let passwordPrompt = PasswordPromptController()
    let quickLookBridge = QuickLookPanelBridge()

    private(set) var archiveURL: URL?
    private(set) var volumeURLs: [URL] = []
    private(set) var isNestedTemporaryArchive: Bool = false
    /// For nested temporary archives (D8), points to the outermost user source archive's directory (never the temp dir).
    private(set) var originDirectoryURL: URL?
    private(set) var nestedKey: NestedArchiveKey?
    private(set) var listing: ArchiveListing?
    var cachedPassword: String?
    var selectedFilenameEncoding: FilenameEncoding = .auto
    var hasUserConfirmedEncoding: Bool = false
    var searchQuery: String = "" {
        didSet {
            pruneSelectionToVisibleEntries()
        }
    }
    var isSearchFieldActive: Bool = false
    var currentDirectoryPath: String = "" {
        didSet {
            if currentDirectoryPath != oldValue {
                pruneSelectionToVisibleEntries()
            }
        }
    }
    var selectedEntryPaths: Set<String> = []
    var sortKey: EntrySortKey = .name
    var sortAscending: Bool = true

    private(set) var isLoading: Bool = false
    private(set) var isDragOutBusy: Bool = false
    private(set) var dragOutStatusText: String?
    private(set) var errorMessage: String?
    var isOpeningNestedArchive: Bool = false
    var nestedOpenError: String?
    var isPreparingQuickLook: Bool = false
    var quickLookError: String?

    /// Prompt hook for encrypted drag-out (C6).
    var requestPasswordForDragOut: ((_ entryPath: String?, _ wasWrongPassword: Bool) async -> String?)?

    private var activeDragOutCount = 0
    private var activeTask: Task<Void, Never>?
    private var quickLookTask: Task<Void, Never>?
    private var ownedNestedArchive: ExtractedNestedArchive?

    init(
        id: UUID = UUID(),
        engine: SevenZipEngine?,
        settings: AppSettingsStore = AppSettingsStore(),
        passwordStore: any PasswordStore = LegacyKeychainPasswordStore()
    ) {
        self.id = id
        self.engine = engine
        self.settings = settings
        self.passwordStore = passwordStore
        self.requestPasswordForDragOut = { [weak self] entryPath, wasWrong in
            guard let self, let url = self.archiveURL else { return nil }
            let message = wasWrong
                ? "密码错误，请重新输入密码以拖出文件。"
                : "该文件受密码保护，请输入密码以拖出解压。"
            return await self.passwordPrompt.requestPassword(
                archiveName: url.lastPathComponent,
                entryPath: entryPath,
                isRetry: wasWrong,
                message: message
            )
        }
    }

    var windowTitle: String {
        if let archiveURL {
            return archiveURL.lastPathComponent
        }
        return "玲珑"
    }

    var pathComponents: [(title: String, path: String)] {
        guard !currentDirectoryPath.isEmpty else { return [] }
        let parts = currentDirectoryPath.split(separator: "/", omittingEmptySubsequences: true)
        var result: [(String, String)] = []
        var acc = ""
        for part in parts {
            acc = acc.isEmpty ? String(part) : "\(acc)/\(part)"
            result.append((String(part), acc))
        }
        return result
    }

    var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var displayedRootNodes: [ArchiveNode] {
        guard let listing else { return [] }
        return listing.filteredTreeNodes(query: searchQuery)
    }

    var displayedEntries: [ArchiveEntry] {
        guard let listing else { return [] }
        let raw = isSearching
            ? listing.filteredSubtreeEntries(underDirectory: currentDirectoryPath, query: searchQuery)
            : listing.children(ofDirectory: currentDirectoryPath)
        return raw.sorted { lhs, rhs in
            // Always keep folders above files
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let comparison: ComparisonResult
            switch sortKey {
            case .name:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.uncompressedSize == rhs.uncompressedSize {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = lhs.uncompressedSize < rhs.uncompressedSize ? .orderedAscending : .orderedDescending
                }
            case .packedSize:
                let lp = lhs.packedSize ?? 0
                let rp = rhs.packedSize ?? 0
                if lp == rp {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = lp < rp ? .orderedAscending : .orderedDescending
                }
            case .modified:
                let ld = lhs.modified ?? .distantPast
                let rd = rhs.modified ?? .distantPast
                if ld == rd {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = ld < rd ? .orderedAscending : .orderedDescending
                }
            }
            return sortAscending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
        }
    }

    var selectedEntries: [ArchiveEntry] {
        guard let listing else { return [] }
        return selectedEntryPaths.compactMap { listing.entriesByPath[$0] }
    }

    var selectedSingleNestedArchiveEntry: ArchiveEntry? {
        guard selectedEntryPaths.count == 1,
              let path = selectedEntryPaths.first,
              let entry = listing?.entriesByPath[path],
              NestedArchiveManager.isOpenableNestedArchive(entry: entry) else {
            return nil
        }
        return entry
    }

    func open(
        url: URL,
        password: String? = nil,
        nestedArchive: ExtractedNestedArchive? = nil
    ) {
        let volumeResolution = VolumeSetResolver.resolve(url: url)
        let standardized = volumeResolution.entryVolumeURL.standardizedFileURL
        activeTask?.cancel()

        if let previous = ownedNestedArchive, previous !== nestedArchive {
            previous.cleanup()
        }
        ownedNestedArchive = nestedArchive
        if let nestedArchive {
            isNestedTemporaryArchive = true
            originDirectoryURL = nestedArchive.originDirectoryURL
            nestedKey = nestedArchive.key
        } else if archiveURL != standardized {
            isNestedTemporaryArchive = false
            originDirectoryURL = nil
            nestedKey = nil
        }

        if archiveURL != standardized {
            cachedPassword = nil
            selectedFilenameEncoding = .auto
            hasUserConfirmedEncoding = false
        }
        self.archiveURL = standardized
        self.volumeURLs = volumeResolution.volumeURLs
        self.errorMessage = nil
        self.isLoading = true
        self.searchQuery = ""
        self.selectedEntryPaths = []
        self.currentDirectoryPath = ""

        if NestedArchiveManager.shouldRecordRecentDocument(isNestedTemporaryArchive: isNestedTemporaryArchive) {
            NSDocumentController.shared.noteNewRecentDocumentURL(standardized)
        }

        guard let engine else {
            self.isLoading = false
            self.errorMessage = "未找到可用的官方 7zz 引擎。"
            return
        }

        let storedPassword: String? = {
            if let explicit = password ?? cachedPassword {
                return explicit
            }
            guard let fp = ArchiveFingerprint.compute(for: standardized) else { return nil }
            return passwordStore.retrievePassword(forFingerprint: fp)
        }()
        let initialPassword = storedPassword
        let desiredEncoding = selectedFilenameEncoding
        let fallbackEncoding = settings.defaultFallbackEncoding
        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (result, usedPassword) = try await engine.listWithPasswordRetry(
                    url: standardized,
                    initialPassword: initialPassword,
                    filenameEncoding: desiredEncoding,
                    fallbackEncoding: fallbackEncoding,
                    passwordProvider: { [weak self] ctx in
                        guard let self else { return nil }
                        return await self.passwordPrompt.requestPassword(context: ctx)
                    }
                )
                guard !Task.isCancelled else { return }
                self.listing = result
                self.volumeURLs = result.volumeURLs
                if let usedPassword {
                    self.cachedPassword = usedPassword
                    self.persistPasswordIfRequested(usedPassword, for: standardized)
                }
                self.isLoading = false
                self.errorMessage = nil
                let sampleEntries = result.entries.prefix(5).map(\.path).joined(separator: ", ")
                Self.logger.info("Listed \(standardized.lastPathComponent, privacy: .public) [\(result.format.displayName, privacy: .public)] entries=\(result.entries.count, privacy: .public) sample=[\(sampleEntries, privacy: .public)]")
            } catch is CancellationError {
                self.isLoading = false
            } catch ArchiveError.cancelled {
                // User cancelled encrypted-header password prompt -> show placeholder with "输入密码解锁" button
                self.isLoading = false
                if self.listing == nil {
                    self.listing = ArchiveListing.passwordRequired(
                        archiveURL: standardized,
                        format: ArchiveFormat.detect(from: standardized)
                    )
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.listing = nil
                self.isLoading = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    var needsGarbledEncodingWarningBeforeExtract: Bool {
        guard let listing else { return false }
        return listing.supportsFilenameEncodingSelection && listing.looksGarbled && !hasUserConfirmedEncoding
    }

    var encodingMenuLabel: String {
        guard let listing, listing.supportsFilenameEncodingSelection else {
            return "编码：Unicode"
        }
        if listing.selectedEncoding == .auto {
            return "编码：自动 (\(listing.resolvedEncoding.shortName))"
        }
        return "编码：\(listing.selectedEncoding.shortName)"
    }

    /// Short label for the native toolbar encoding menu (e.g. "自动", "GB18030", "Unicode").
    var encodingToolbarLabel: String {
        guard let listing, listing.supportsFilenameEncodingSelection else {
            return "Unicode"
        }
        return listing.selectedEncoding.shortName
    }

    /// Detailed tooltip for the toolbar encoding menu, showing resolved encoding when auto-detected.
    var encodingToolbarHelp: String {
        guard let listing, listing.supportsFilenameEncodingSelection else {
            return "\(encodingMenuLabel)（7z / RAR 等自带 Unicode 格式无需切换）"
        }
        return "\(encodingMenuLabel) — 切换 ZIP 文件名编码"
    }

    /// Re-decodes current ZIP listing immediately in memory without re-running 7zz.
    /// Strict no-op for non-ZIP formats (7z / RAR / RAR5 / etc.).
    func selectFilenameEncoding(_ encoding: FilenameEncoding) {
        guard let currentListing = listing, currentListing.supportsFilenameEncodingSelection else {
            return
        }
        selectedFilenameEncoding = encoding
        hasUserConfirmedEncoding = true

        let updated = SevenZipEngine.redecode(
            listing: currentListing,
            encoding: encoding,
            fallbackEncoding: settings.defaultFallbackEncoding
        )
        self.listing = updated

        if !currentDirectoryPath.isEmpty && updated.entriesByPath[currentDirectoryPath] == nil {
            currentDirectoryPath = ""
        }
        selectedEntryPaths = selectedEntryPaths.filter { updated.entriesByPath[$0] != nil }
    }

    /// Looks up in-memory cached password or Keychain password for current archive (never blocks on Keychain failure).
    func resolvedInitialPassword() -> String? {
        if let cachedPassword, !cachedPassword.isEmpty {
            return cachedPassword
        }
        guard let url = archiveURL, let fp = ArchiveFingerprint.compute(for: url) else {
            return nil
        }
        return passwordStore.retrievePassword(forFingerprint: fp)
    }

    /// Persists a verified password into Keychain ONLY if the user checked "记住此压缩包的密码" on the prompt.
    func persistPasswordIfRequested(_ password: String?, for url: URL? = nil) {
        let shouldRemember = passwordPrompt.consumeRememberChoice()
        guard shouldRemember,
              let password, !password.isEmpty,
              let targetURL = url ?? archiveURL,
              let fp = ArchiveFingerprint.compute(for: targetURL) else {
            return
        }
        passwordStore.savePassword(password, forFingerprint: fp, archiveLabel: targetURL.lastPathComponent)
    }

    func unlockEncryptedArchive() {
        guard let archiveURL else { return }
        open(url: archiveURL, password: nil)
    }

    func reload() {
        guard let archiveURL else { return }
        open(url: archiveURL, password: cachedPassword, nestedArchive: ownedNestedArchive)
    }

    func clearSearch() {
        searchQuery = ""
    }

    func pruneSelectionToVisibleEntries() {
        let pruned = ArchiveListing.prunedSelection(selectedEntryPaths, visibleEntries: displayedEntries)
        if pruned != selectedEntryPaths {
            selectedEntryPaths = pruned
        }
    }

    func navigateTo(directoryPath: String) {
        currentDirectoryPath = directoryPath
        selectedEntryPaths = []
    }

    func navigateUp() {
        guard !currentDirectoryPath.isEmpty else { return }
        if let slash = currentDirectoryPath.lastIndex(of: "/") {
            currentDirectoryPath = String(currentDirectoryPath[..<slash])
        } else {
            currentDirectoryPath = ""
        }
        selectedEntryPaths = []
    }

    func activate(entry: ArchiveEntry) {
        if entry.isDirectory {
            navigateTo(directoryPath: entry.path)
        }
    }

    func setDragOutBusy(_ busy: Bool, itemName: String? = nil) {
        if busy {
            activeDragOutCount += 1
            isDragOutBusy = true
            dragOutStatusText = itemName.map { "正在拖出「\($0)」…" } ?? "正在拖出解压…"
        } else {
            activeDragOutCount = max(0, activeDragOutCount - 1)
            if activeDragOutCount == 0 {
                isDragOutBusy = false
                dragOutStatusText = nil
            }
        }
    }

    var selectedSinglePreviewableEntry: ArchiveEntry? {
        guard selectedEntryPaths.count == 1,
              let path = selectedEntryPaths.first,
              let entry = listing?.entriesByPath[path],
              QuickLookPreviewExtractor.isPreviewable(entry: entry) else {
            return nil
        }
        return entry
    }

    func toggleQuickLook() {
        let decision = QuickLookPreviewExtractor.decideToggle(
            isPanelVisible: quickLookBridge.isPanelVisible,
            isSearchFieldActive: isSearchFieldActive,
            selectedEntries: selectedEntries
        )

        switch decision {
        case .ignore:
            return
        case .closePanel:
            cancelQuickLookPreparation()
            quickLookBridge.closePanelAndCleanup()
        case .openPreview(let entry):
            previewEntry(entry)
        }
    }

    func cancelQuickLookPreparation() {
        quickLookTask?.cancel()
        quickLookTask = nil
        isPreparingQuickLook = false
    }

    private func previewEntry(_ entry: ArchiveEntry) {
        guard let engine, let archiveURL, let listing else { return }

        quickLookTask?.cancel()
        quickLookError = nil
        isPreparingQuickLook = true

        let extractor = QuickLookPreviewExtractor()
        let initialPassword = resolvedInitialPassword()

        quickLookTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isPreparingQuickLook = false }

            var currentPassword = initialPassword
            var attemptedWrong = false

            while true {
                if Task.isCancelled { return }
                do {
                    let item = try await extractor.extractForPreview(
                        engine: engine,
                        archiveURL: archiveURL,
                        listing: listing,
                        entry: entry,
                        password: currentPassword
                    )
                    if Task.isCancelled {
                        item.cleanup()
                        return
                    }
                    if let currentPassword {
                        self.cachedPassword = currentPassword
                        self.persistPasswordIfRequested(currentPassword, for: archiveURL)
                    }
                    self.quickLookBridge.show(item: item)
                    return
                } catch is CancellationError {
                    return
                } catch let error as ArchiveError {
                    switch error {
                    case .passwordRequired(let failedEntry), .wrongPassword(let failedEntry):
                        let isWrong = (currentPassword != nil) || attemptedWrong
                        let msg = isWrong
                            ? "密码错误，请重新输入密码以快速查看文件。"
                            : "该文件受密码保护，请输入密码以快速查看。"
                        if let entered = await self.passwordPrompt.requestPassword(
                            archiveName: archiveURL.lastPathComponent,
                            entryPath: failedEntry ?? entry.path,
                            isRetry: isWrong,
                            message: msg
                        ) {
                            currentPassword = entered
                            attemptedWrong = true
                            continue
                        } else {
                            return
                        }
                    case .cancelled:
                        return
                    default:
                        self.quickLookError = error.localizedDescription
                        return
                    }
                } catch {
                    self.quickLookError = error.localizedDescription
                    return
                }
            }
        }
    }

    func cancelActiveWork() {
        activeTask?.cancel()
        activeTask = nil
        cancelQuickLookPreparation()
        extractVM.cancelExtraction()
        testVM.cancel()
        passwordPrompt.cancel()
        cachedPassword = nil
    }

    /// Cleans up ONLY this session's own isolated temporary resources when THIS window closes (D8 + D11).
    /// Never affects parent or child nested windows.
    func cleanupOwnedResources() {
        cancelActiveWork()
        quickLookBridge.closePanelAndCleanup()
        if let owned = ownedNestedArchive {
            ownedNestedArchive = nil
            owned.cleanup()
        }
    }
}
