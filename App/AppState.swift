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
    private static let logger = Logger(subsystem: "com.wszf.MacArchiver", category: "open")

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

    @ObservationIgnored private var sessions: [UUID: ArchiveSession] = [:]
    @ObservationIgnored private var sessionOrder: [UUID] = []
    @ObservationIgnored private var windowsBySession: [UUID: WeakWindow] = [:]
    @ObservationIgnored var openWindowAction: ((UUID) -> Void)?

    init() {
        do {
            let verifiedEngine = try SevenZipEngine()
            self.engine = verifiedEngine
            self.engineStatus = .ready(verifiedEngine.engineInfo)
        } catch {
            self.engine = nil
            self.engineStatus = .unavailable(error.localizedDescription)
        }
    }

    func configureOpenWindow(_ action: @escaping (UUID) -> Void) {
        self.openWindowAction = action
    }

    func session(for id: UUID) -> ArchiveSession {
        if let existing = sessions[id] {
            return existing
        }
        let created = ArchiveSession(id: id, engine: engine, settings: settings)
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
        sessions[sessionID]?.cancelActiveWork()
        sessions.removeValue(forKey: sessionID)
        sessionOrder.removeAll { $0 == sessionID }
        windowsBySession.removeValue(forKey: sessionID)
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
            revealWhenDone: settings.revealInFinderWhenDone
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
            let newSession = ArchiveSession(engine: engine, settings: settings)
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
