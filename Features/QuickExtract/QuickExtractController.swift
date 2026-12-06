import Foundation
import AppKit
import OSLog
import Domain
import ArchiveKit

/// Serial queue controller for "Quick Extract" (Finder double-click / Open With extraction).
/// Coordinates deduplication, smart single-root extraction with `name 2` collision naming,
/// compact HUD animation cadence, password prompts, summary error alerts, Finder reveal,
/// and update suppression without touching any SwiftUI `Window` scene.
@MainActor
final class QuickExtractController {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "quickExtract")
    private static let progressUpdateMinInterval: Duration = .milliseconds(33) // ~30 Hz

    private struct QueuedItem {
        let canonicalKey: String
        let volumeSet: VolumeSetResolution
    }

    private let settings: AppSettingsStore
    private let passwordStore: any PasswordStore
    private let updateController: UpdateController
    private let hudModel = QuickExtractHUDModel()
    private let passwordPrompt = PasswordPromptController()
    private lazy var panelController = QuickExtractPanelController(
        hudModel: hudModel,
        settings: settings,
        onCancel: { [weak self] in
            self?.cancelCurrentQueue()
        }
    )

    private var pendingQueue: [QueuedItem] = []
    private var activeOrQueuedKeys: Set<String> = []
    private var activeEngine: SevenZipEngine?
    private var isRunning = false
    private var isCancellingQueue = false
    private var isPresentingModalAlert = false
    private var unwritableDirectoryDecisions: [String: UnwritableDestinationDecision] = [:]

    private var activeTask: Task<Void, Never>?
    private var completionTask: Task<Void, Never>?
    private var activeJobToken: UInt64 = 0
    private var lastProgressUpdate: ContinuousClock.Instant?

    private var runOutcomes: [BatchExtractItemOutcome] = []
    private var runStartedAt: Date?
    private var totalEnqueuedInRun: Int = 0
    private var currentItemNumberInRun: Int = 0

    /// Invoked once the queue, completion animation, error alert, and Finder reveal have all finished
    /// and no newly arrived items remain pending.
    var onQueueBecameIdle: (() -> Void)?

    init(
        settings: AppSettingsStore,
        passwordStore: any PasswordStore,
        updateController: UpdateController
    ) {
        self.settings = settings
        self.passwordStore = passwordStore
        self.updateController = updateController
        self.passwordPrompt.onPresentationChanged = { [weak self] isPresenting in
            guard let self else { return }
            if isPresenting {
                self.hudModel.isPausedForPassword = true
                self.panelController.showPasswordPrompt(controller: self.passwordPrompt)
            } else {
                self.panelController.hidePasswordPrompt()
                self.hudModel.isPausedForPassword = false
            }
        }
    }

    var managedWindows: [NSWindow] {
        panelController.managedWindows
    }

    /// Number of archives currently extracting or queued, plus active completion/alert phase.
    var pendingJobsCount: Int {
        pendingQueue.count + (isRunning ? 1 : 0)
    }

    var isActive: Bool {
        isRunning || completionTask != nil || isPresentingModalAlert || !pendingQueue.isEmpty
    }

    /// Filters out non-file URLs and directories so folders dragged to the Dock icon are never passed to `7zz`.
    static func filterExtractableFileURLs(_ urls: [URL]) -> [URL] {
        let fileManager = FileManager.default
        return urls.filter { url in
            guard url.isFileURL else { return false }
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                return !isDirectory.boolValue
            }
            // Keep missing file URLs so the coordinator produces a clear user-facing error.
            return true
        }
    }

    /// Enqueues one or more archive URLs for serial quick extraction.
    /// Deduplicates split volumes to their entry volume and skips archives already active or queued.
    @discardableResult
    func enqueue(urls: [URL], engine: SevenZipEngine) -> Bool {
        let extractableURLs = Self.filterExtractableFileURLs(urls)
        guard !extractableURLs.isEmpty else { return false }

        let resolvedSets = BatchExtractCoordinator.deduplicateArchiveURLs(extractableURLs)
        var addedCount = 0

        for volumeSet in resolvedSets {
            let key = ArchiveWindowRouter.canonicalFileURL(for: volumeSet.entryVolumeURL).path
            if activeOrQueuedKeys.insert(key).inserted {
                pendingQueue.append(QueuedItem(canonicalKey: key, volumeSet: volumeSet))
                addedCount += 1
            } else {
                Self.logger.info("Skipping already queued/active archive: \(volumeSet.entryVolumeURL.lastPathComponent, privacy: .public)")
            }
        }

        guard addedCount > 0 else {
            return isActive
        }

        activeEngine = engine

        // If new items arrive during the completion lid-close / resting hold, cancel auto-dismiss
        // and seamlessly resume extraction within the same HUD session.
        if let completionTask {
            completionTask.cancel()
            self.completionTask = nil
            hudModel.isShowingCompletion = false
            hudModel.completedAt = nil
            runStartedAt = Date()
            totalEnqueuedInRun += addedCount
            startProcessingLoopIfNeeded()
            return true
        }

        if isRunning {
            totalEnqueuedInRun += addedCount
            hudModel.totalCount = totalEnqueuedInRun
            return true
        }

        if isPresentingModalAlert {
            // Re-entrant open arrived while modal alert is displayed; the post-alert
            // finalizer will pick up pendingQueue immediately after the alert dismisses.
            return true
        }

        startProcessingLoopIfNeeded()
        return true
    }

    /// Cancels the active extraction and clears any remaining queued archives (triggered by HUD Cancel button).
    func cancelCurrentQueue() {
        guard isRunning || completionTask != nil || !pendingQueue.isEmpty else { return }
        Self.logger.info("User cancelled quick extract queue")
        isCancellingQueue = true

        let wasInCompletionPhase = (!isRunning && completionTask != nil)
        completionTask?.cancel()
        completionTask = nil

        for queued in pendingQueue {
            activeOrQueuedKeys.remove(queued.canonicalKey)
        }
        pendingQueue.removeAll()

        if passwordPrompt.isPresenting {
            passwordPrompt.cancel()
        }
        activeTask?.cancel()

        if wasInCompletionPhase {
            finalizeRun(outcomes: runOutcomes, wasQueueCancelled: true)
        }
    }

    private func startProcessingLoopIfNeeded() {
        guard !isRunning, !isPresentingModalAlert, !pendingQueue.isEmpty, let engine = activeEngine else {
            return
        }

        isRunning = true
        isCancellingQueue = false
        updateController.isSuppressedForQuickExtract = true

        let isFreshRun = (runStartedAt == nil)
        if isFreshRun {
            runOutcomes = []
            runStartedAt = Date()
            currentItemNumberInRun = 0
            totalEnqueuedInRun = pendingQueue.count
            unwritableDirectoryDecisions.removeAll()
        }

        if let first = pendingQueue.first {
            hudModel.resetForActiveItem(
                archiveName: first.volumeSet.entryVolumeURL.lastPathComponent,
                index: max(1, currentItemNumberInRun + 1),
                total: max(1, totalEnqueuedInRun)
            )
        }
        panelController.showHUD(centerIfNeeded: isFreshRun)

        let coordinator = BatchExtractCoordinator(engine: engine, passwordStore: passwordStore)
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runQueueLoop(using: coordinator)
        }
    }

    private func runQueueLoop(using coordinator: BatchExtractCoordinator) async {
        while !pendingQueue.isEmpty && !isCancellingQueue {
            let item = pendingQueue.removeFirst()
            currentItemNumberInRun += 1
            activeJobToken &+= 1
            let jobToken = activeJobToken
            lastProgressUpdate = nil

            let displayName = item.volumeSet.entryVolumeURL.lastPathComponent
            hudModel.resetForActiveItem(
                archiveName: displayName,
                index: currentItemNumberInRun,
                total: totalEnqueuedInRun
            )

            Self.logger.info("Quick-extracting \(displayName, privacy: .public) (\(self.currentItemNumberInRun, privacy: .public)/\(self.totalEnqueuedInRun, privacy: .public))")

            let options = BatchExtractOptions.quickExtract(
                fallbackEncoding: settings.defaultFallbackEncoding,
                moveToTrashOnSuccess: settings.moveArchiveToTrashAfterExtract
            )

            let outcome = await coordinator.extractSingle(
                volumeSet: item.volumeSet,
                options: options,
                passwordProvider: { [weak self] context in
                    guard let self else { return nil }
                    return await self.requestPasswordOnMainActor(context: context, jobToken: jobToken)
                },
                shouldRememberLastPassword: { [weak self] in
                    await MainActor.run {
                        self?.passwordPrompt.consumeRememberChoice() ?? false
                    }
                },
                onDestinationResolved: { [weak self] resolved in
                    guard resolved.didFallbackFromUnwritableSource else { return }
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isRunning,
                              self.activeJobToken == jobToken,
                              !self.hudModel.isShowingCompletion else { return }
                        self.hudModel.fallbackNoticeText = "原目录不可写，已改至「下载」"
                    }
                },
                unwritableDestinationHandler: { [weak self] context in
                    guard let self else { return .cancel }
                    return await self.resolveUnwritableDestinationOnMainActor(context: context, jobToken: jobToken)
                },
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        self?.applyProgressUpdate(progress, jobToken: jobToken)
                    }
                }
            )

            // Immediately remove completed item from dedup set so user can re-extract it later to get `name 2`.
            activeOrQueuedKeys.remove(item.canonicalKey)

            if outcome.succeeded {
                Self.logger.info("Quick extract succeeded for \(displayName, privacy: .public)")
                if !outcome.warnings.isEmpty {
                    let joinedWarnings = outcome.warnings.joined(separator: "; ")
                    Self.logger.warning("Quick extract completed with warnings for \(displayName, privacy: .public): \(joinedWarnings, privacy: .public)")
                }
            } else if outcome.wasCancelled {
                Self.logger.info("Quick extract cancelled for \(displayName, privacy: .public)")
            } else {
                let errDesc = outcome.errorMessage ?? "unknown error"
                Self.logger.error("Quick extract failed for \(displayName, privacy: .public): \(errDesc, privacy: .private)")
            }

            runOutcomes.append(outcome)

            // If user cancelled the whole queue via the HUD button, stop immediately.
            // If user only cancelled a password prompt for one archive, continue with the remaining queue.
            if isCancellingQueue {
                for remaining in pendingQueue {
                    activeOrQueuedKeys.remove(remaining.canonicalKey)
                }
                pendingQueue.removeAll()
                break
            }
        }

        isRunning = false
        activeTask = nil

        let outcomes = runOutcomes
        let succeededOutcomes = outcomes.filter(\.succeeded)
        let shouldPlayCompletionEmblem = !succeededOutcomes.isEmpty && !isCancellingQueue

        if shouldPlayCompletionEmblem {
            playCompletionAnimationThenFinalize(
                outcomes: outcomes,
                succeededCount: succeededOutcomes.count,
                didFallbackToDownloads: succeededOutcomes.contains(where: \.didFallbackToDownloads)
            )
        } else {
            finalizeRun(outcomes: outcomes, wasQueueCancelled: isCancellingQueue)
        }
    }

    private func requestPasswordOnMainActor(
        context: PasswordPromptContext,
        jobToken: UInt64
    ) async -> String? {
        guard isRunning, !isCancellingQueue, activeJobToken == jobToken else {
            return nil
        }

        return await passwordPrompt.requestPassword(context: context)
    }

    private func resolveUnwritableDestinationOnMainActor(
        context: UnwritableDestinationContext,
        jobToken: UInt64
    ) async -> UnwritableDestinationDecision {
        guard isRunning, !isCancellingQueue, activeJobToken == jobToken else {
            return .cancel
        }

        let dirKey = context.sourceDirectoryURL.standardizedFileURL.path
        if let cached = unwritableDirectoryDecisions[dirKey] {
            return cached
        }

        isPresentingModalAlert = true
        defer { isPresentingModalAlert = false }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "原目录不可写"

        let folderName = context.sourceDirectoryURL.lastPathComponent
        let archiveName = context.archiveURL.lastPathComponent

        let decision: UnwritableDestinationDecision
        if context.isDownloadsWritable {
            alert.informativeText = "无法在「\(folderName)」中写入“\(archiveName)”的解压内容。你可以改到「下载」文件夹，或另选可写位置。"
            alert.addButton(withTitle: "解压到「下载」")
            alert.addButton(withTitle: "选择位置…")
            alert.addButton(withTitle: "取消")

            switch alert.runModal() {
            case .alertFirstButtonReturn:
                decision = .useDownloads
            case .alertSecondButtonReturn:
                if let chosen = chooseTemporaryQuickExtractDirectory(startingAt: context.fallbackDownloadsURL) {
                    decision = .chooseDirectory(chosen)
                } else {
                    decision = .cancel
                }
            default:
                decision = .cancel
            }
        } else {
            alert.informativeText = "「\(folderName)」及「下载」文件夹均不可写，请为“\(archiveName)”选择其他可写位置。"
            alert.addButton(withTitle: "选择位置…")
            alert.addButton(withTitle: "取消")

            if alert.runModal() == .alertFirstButtonReturn,
               let chosen = chooseTemporaryQuickExtractDirectory(startingAt: nil) {
                decision = .chooseDirectory(chosen)
            } else {
                decision = .cancel
            }
        }

        if decision != .cancel {
            unwritableDirectoryDecisions[dirKey] = decision
        }
        return decision
    }

    /// Presents a one-off directory picker for unwritable quick-extract fallback without persisting
    /// into `Linglong.lastExtractDestinationPath` (so browser window preferences stay isolated).
    private func chooseTemporaryQuickExtractDirectory(startingAt initialURL: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.title = "选择解压目标位置"
        panel.prompt = "解压到这里"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialURL
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func applyProgressUpdate(_ progress: ArchiveJobProgress, jobToken: UInt64) {
        guard isRunning, activeJobToken == jobToken, !hudModel.isShowingCompletion else {
            return
        }

        let now = ContinuousClock.now
        let isTerminalFraction = (progress.fractionCompleted ?? 0) >= 1.0
        if let last = lastProgressUpdate,
           !isTerminalFraction,
           last.duration(to: now) < Self.progressUpdateMinInterval {
            return
        }
        lastProgressUpdate = now

        hudModel.fractionCompleted = progress.fractionCompleted
        hudModel.currentPath = progress.currentPath
        if let status = progress.statusText, !status.isEmpty {
            hudModel.statusText = status
        }
    }

    private func playCompletionAnimationThenFinalize(
        outcomes: [BatchExtractItemOutcome],
        succeededCount: Int,
        didFallbackToDownloads: Bool
    ) {
        completionTask?.cancel()
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || settings.preferReducedMotion
        let startedAt = runStartedAt ?? Date()

        if reduceMotion {
            hudModel.enterCompletion(
                succeededCount: succeededCount,
                didFallbackToDownloads: didFallbackToDownloads
            )
            let dismissNs = UInt64(LinglongExtractionEmblem.reducedMotionDismissDuration * 1_000_000_000)
            completionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: dismissNs)
                guard let self, !Task.isCancelled else { return }
                self.completionTask = nil
                self.finalizeRun(outcomes: outcomes, wasQueueCancelled: false)
            }
        } else {
            hudModel.fractionCompleted = 1.0
            let elapsed = max(0, Date().timeIntervalSince(startedAt))
            let remainingActive = max(0, LinglongExtractionEmblem.minimumActiveDuration - elapsed)
            let activeNs = UInt64(remainingActive * 1_000_000_000)
            let completionNs = UInt64(LinglongExtractionEmblem.completionDisplayDuration * 1_000_000_000)

            completionTask = Task { @MainActor [weak self] in
                if activeNs > 0 {
                    try? await Task.sleep(nanoseconds: activeNs)
                    guard let self, !Task.isCancelled else { return }
                    _ = self
                }
                guard let self, !Task.isCancelled else { return }
                self.hudModel.enterCompletion(
                    succeededCount: succeededCount,
                    didFallbackToDownloads: didFallbackToDownloads
                )
                try? await Task.sleep(nanoseconds: completionNs)
                guard !Task.isCancelled else { return }
                self.completionTask = nil
                self.finalizeRun(outcomes: outcomes, wasQueueCancelled: false)
            }
        }
    }

    /// Strict post-queue finalization order (P1-5):
    /// 1. Dismiss HUD and reset run accumulators
    /// 2. Present compact error `NSAlert` before Finder reveal so Finder cannot cover the alert
    /// 3. Reveal succeeded output roots in Finder (if enabled & non-empty)
    /// 4. If new items arrived while modal alert was open, start the next run immediately
    /// 5. Otherwise clear update suppression and notify idle hook for auto-quit evaluation
    private func finalizeRun(outcomes: [BatchExtractItemOutcome], wasQueueCancelled: Bool) {
        completionTask?.cancel()
        completionTask = nil
        panelController.hideHUD()

        runOutcomes = []
        runStartedAt = nil
        totalEnqueuedInRun = 0
        currentItemNumberInRun = 0
        isCancellingQueue = false
        unwritableDirectoryDecisions.removeAll()

        let failedOutcomes = outcomes.filter { !$0.succeeded && !$0.wasCancelled }
        let warningOutcomes = outcomes.filter { $0.succeeded && !$0.warnings.isEmpty }
        let extractedRootURLs = outcomes
            .filter(\.succeeded)
            .flatMap(\.extractedRootURLs)

        if !failedOutcomes.isEmpty {
            isPresentingModalAlert = true
            presentErrorSummaryAlert(failedOutcomes: failedOutcomes)
            isPresentingModalAlert = false
        }

        if !warningOutcomes.isEmpty {
            isPresentingModalAlert = true
            presentWarningSummaryAlert(warningOutcomes: warningOutcomes)
            isPresentingModalAlert = false
        }

        if !wasQueueCancelled, settings.revealInFinderWhenDone, !extractedRootURLs.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(extractedRootURLs)
        }

        if !pendingQueue.isEmpty {
            startProcessingLoopIfNeeded()
            return
        }

        updateController.isSuppressedForQuickExtract = false
        onQueueBecameIdle?()
    }

    private func presentErrorSummaryAlert(failedOutcomes: [BatchExtractItemOutcome]) {
        guard !failedOutcomes.isEmpty else { return }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")

        if failedOutcomes.count == 1, let only = failedOutcomes.first {
            let name = only.archiveURL.lastPathComponent
            let reason = sanitizedErrorReason(only.errorMessage)
            alert.messageText = "无法解压“\(name)”"
            alert.informativeText = "\(name)：\(reason)"
        } else {
            alert.messageText = "无法解压 \(failedOutcomes.count) 个压缩包"
            let maxListed = 5
            var lines = failedOutcomes.prefix(maxListed).map { outcome -> String in
                let name = outcome.archiveURL.lastPathComponent
                let reason = sanitizedErrorReason(outcome.errorMessage)
                return "\(name)：\(reason)"
            }
            if failedOutcomes.count > maxListed {
                lines.append("…")
            }
            alert.informativeText = lines.joined(separator: "\n")
        }

        alert.runModal()
    }

    private func presentWarningSummaryAlert(warningOutcomes: [BatchExtractItemOutcome]) {
        guard !warningOutcomes.isEmpty else { return }

        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")

        if warningOutcomes.count == 1, let only = warningOutcomes.first {
            let name = only.archiveURL.lastPathComponent
            alert.messageText = "“\(name)”已解压（含安全提示）"
            alert.informativeText = only.warnings.prefix(5).joined(separator: "\n")
                + (only.warnings.count > 5 ? "\n…" : "")
        } else {
            alert.messageText = "\(warningOutcomes.count) 个压缩包已解压（含安全提示）"
            var lines: [String] = []
            for outcome in warningOutcomes.prefix(5) {
                let name = outcome.archiveURL.lastPathComponent
                let summary = outcome.warnings.first ?? ""
                lines.append("\(name)：\(summary)")
            }
            if warningOutcomes.count > 5 {
                lines.append("…")
            }
            alert.informativeText = lines.joined(separator: "\n")
        }

        alert.runModal()
    }

    private func sanitizedErrorReason(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "未知错误" : trimmed
    }
}
