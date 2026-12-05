import Foundation
import AppKit
import Quartz
import Observation
import OSLog
import Domain
import EngineHost
import ArchiveKit

@MainActor
@Observable
final class AppState {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "open")

    enum EngineStatus: Equatable {
        case ready(SevenZipEngineInfo)
        case unavailable(String)
    }

    private final class WeakWindow {
        weak var window: NSWindow?
        init(_ window: NSWindow) { self.window = window }
    }

    private(set) var engineStatus: EngineStatus
    private(set) var engine: SevenZipEngine?
    let settings = AppSettingsStore()
    let passwordStore: any PasswordStore = LegacyKeychainPasswordStore()
    let updateController: UpdateController
    let defaultHandlerModel: DefaultHandlerModel
    @ObservationIgnored let quickExtractController: QuickExtractController

    @ObservationIgnored private var sessions: [UUID: ArchiveSession] = [:]
    @ObservationIgnored private var sessionOrder: [UUID] = []
    @ObservationIgnored private var windowsBySession: [UUID: WeakWindow] = [:]
    @ObservationIgnored private var auxiliaryWindows: [String: WeakWindow] = [:]
    @ObservationIgnored var openWindowAction: ((UUID) -> Void)?

    @ObservationIgnored private var hasConfiguredAppLifecycle = false
    @ObservationIgnored private var suppressAutoCreatedEmptyWindow = false
    @ObservationIgnored private var canAutoQuitAfterColdQuickExtract = false
    @ObservationIgnored private var hasRevokedAutoQuit = false
    @ObservationIgnored private var userRequestedEmptyWindowIDs: Set<UUID> = []

    init() {
        let updateController = UpdateController(settings: settings)
        self.updateController = updateController
        let infoDict = Bundle.main.infoDictionary ?? [:]
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.wszf.Linglong"
        self.defaultHandlerModel = DefaultHandlerModel(
            groups: DocumentTypeCatalog.groups(infoDictionary: infoDict),
            service: SystemDefaultHandlerService(
                ownBundleURL: Bundle.main.bundleURL,
                infoDictionary: infoDict,
                bundleIdentifier: ownBundleID
            ),
            previousStore: UserDefaultsPreviousHandlerStore(),
            ownBundleIdentifier: ownBundleID,
            installLocationWarning: SystemDefaultHandlerService.installLocationWarning(for: Bundle.main.bundleURL)
        )
        self.quickExtractController = QuickExtractController(
            settings: settings,
            passwordStore: passwordStore,
            updateController: updateController
        )
        do {
            let verifiedEngine = try SevenZipEngine()
            self.engine = verifiedEngine
            self.engineStatus = .ready(verifiedEngine.engineInfo)
        } catch {
            self.engine = nil
            self.engineStatus = .unavailable(error.localizedDescription)
        }
        self.quickExtractController.onQueueBecameIdle = { [weak self] in
            self?.handleQuickExtractQueueBecameIdle()
        }
    }

    func runAppLifecycleSetupOnce(_ body: () -> Void) {
        guard !hasConfiguredAppLifecycle else { return }
        hasConfiguredAppLifecycle = true
        body()
    }

    func prepareForColdExternalBatches(_ batches: [ExternalOpenBatch], launchedByOpenEvent: Bool) {
        guard launchedByOpenEvent,
              !hasRevokedAutoQuit,
              !hasAnyActiveUserWindowOrSession(),
              let first = batches.first else {
            return
        }

        let effectiveAction = OpenRoutingPolicy.resolve(
            action: settings.archiveOpenAction,
            optionKeyHeld: first.optionKeyHeld
        )
        guard effectiveAction == .extract,
              !QuickExtractController.filterExtractableFileURLs(first.urls).isEmpty else {
            return
        }

        canAutoQuitAfterColdQuickExtract = true
        suppressAutoCreatedEmptyWindow = true
        updateController.isSuppressedForQuickExtract = true
        hideAndCloseAutoCreatedEmptyWindows()
    }

    func startAutomaticUpdateChecksIfNeeded() {
        updateController.startAutomaticChecksIfEnabled()
    }

    func configureOpenWindow(_ action: @escaping (UUID) -> Void) {
        self.openWindowAction = action
    }

    /// Permanently revokes cold-start auto-quit eligibility and stops suppressing auto-created empty windows.
    func revokeAutoQuitEligibility() {
        hasRevokedAutoQuit = true
        canAutoQuitAfterColdQuickExtract = false
        suppressAutoCreatedEmptyWindow = false
    }

    func session(for id: UUID) -> ArchiveSession {
        if let existing = sessions[id] {
            return existing
        }
        let created = ArchiveSession(id: id, engine: engine, settings: settings, passwordStore: passwordStore)
        insertSession(created)
        return created
    }

    func openNewEmptyWindow(openWindow: ((UUID) -> Void)? = nil) {
        revokeAutoQuitEligibility()
        let newID = UUID()
        userRequestedEmptyWindowIDs.insert(newID)
        NSApp.activate(ignoringOtherApps: true)
        (openWindow ?? openWindowAction)?(newID)
    }

    func registerWindow(_ window: NSWindow, for sessionID: UUID) {
        for (oldID, weakWin) in windowsBySession where oldID != sessionID && weakWin.window === window {
            windowsBySession.removeValue(forKey: oldID)
        }

        // Suppress SwiftUI WindowGroup's auto-created blank window during cold-start quick extract
        // or Finder Service launch before it ever becomes visible (P0-2).
        if suppressAutoCreatedEmptyWindow,
           !userRequestedEmptyWindowIDs.contains(sessionID),
           let session = sessions[sessionID],
           session.archiveURL == nil && !session.isLoading {
            window.alphaValue = 0
            window.orderOut(nil)
            windowsBySession.removeValue(forKey: sessionID)
            DispatchQueue.main.async { [weak window] in
                window?.close()
            }
            return
        }

        userRequestedEmptyWindowIDs.remove(sessionID)
        windowsBySession[sessionID] = WeakWindow(window)
    }

    func registerAuxiliaryWindow(_ window: NSWindow, key: String) {
        auxiliaryWindows[key] = WeakWindow(window)
        if window.isVisible || window.isMiniaturized {
            revokeAutoQuitEligibility()
        }
    }

    func sessionWindowClosed(sessionID: UUID) {
        sessions[sessionID]?.cleanupOwnedResources()
        sessions.removeValue(forKey: sessionID)
        sessionOrder.removeAll { $0 == sessionID }
        windowsBySession.removeValue(forKey: sessionID)
        userRequestedEmptyWindowIDs.remove(sessionID)
    }

    /// Opens a nested archive entry inside `outerSession` in a new window with its own isolated temp directory (D8).
    /// Reuses an existing open nested window if the exact same `(outerArchive, entryPath)` is already open.
    func openNestedArchive(
        from outerSession: ArchiveSession,
        entry: ArchiveEntry,
        openWindow: ((UUID) -> Void)? = nil
    ) {
        revokeAutoQuitEligibility()

        guard let outerURL = outerSession.archiveURL,
              let outerListing = outerSession.listing,
              let engine else {
            return
        }

        let key = NestedArchiveKey(outerArchiveURL: outerURL, entryPath: entry.path)

        // Deduplicate: if this exact nested entry is already open in a live window, bring it to front!
        if let existing = sessions.values.first(where: { $0.nestedKey == key }) {
            bringToFront(sessionID: existing.id)
            return
        }

        if NestedArchiveManager.isUnextractedSplitVolume(entry: entry) {
            outerSession.nestedOpenError = "暂不支持直接打开压缩包内尚未解压的分卷文件「\(entry.name)」，请先解压整组分卷后再打开。"
            return
        }

        guard !outerSession.isOpeningNestedArchive else { return }
        outerSession.isOpeningNestedArchive = true
        outerSession.nestedOpenError = nil

        let manager = NestedArchiveManager()
        let outerOriginDir = outerSession.originDirectoryURL
        let initialPassword = outerSession.cachedPassword

        Task { @MainActor [weak self, weak outerSession] in
            guard let self, let outerSession else { return }
            defer { outerSession.isOpeningNestedArchive = false }

            var currentPassword = initialPassword
            var attemptedWrong = false

            while true {
                do {
                    let extracted = try await manager.extractNestedArchive(
                        engine: engine,
                        outerArchiveURL: outerURL,
                        outerOriginDirectoryURL: outerOriginDir,
                        listing: outerListing,
                        entry: entry,
                        password: currentPassword
                    )
                    if let currentPassword {
                        outerSession.cachedPassword = currentPassword
                    }

                    // Re-check deduplication in case user double-clicked twice while extracting
                    if let existing = self.sessions.values.first(where: { $0.nestedKey == key }) {
                        extracted.cleanup()
                        self.bringToFront(sessionID: existing.id)
                        return
                    }

                    let newSession = ArchiveSession(engine: engine, settings: self.settings, passwordStore: self.passwordStore)
                    self.insertSession(newSession)
                    newSession.open(url: extracted.tempArchiveURL, nestedArchive: extracted)
                    NSApp.activate(ignoringOtherApps: true)
                    if let openWindow = openWindow ?? self.openWindowAction {
                        openWindow(newSession.id)
                    }
                    return
                } catch let error as ArchiveError {
                    switch error {
                    case .passwordRequired(let failedEntry), .wrongPassword(let failedEntry):
                        let isWrong = (currentPassword != nil) || attemptedWrong
                        let msg = isWrong
                            ? "密码错误，请重新输入外层压缩包密码以打开嵌套压缩包。"
                            : "外层条目受密码保护，请输入密码以打开嵌套压缩包。"
                        if let entered = await outerSession.passwordPrompt.requestPassword(
                            archiveName: outerURL.lastPathComponent,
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
                        outerSession.nestedOpenError = error.localizedDescription
                        return
                    }
                } catch {
                    outerSession.nestedOpenError = error.localizedDescription
                    return
                }
            }
        }
    }

    func handleExternalOpen(
        urls: [URL],
        optionKeyHeld: Bool = false,
        isColdLaunchOpen: Bool = false
    ) {
        guard !urls.isEmpty else { return }

        let effectiveAction = OpenRoutingPolicy.resolve(
            action: settings.archiveOpenAction,
            optionKeyHeld: optionKeyHeld
        )
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        Self.logger.info(
            "handleExternalOpen action=\(effectiveAction.rawValue, privacy: .public) option=\(optionKeyHeld, privacy: .public) cold=\(isColdLaunchOpen, privacy: .public) files=\(names, privacy: .public)"
        )

        switch effectiveAction {
        case .extract:
            let extractableURLs = QuickExtractController.filterExtractableFileURLs(urls)
            guard !extractableURLs.isEmpty else {
                Self.logger.info("Ignoring external quick-extract open containing no regular archive files")
                if !quickExtractController.isActive {
                    updateController.isSuppressedForQuickExtract = false
                    suppressAutoCreatedEmptyWindow = false
                }
                return
            }

            if isColdLaunchOpen && !hasRevokedAutoQuit && !hasAnyActiveUserWindowOrSession() {
                canAutoQuitAfterColdQuickExtract = true
                suppressAutoCreatedEmptyWindow = true
                hideAndCloseAutoCreatedEmptyWindows()
            }

            guard let engine else {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "无法解压压缩包"
                alert.informativeText = "未找到可用的官方 7zz 引擎。"
                alert.addButton(withTitle: "好")
                alert.runModal()
                updateController.isSuppressedForQuickExtract = false
                handleQuickExtractQueueBecameIdle()
                return
            }

            quickExtractController.enqueue(urls: extractableURLs, engine: engine)

        case .browse:
            revokeAutoQuitEligibility()
            if !quickExtractController.isActive {
                updateController.isSuppressedForQuickExtract = false
            }
            for url in urls {
                openArchive(url: url, preferredSessionID: nil, openWindow: openWindowAction)
            }
        }
    }

    /// Handles Finder Services batch extraction without routing through `application(_:open:)`.
    /// When launched cold purely for a service, closes any auto-created blank browser window.
    func handleFinderService(kind: FinderServicesProvider.ServiceKind, urls: [URL]) {
        guard !urls.isEmpty else { return }

        hasRevokedAutoQuit = true
        canAutoQuitAfterColdQuickExtract = false
        updateController.isSuppressedForFinderService = true

        let hasAnyOpenArchive = sessions.values.contains { $0.archiveURL != nil || $0.isLoading }
        if !hasAnyOpenArchive {
            suppressAutoCreatedEmptyWindow = true
            hideAndCloseAutoCreatedEmptyWindows()
        }

        guard let engine else {
            suppressAutoCreatedEmptyWindow = false
            let alert = NSAlert()
            alert.messageText = "无法执行批量解压"
            alert.informativeText = "未找到可用的官方 7zz 引擎。"
            alert.runModal()
            return
        }

        let destinationMode: BatchExtractDestinationMode
        switch kind {
        case .extractToCurrentFolder:
            destinationMode = .currentFolder
        case .extractToDesktop:
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop", isDirectory: true)
            destinationMode = .desktop(desktop)
        case .extractToChosenFolder:
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.title = "选择批量解压目标文件夹"
            panel.prompt = "解压到这里"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let chosenDir = panel.url else {
                suppressAutoCreatedEmptyWindow = false
                return
            }
            destinationMode = .customDirectory(chosenDir)
        }

        let options = BatchExtractOptions(
            destinationMode: destinationMode,
            rootFolderPolicy: settings.defaultRootFolderPolicy,
            overwritePolicy: .autoRename,
            fallbackEncoding: settings.defaultFallbackEncoding,
            moveToTrashOnSuccess: settings.moveArchiveToTrashAfterExtract
        )

        BatchExtractPanelController.shared.runBatch(
            engine: engine,
            urls: urls,
            options: options,
            revealWhenDone: settings.revealInFinderWhenDone,
            passwordStore: passwordStore
        )

        // Also dismiss any empty window created asynchronously right after cold service launch
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.hideAndCloseAutoCreatedEmptyWindows()
            self.suppressAutoCreatedEmptyWindow = false
        }
    }

    func handleApplicationReopen(hasVisibleWindows flag: Bool) -> Bool {
        revokeAutoQuitEligibility()
        let counts = countOtherUserWindows()
        if !flag || (counts.visible == 0 && counts.miniaturized == 0) {
            Self.logger.info("applicationShouldHandleReopen with no user windows -> opening empty archive window")
            openNewEmptyWindow()
            return false
        }
        return true
    }

    private func handleQuickExtractQueueBecameIdle() {
        suppressAutoCreatedEmptyWindow = false

        let counts = countOtherUserWindows()
        let activeBackgroundWork = hasActiveBackgroundWork()
        let shouldQuit = QuickExtractQuitPolicy.shouldQuit(
            enabled: settings.quickExtractQuitWhenDone,
            launchedByOpenEvent: canAutoQuitAfterColdQuickExtract,
            otherVisibleWindowCount: counts.visible,
            pendingJobs: quickExtractController.pendingJobsCount,
            miniaturizedWindowCount: counts.miniaturized,
            isApplicationHidden: NSApp.isHidden,
            hasActiveBackgroundWork: activeBackgroundWork
        )

        if shouldQuit {
            Self.logger.info("Auto-quitting after cold-start quick extract completed with no other windows")
            NSApp.terminate(nil)
        } else {
            // Once the app remains open after quick extract finishes, lock auto-quit off permanently (P0-4).
            revokeAutoQuitEligibility()
        }
    }

    /// Immediately hides (`alphaValue = 0` + `orderOut`) and closes untouched blank browser windows.
    private func hideAndCloseAutoCreatedEmptyWindows() {
        let hasAnyOpenArchive = sessions.values.contains { $0.archiveURL != nil || $0.isLoading }
        guard !hasAnyOpenArchive else { return }
        for (id, weakWin) in windowsBySession {
            guard !userRequestedEmptyWindowIDs.contains(id),
                  let session = sessions[id],
                  session.archiveURL == nil && !session.isLoading,
                  let window = weakWin.window else {
                continue
            }
            window.alphaValue = 0
            window.orderOut(nil)
            windowsBySession.removeValue(forKey: id)
            DispatchQueue.main.async { [weak window] in
                window?.close()
            }
        }
    }

    private func hasAnyActiveUserWindowOrSession() -> Bool {
        if sessions.values.contains(where: { $0.archiveURL != nil || $0.isLoading }) {
            return true
        }
        if !userRequestedEmptyWindowIDs.isEmpty {
            return true
        }
        let counts = countOtherUserWindows(excludingAutoBlankBrowserWindows: true)
        return counts.visible > 0 || counts.miniaturized > 0
    }

    /// Explicitly whitelists Linglong's real user windows (including miniaturized windows) and
    /// excludes Quick Extract panels and AppKit/SwiftUI internal helper windows (P0-4).
    private func countOtherUserWindows(excludingAutoBlankBrowserWindows: Bool = false) -> (visible: Int, miniaturized: Int) {
        let excludedIDs = Set(quickExtractController.managedWindows.map(ObjectIdentifier.init))
        var seen: Set<ObjectIdentifier> = []
        var visibleCount = 0
        var miniaturizedCount = 0

        func consider(_ window: NSWindow?) {
            guard let window else { return }
            let identifier = ObjectIdentifier(window)
            guard !excludedIDs.contains(identifier), seen.insert(identifier).inserted else { return }
            if window.isMiniaturized {
                miniaturizedCount += 1
            } else if window.isVisible {
                visibleCount += 1
            }
        }

        // 1. Archive browser windows
        for (sessionID, weakWin) in windowsBySession {
            guard let window = weakWin.window else { continue }
            if excludingAutoBlankBrowserWindows,
               let session = sessions[sessionID],
               session.archiveURL == nil && !session.isLoading && !userRequestedEmptyWindowIDs.contains(sessionID) {
                continue
            }
            consider(window)
        }

        // 2. Registered auxiliary windows (Settings)
        for weakWin in auxiliaryWindows.values {
            consider(weakWin.window)
        }

        // 3. Dedicated AppKit controllers
        consider(AboutWindowController.shared.liveWindow)
        consider(updateController.liveWindow)
        consider(BatchExtractPanelController.shared.liveWindow)

        // 4. Quick Look preview panel
        if QLPreviewPanel.sharedPreviewPanelExists(), let qlPanel = QLPreviewPanel.shared() {
            consider(qlPanel)
        }

        // 5. Active Open/Save panels and SwiftUI Settings window fallback
        for window in NSApp.windows {
            if window is NSOpenPanel || window is NSSavePanel {
                consider(window)
            } else if let rawID = window.identifier?.rawValue, rawID.contains("Settings") {
                consider(window)
            }
        }

        return (visibleCount, miniaturizedCount)
    }

    private func hasActiveBackgroundWork() -> Bool {
        if ProcessRegistry.shared.count > 0 { return true }
        if BatchExtractPanelController.shared.isRunning { return true }
        if updateController.hasActiveTransfer { return true }
        if defaultHandlerModel.isBusy { return true }
        if quickExtractController.isActive { return true }
        if sessions.values.contains(where: { $0.isLoading || $0.isOpeningNestedArchive || $0.extractVM.isExtracting }) {
            return true
        }
        return false
    }

    func openArchive(
        url: URL,
        preferredSessionID: UUID? = nil,
        openWindow: ((UUID) -> Void)? = nil
    ) {
        revokeAutoQuitEligibility()

        // Normalize multi-volume archive URLs to their canonical entry volume BEFORE window deduplication (D2).
        let volumeResolution = VolumeSetResolver.resolve(url: url)
        let canonicalOpenURL = volumeResolution.entryVolumeURL

        let snapshots = sessionOrder.compactMap { id -> ArchiveWindowSessionSnapshot? in
            guard let session = sessions[id] else { return nil }
            let window = windowsBySession[id]?.window
            let hasLiveWindow = window.map { $0.isVisible || $0.isMiniaturized } ?? false
            return ArchiveWindowSessionSnapshot(
                id: session.id,
                archiveURL: session.archiveURL,
                isLoading: session.isLoading,
                hasLiveWindow: hasLiveWindow
            )
        }

        let decision = ArchiveWindowRouter.decideOpen(
            url: canonicalOpenURL,
            preferredSessionID: preferredSessionID,
            sessions: snapshots
        )

        switch decision {
        case .bringExistingToFront(let existingID):
            Self.logger.info("Routing \(url.lastPathComponent, privacy: .public) -> bringExistingToFront(\(existingID.uuidString, privacy: .public))")
            bringToFront(sessionID: existingID)

        case .reuseEmptySession(let sessionID, let archiveURL):
            Self.logger.info("Routing \(archiveURL.lastPathComponent, privacy: .public) -> reuseEmptySession(\(sessionID.uuidString, privacy: .public))")
            sessions[sessionID]?.open(url: archiveURL)
            bringToFront(sessionID: sessionID)

        case .openNewArchiveWindow(let archiveURL):
            let newSession = ArchiveSession(engine: engine, settings: settings, passwordStore: passwordStore)
            insertSession(newSession)
            Self.logger.info("Routing \(archiveURL.lastPathComponent, privacy: .public) -> openNewArchiveWindow(\(newSession.id.uuidString, privacy: .public))")
            newSession.open(url: archiveURL)
            NSApp.activate(ignoringOtherApps: true)
            if let openWindow = openWindow ?? openWindowAction {
                openWindow(newSession.id)
            }
        }
    }

    private func insertSession(_ session: ArchiveSession) {
        sessions[session.id] = session
        if !sessionOrder.contains(session.id) {
            sessionOrder.append(session.id)
        }
    }

    private func bringToFront(sessionID: UUID) {
        NSApp.activate(ignoringOtherApps: true)
        if let window = windowsBySession[sessionID]?.window {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
        }
    }
}
