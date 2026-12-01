import Foundation
import AppKit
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

    @ObservationIgnored private var sessions: [UUID: ArchiveSession] = [:]
    @ObservationIgnored private var sessionOrder: [UUID] = []
    @ObservationIgnored private var windowsBySession: [UUID: WeakWindow] = [:]
    @ObservationIgnored var openWindowAction: ((UUID) -> Void)?

    init() {
        self.updateController = UpdateController(settings: settings)
        do {
            let verifiedEngine = try SevenZipEngine()
            self.engine = verifiedEngine
            self.engineStatus = .ready(verifiedEngine.engineInfo)
        } catch {
            self.engine = nil
            self.engineStatus = .unavailable(error.localizedDescription)
        }
    }

    func startAutomaticUpdateChecksIfNeeded() {
        updateController.startAutomaticChecksIfEnabled()
    }

    func configureOpenWindow(_ action: @escaping (UUID) -> Void) {
        self.openWindowAction = action
    }

    func session(for id: UUID) -> ArchiveSession {
        if let existing = sessions[id] {
            return existing
        }
        let created = ArchiveSession(id: id, engine: engine, settings: settings, passwordStore: passwordStore)
        insertSession(created)
        return created
    }

    func openNewEmptyWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindowAction?(UUID())
    }

    func registerWindow(_ window: NSWindow, for sessionID: UUID) {
        for (oldID, weakWin) in windowsBySession where oldID != sessionID && weakWin.window === window {
            windowsBySession.removeValue(forKey: oldID)
        }
        windowsBySession[sessionID] = WeakWindow(window)
    }

    func sessionWindowClosed(sessionID: UUID) {
        sessions[sessionID]?.cleanupOwnedResources()
        sessions.removeValue(forKey: sessionID)
        sessionOrder.removeAll { $0 == sessionID }
        windowsBySession.removeValue(forKey: sessionID)
    }

    /// Opens a nested archive entry inside `outerSession` in a new window with its own isolated temp directory (D8).
    /// Reuses an existing open nested window if the exact same `(outerArchive, entryPath)` is already open.
    func openNestedArchive(
        from outerSession: ArchiveSession,
        entry: ArchiveEntry,
        openWindow: ((UUID) -> Void)? = nil
    ) {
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

    func handleExternalOpen(urls: [URL]) {
        for url in urls {
            openArchive(url: url, preferredSessionID: nil, openWindow: openWindowAction)
        }
    }

    /// Handles Finder Services batch extraction without routing through `application(_:open:)`.
    /// When launched cold purely for a service, closes any auto-created blank browser window.
    func handleFinderService(kind: FinderServicesProvider.ServiceKind, urls: [URL]) {
        guard !urls.isEmpty else { return }

        updateController.isSuppressedForFinderService = true
        closeEmptyBrowserWindowsForServiceLaunch()

        guard let engine else {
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
                // User cancelled choosing folder -> abort entire batch cleanly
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
            self?.closeEmptyBrowserWindowsForServiceLaunch()
        }
    }

    /// Closes empty untouched browser windows when the app was cold-launched solely to run a Finder Service.
    private func closeEmptyBrowserWindowsForServiceLaunch() {
        let hasAnyOpenArchive = sessions.values.contains { $0.archiveURL != nil || $0.isLoading }
        guard !hasAnyOpenArchive else { return }
        for (id, weakWin) in windowsBySession {
            if let session = sessions[id], session.archiveURL == nil && !session.isLoading {
                weakWin.window?.close()
            }
        }
    }

    func openArchive(
        url: URL,
        preferredSessionID: UUID? = nil,
        openWindow: ((UUID) -> Void)? = nil
    ) {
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
