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

    private static let lastDestinationKey = "MacArchiver.lastExtractDestinationPath"

    var isPresentingOptions = false
    var extractSelectedOnly = false
    var destinationURL: URL
    var overwritePolicy: OverwritePolicy = .ask
    var revealInFinderWhenDone = true

    private(set) var isExtracting = false
    private(set) var progress = ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "准备解压…")
    var pendingConflict: PendingConflict?
    var applyConflictToAll = false

    var lastResult: ExtractResult?
    var lastError: String?

    private var extractTask: Task<Void, Never>?

    init() {
        if let saved = UserDefaults.standard.string(forKey: Self.lastDestinationKey),
           FileManager.default.fileExists(atPath: saved) {
            self.destinationURL = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            self.destinationURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        }
    }

    func presentOptions(selectedOnly: Bool) {
        self.extractSelectedOnly = selectedOnly
        self.lastError = nil
        self.lastResult = nil
        self.isPresentingOptions = true
    }

    func chooseDestinationDirectory() {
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
            UserDefaults.standard.set(url.path, forKey: Self.lastDestinationKey)
        }
    }

    func startExtraction(
        engine: SevenZipEngine,
        archiveURL: URL,
        listing: ArchiveListing,
        selectedPaths: Set<String>?,
        password: String?,
        onPasswordError: ((ArchiveError) -> Void)? = nil
    ) {
        UserDefaults.standard.set(destinationURL.path, forKey: Self.lastDestinationKey)
        isPresentingOptions = false
        isExtracting = true
        lastError = nil
        lastResult = nil
        applyConflictToAll = false
        progress = listing.usesCompressedTarPipeline
            ? .indeterminate(statusText: "正在流式解压…")
            : ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在准备…")

        let request = ExtractRequest(
            archiveURL: archiveURL,
            listing: listing,
            selectedEntryPaths: extractSelectedOnly ? selectedPaths : nil,
            destinationURL: destinationURL,
            overwritePolicy: overwritePolicy,
            password: password
        )
        let shouldReveal = revealInFinderWhenDone

        extractTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await engine.extract(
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
                    }
                )
                guard !Task.isCancelled else { return }
                self.isExtracting = false
                self.lastResult = result
                if shouldReveal {
                    NSWorkspace.shared.activateFileViewerSelecting([result.destinationURL])
                }
            } catch is CancellationError {
                self.isExtracting = false
            } catch ArchiveError.cancelled {
                self.isExtracting = false
            } catch let archiveError as ArchiveError {
                self.isExtracting = false
                switch archiveError {
                case .passwordRequired, .wrongPassword:
                    if let onPasswordError {
                        onPasswordError(archiveError)
                    } else {
                        self.lastError = archiveError.localizedDescription
                    }
                default:
                    self.lastError = archiveError.localizedDescription
                }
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
