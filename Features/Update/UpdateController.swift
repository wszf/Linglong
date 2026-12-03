import Foundation
import AppKit
import Observation
import OSLog
import EngineHost
import UpdateKit

@MainActor
@Observable
final class UpdateController {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "update")

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(UpdateCandidate)
        case downloading(UpdateCandidate, DownloadProgress)
        case verifying(UpdateCandidate)
        case readyToInstall(PreparedUpdate)
        case manualInstallRequired(PreparedUpdate, reason: String)
        case installing
        case failed(UpdateError, releasePageURL: URL?)
    }

    private(set) var phase: Phase = .idle {
        didSet { windowController?.refit() }
    }
    let settings: AppSettingsStore
    let currentVersionString: String
    let currentVersion: SemanticVersion?

    @ObservationIgnored private let client: UpdateClient
    @ObservationIgnored private let installer: UpdateInstaller
    @ObservationIgnored private var windowController: UpdateWindowController?
    @ObservationIgnored private var hasStartedLifecycle = false
    @ObservationIgnored private var autoCheckTask: Task<Void, Never>?
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    @ObservationIgnored private var downloadTask: Task<Void, Never>?
    @ObservationIgnored private var shouldPresentCheckResult = false
    @ObservationIgnored private var cachedETag: String?
    @ObservationIgnored private var cachedRelease: GitHubRelease?
    @ObservationIgnored private var isPreviewMode = false
    @ObservationIgnored private var isEndToEndAutoInstall = false
    @ObservationIgnored var isSuppressedForFinderService = false
    @ObservationIgnored var isSuppressedForQuickExtract = false

    private var isAutomaticUpdateSuppressed: Bool {
        isSuppressedForFinderService || isSuppressedForQuickExtract
    }

    var liveWindow: NSWindow? {
        windowController?.liveWindow
    }

    var hasActiveTransfer: Bool {
        switch phase {
        case .downloading, .verifying, .readyToInstall, .installing:
            return true
        case .idle, .checking, .upToDate, .available, .manualInstallRequired, .failed:
            return false
        }
    }

    init(settings: AppSettingsStore) {
        self.settings = settings
        let rawVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentVersionString = (rawVersion?.isEmpty == false) ? rawVersion! : "0.0.0"
        self.currentVersion = rawVersion.flatMap(SemanticVersion.init)

        let config = UpdateClientConfiguration.makeDefault(appVersion: self.currentVersionString)
        let client = UpdateClient(configuration: config)
        self.client = client
        self.installer = UpdateInstaller(client: client)
    }

    var isBusyChecking: Bool {
        if case .checking = phase { return true }
        return false
    }

    /// Idempotent startup hook: cleans stale update caches, reacts to Settings changes,
    /// launches DEBUG preview if requested, or starts the periodic automatic check loop.
    func startAutomaticChecksIfEnabled() {
        guard !hasStartedLifecycle else { return }
        hasStartedLifecycle = true

        // Clean up any leftover staging directories from earlier sessions on a background task.
        let activeStaging = currentStagingDirectoryURL
        Task.detached(priority: .utility) {
            UpdateStaging.cleanupStaleDirectories(keeping: activeStaging)
        }

        settings.onAutomaticallyCheckForUpdatesChanged = { [weak self] enabled in
            guard let self else { return }
            self.updateAutomaticCheckLoop(enabled: enabled)
        }

        #if DEBUG
        if let previewArg = Self.parsePreviewArgument() {
            isPreviewMode = true
            applyPreviewState(previewArg)
            if UserDefaults.standard.string(forKey: "LinglongUpdateAppearance") == "dark" {
                NSApp.appearance = NSAppearance(named: .darkAqua)
            }
            presentUpdateWindow()
            if let snapshotPath = UserDefaults.standard.string(forKey: "LinglongUpdateSnapshot") {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(1.5))
                    self?.windowController?.writeSnapshot(to: URL(fileURLWithPath: snapshotPath))
                    NSApp.terminate(nil)
                }
            }
            return
        }
        // Testing override: check immediately, then download, verify and install without clicks.
        if ProcessInfo.processInfo.environment["LINGLONG_UPDATE_E2E_AUTO_INSTALL"] == "1" {
            isEndToEndAutoInstall = true
            checkForUpdates(userInitiated: true)
            return
        }
        #endif

        updateAutomaticCheckLoop(enabled: settings.automaticallyCheckForUpdates)
    }

    private var currentStagingDirectoryURL: URL? {
        switch phase {
        case .readyToInstall(let prepared), .manualInstallRequired(let prepared, _):
            return prepared.stagingDirectoryURL
        default:
            return nil
        }
    }

    private func updateAutomaticCheckLoop(enabled: Bool) {
        autoCheckTask?.cancel()
        autoCheckTask = nil

        guard enabled, !isPreviewMode else { return }

        autoCheckTask = Task { @MainActor [weak self] in
            // Delay initial check briefly after app launch.
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                guard let self else { return }
                if self.settings.automaticallyCheckForUpdates,
                   !self.isAutomaticUpdateSuppressed,
                   UpdateSchedule.isCheckDue(lastCheck: self.settings.lastUpdateCheck, now: Date()) {
                    self.checkForUpdates(userInitiated: false)
                }
                // Wake hourly to check whether the 24-hour interval has elapsed.
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    func checkForUpdates(userInitiated: Bool) {
        // Preserve in-progress download/verification/ready state without disrupting it.
        switch phase {
        case .downloading, .verifying, .readyToInstall, .manualInstallRequired, .installing:
            if userInitiated {
                presentUpdateWindow()
            }
            return
        case .checking:
            if userInitiated {
                shouldPresentCheckResult = true
                presentUpdateWindow()
            }
            return
        case .idle, .upToDate, .available, .failed:
            break
        }

        guard let currentVersion else {
            Self.logger.error("Invalid or missing CFBundleShortVersionString: \(self.currentVersionString, privacy: .public)")
            if userInitiated {
                phase = .failed(
                    .invalidBundle("无法解析当前应用版本号（\(currentVersionString)）"),
                    releasePageURL: UpdateClientConfiguration.defaultReleasesPageURL
                )
                presentUpdateWindow()
            }
            return
        }

        shouldPresentCheckResult = userInitiated
        phase = .checking
        if userInitiated {
            presentUpdateWindow()
        }

        let etagToSend = (cachedRelease != nil) ? cachedETag : nil
        let client = self.client

        checkTask?.cancel()
        checkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.checkTask = nil }

            do {
                let fetchResult = try await client.fetchLatestRelease(etag: etagToSend)
                try Task.checkCancellation()

                let release: GitHubRelease
                switch fetchResult {
                case .release(let fetched, let etag):
                    self.cachedRelease = fetched
                    self.cachedETag = etag
                    release = fetched
                case .notModified:
                    guard let existing = self.cachedRelease else {
                        self.cachedETag = nil
                        throw UpdateError.invalidRelease
                    }
                    release = existing
                }

                // Record lastUpdateCheck only on a valid 200/304 server response.
                self.settings.lastUpdateCheck = Date()

                // Manual checks ignore skippedVersion; automatic background checks honor it.
                let effectiveSkipped: SemanticVersion? = self.shouldPresentCheckResult
                    ? nil
                    : self.settings.skippedUpdateVersion.flatMap(SemanticVersion.init)

                let decision = try UpdateCandidate.evaluate(
                    release: release,
                    currentVersion: currentVersion,
                    skippedVersion: effectiveSkipped
                )

                switch decision {
                case .available(let candidate):
                    self.phase = .available(candidate)
                    if self.shouldPresentCheckResult || !self.isAutomaticUpdateSuppressed {
                        self.presentUpdateWindow()
                    }
                    #if DEBUG
                    if self.isEndToEndAutoInstall {
                        self.downloadAndInstall()
                    }
                    #endif
                case .skipped:
                    self.phase = self.shouldPresentCheckResult ? .upToDate : .idle
                case .upToDate:
                    self.phase = self.shouldPresentCheckResult ? .upToDate : .idle
                }
            } catch is CancellationError {
                self.phase = .idle
            } catch let error as UpdateError {
                Self.logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if self.shouldPresentCheckResult {
                    self.phase = .failed(error, releasePageURL: UpdateClientConfiguration.defaultReleasesPageURL)
                } else {
                    self.phase = .idle
                }
            } catch {
                Self.logger.error("Update check failed: \(error.localizedDescription, privacy: .public)")
                if self.shouldPresentCheckResult {
                    self.phase = .failed(
                        .network(error.localizedDescription),
                        releasePageURL: UpdateClientConfiguration.defaultReleasesPageURL
                    )
                } else {
                    self.phase = .idle
                }
            }
        }
    }

    func skipThisVersion() {
        guard case .available(let candidate) = phase else { return }
        settings.skippedUpdateVersion = candidate.version.description
        phase = .idle
        closeUpdateWindow()
    }

    func clearSkippedVersion() {
        settings.skippedUpdateVersion = nil
    }

    func remindLater() {
        if case .available = phase {
            phase = .idle
        }
        closeUpdateWindow()
    }

    func downloadAndInstall() {
        guard case .available(let candidate) = phase else { return }

        #if DEBUG
        if isPreviewMode {
            phase = .downloading(
                candidate,
                DownloadProgress(bytesWritten: 11_800_000, totalBytes: candidate.zipAsset.size)
            )
            return
        }
        #endif

        phase = .downloading(
            candidate,
            DownloadProgress(bytesWritten: 0, totalBytes: candidate.zipAsset.size > 0 ? candidate.zipAsset.size : nil)
        )

        let installer = self.installer
        downloadTask?.cancel()
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.downloadTask = nil }

            do {
                let prepared = try await installer.prepare(
                    candidate: candidate,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if case .downloading(let active, _) = self.phase, active == candidate {
                                self.phase = .downloading(candidate, progress)
                            }
                        }
                    },
                    onVerifying: { [weak self] in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            if case .downloading(let active, _) = self.phase, active == candidate {
                                self.phase = .verifying(candidate)
                            }
                        }
                    }
                )

                try Task.checkCancellation()

                switch prepared.installLocationStatus {
                case .writable:
                    self.phase = .readyToInstall(prepared)
                    #if DEBUG
                    if self.isEndToEndAutoInstall {
                        try? await Task.sleep(for: .seconds(2))
                        self.relaunchToInstall()
                    }
                    #endif
                case .notWritable(let path):
                    self.phase = .manualInstallRequired(prepared, reason: path)
                case .readOnlyLocation:
                    try? FileManager.default.removeItem(at: prepared.stagingDirectoryURL)
                    self.phase = .failed(.runningFromReadOnlyLocation, releasePageURL: candidate.htmlURL)
                }
            } catch is CancellationError {
                self.phase = .available(candidate)
            } catch let error as UpdateError {
                Self.logger.error("Update download/verify failed: \(error.localizedDescription, privacy: .public)")
                self.phase = .failed(error, releasePageURL: candidate.htmlURL)
            } catch {
                Self.logger.error("Update download/verify failed: \(error.localizedDescription, privacy: .public)")
                self.phase = .failed(.network(error.localizedDescription), releasePageURL: candidate.htmlURL)
            }
        }
    }

    func cancelDownload() {
        switch phase {
        case .downloading(let candidate, _), .verifying(let candidate):
            downloadTask?.cancel()
            downloadTask = nil
            phase = .available(candidate)
        default:
            break
        }
    }

    func relaunchToInstall() {
        guard case .readyToInstall(let prepared) = phase else { return }

        #if DEBUG
        if isPreviewMode {
            return
        }
        #endif

        // Prompt user if any archive extraction/compression helper processes are still active.
        let activeCount = ProcessRegistry.shared.count
        if activeCount > 0 {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "当前有正在进行的解压或压缩任务"
            alert.informativeText = "重新启动并安装更新将中止正在进行的任务，可能留下未完成的文件。确定要立即重启吗？"
            alert.addButton(withTitle: "稍后再说")
            alert.addButton(withTitle: "仍要重启并安装")
            if alert.runModal() != .alertSecondButtonReturn {
                return
            }
        }

        phase = .installing
        do {
            try installer.launchInstallerScript(for: prepared)
            NSApp.terminate(nil)
        } catch let error as UpdateError {
            Self.logger.error("Failed to launch installer: \(error.localizedDescription, privacy: .public)")
            if case .installLocationNotWritable(let path) = error {
                phase = .manualInstallRequired(prepared, reason: path)
            } else {
                phase = .failed(error, releasePageURL: prepared.candidate.htmlURL)
            }
        } catch {
            Self.logger.error("Failed to launch installer: \(error.localizedDescription, privacy: .public)")
            phase = .failed(.network(error.localizedDescription), releasePageURL: prepared.candidate.htmlURL)
        }
    }

    func revealPreparedInFinder(_ prepared: PreparedUpdate) {
        NSWorkspace.shared.activateFileViewerSelecting([prepared.verifiedAppURL])
    }

    func openReleasePage(url: URL?) {
        let fallback = UpdateClientConfiguration.defaultReleasesPageURL
        let target: URL
        if let url, client.configuration.urlPolicy.isAllowed(url) {
            target = url
        } else {
            target = fallback
        }
        NSWorkspace.shared.open(target)
    }

    func presentUpdateWindow() {
        if windowController == nil {
            windowController = UpdateWindowController(controller: self)
        }
        windowController?.show()
    }

    func closeUpdateWindow() {
        windowController?.close()
    }

    #if DEBUG
    private static func parsePreviewArgument(arguments: [String] = CommandLine.arguments) -> String? {
        for (index, arg) in arguments.enumerated() {
            if arg == "-LinglongUpdatePreview", index + 1 < arguments.count {
                return arguments[index + 1].lowercased()
            }
            if arg.hasPrefix("-LinglongUpdatePreview=") {
                return String(arg.dropFirst("-LinglongUpdatePreview=".count)).lowercased()
            }
        }
        return nil
    }

    private func applyPreviewState(_ stateName: String) {
        let sampleCandidate = UpdateCandidate(
            version: SemanticVersion(major: 0, minor: 2, patch: 0),
            tagName: "v0.2.0",
            title: "玲珑 Linglong 0.2.0",
            notes: """
            ## 玲珑 Linglong 0.2.0

            ### 本次更新
            - 新增 GitHub Release 自动更新，支持 SHA-256 完整性与代码签名校验
            - 优化大体积压缩包列表加载速度与内存占用
            - 修复部分旧式 ZIP 归档文件名编码识别问题

            ### 首次打开提示
            ```bash
            xattr -dr com.apple.quarantine /Applications/Linglong.app
            ```
            """,
            htmlURL: URL(string: "https://github.com/wszf/Linglong/releases/tag/v0.2.0")!,
            publishedAt: Date(timeIntervalSince1970: 1_796_092_800),
            zipAsset: GitHubRelease.Asset(
                name: "Linglong-0.2.0-macOS-arm64.zip",
                browserDownloadURL: URL(string: "https://github.com/wszf/Linglong/releases/download/v0.2.0/Linglong-0.2.0-macOS-arm64.zip")!,
                url: URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/1")!,
                size: 28_400_000
            ),
            checksumAsset: GitHubRelease.Asset(
                name: "SHA256SUMS.txt",
                browserDownloadURL: URL(string: "https://github.com/wszf/Linglong/releases/download/v0.2.0/SHA256SUMS.txt")!,
                url: URL(string: "https://api.github.com/repos/wszf/Linglong/releases/assets/2")!,
                size: 256
            )
        )

        let dummyStaging = URL(fileURLWithPath: "/tmp/Linglong-Preview", isDirectory: true)
        let dummyApp = dummyStaging.appendingPathComponent("Linglong.app", isDirectory: true)
        let samplePrepared = PreparedUpdate(
            candidate: sampleCandidate,
            stagingDirectoryURL: dummyStaging,
            verifiedAppURL: dummyApp,
            installLocationStatus: .writable
        )

        switch stateName {
        case "available":
            phase = .available(sampleCandidate)
        case "downloading":
            phase = .downloading(
                sampleCandidate,
                DownloadProgress(bytesWritten: 16_240_000, totalBytes: 28_400_000)
            )
        case "verifying":
            phase = .verifying(sampleCandidate)
        case "ready":
            phase = .readyToInstall(samplePrepared)
        case "manual":
            phase = .manualInstallRequired(samplePrepared, reason: "/Applications")
        case "uptodate":
            phase = .upToDate
        case "failed":
            phase = .failed(.offline, releasePageURL: sampleCandidate.htmlURL)
        default:
            phase = .available(sampleCandidate)
        }
    }
    #endif
}
