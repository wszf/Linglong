import Foundation
import AppKit
import Observation
import Domain
import EngineHost
import ArchiveKit

@MainActor
@Observable
final class AppState {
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

    private var sessions: [UUID: ArchiveSession] = [:]
    private var windowsBySession: [UUID: WeakWindow] = [:]
    var openWindowAction: ((UUID) -> Void)?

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

    func session(for id: UUID) -> ArchiveSession {
        if let existing = sessions[id] {
            return existing
        }
        let created = ArchiveSession(id: id, engine: engine)
        sessions[id] = created
        return created
    }

    func createEmptySessionID() -> UUID {
        let session = ArchiveSession(engine: engine)
        sessions[session.id] = session
        return session.id
    }

    func registerWindow(_ window: NSWindow, for sessionID: UUID) {
        windowsBySession[sessionID] = WeakWindow(window)
    }

    func sessionWindowClosed(sessionID: UUID) {
        sessions[sessionID]?.cancelActiveWork()
        sessions.removeValue(forKey: sessionID)
        windowsBySession.removeValue(forKey: sessionID)
    }

    func handleExternalOpen(urls: [URL]) {
        for url in urls {
            openArchive(url: url, preferredSessionID: nil, openWindow: openWindowAction)
        }
    }

    func openArchive(
        url: URL,
        preferredSessionID: UUID? = nil,
        openWindow: ((UUID) -> Void)? = nil
    ) {
        let standardized = url.standardizedFileURL

        // 1. If this exact archive is already open in a window, bring it to front without duplicating.
        if let existing = sessions.values.first(where: { $0.archiveURL?.standardizedFileURL == standardized }) {
            bringToFront(sessionID: existing.id)
            return
        }

        // 2. If preferred session is empty (or explicitly provided), reuse it.
        if let preferredSessionID, let preferred = sessions[preferredSessionID], preferred.archiveURL == nil {
            preferred.open(url: standardized)
            bringToFront(sessionID: preferred.id)
            return
        }

        // 3. Reuse any currently empty window if available (e.g. cold-start empty window when double-clicking from Finder).
        if preferredSessionID == nil,
           let emptySession = sessions.values.first(where: { $0.archiveURL == nil && !$0.isLoading }) {
            emptySession.open(url: standardized)
            bringToFront(sessionID: emptySession.id)
            return
        }

        // 4. Otherwise create a new session and open a new window.
        let newSession = ArchiveSession(engine: engine)
        sessions[newSession.id] = newSession
        newSession.open(url: standardized)
        if let openWindow = openWindow ?? openWindowAction {
            openWindow(newSession.id)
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
