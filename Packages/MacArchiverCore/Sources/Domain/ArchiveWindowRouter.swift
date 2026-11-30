import Foundation

/// Lightweight snapshot of an open archive browser window session used by `ArchiveWindowRouter`.
public struct ArchiveWindowSessionSnapshot: Equatable, Sendable {
    public let id: UUID
    public let archiveURL: URL?
    public let isLoading: Bool
    public let hasLiveWindow: Bool

    public init(id: UUID, archiveURL: URL?, isLoading: Bool, hasLiveWindow: Bool = true) {
        self.id = id
        self.archiveURL = archiveURL
        self.isLoading = isLoading
        self.hasLiveWindow = hasLiveWindow
    }
}

/// Deterministic routing decision for opening an archive URL in a browser window.
/// External file-open events must always route to an archive browser session and never to auxiliary windows (e.g. About).
public enum ArchiveWindowOpenDecision: Equatable, Sendable {
    case bringExistingToFront(sessionID: UUID)
    case reuseEmptySession(sessionID: UUID, archiveURL: URL)
    case openNewArchiveWindow(archiveURL: URL)
}

public enum ArchiveWindowRouter {
    /// Canonical file URL used for deduplicating already-open archives (e.g. `/tmp` vs `/private/tmp`).
    public static func canonicalFileURL(for url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    public static func decideOpen(
        url: URL,
        preferredSessionID: UUID? = nil,
        sessions: [ArchiveWindowSessionSnapshot]
    ) -> ArchiveWindowOpenDecision {
        let standardized = url.standardizedFileURL
        let canonical = canonicalFileURL(for: standardized)

        // 1. If this exact archive is already open in a browser window, bring it to front without duplicating.
        if let existing = sessions.first(where: { session in
            guard let existingURL = session.archiveURL else { return false }
            return canonicalFileURL(for: existingURL) == canonical
        }) {
            return .bringExistingToFront(sessionID: existing.id)
        }

        // 2. If a preferred session was explicitly specified and is empty, reuse it.
        if let preferredSessionID,
           let preferred = sessions.first(where: { $0.id == preferredSessionID }),
           preferred.archiveURL == nil,
           !preferred.isLoading {
            return .reuseEmptySession(sessionID: preferred.id, archiveURL: standardized)
        }

        // 3. For external/untargeted opens, reuse any currently empty *live* browser window if available.
        // Never reuse a phantom/windowless session (e.g. from SwiftUI pre-evaluating a defaultValue binding).
        if preferredSessionID == nil,
           let empty = sessions.first(where: { $0.archiveURL == nil && !$0.isLoading && $0.hasLiveWindow }) {
            return .reuseEmptySession(sessionID: empty.id, archiveURL: standardized)
        }

        // 4. Otherwise create a new archive session and open a new browser window.
        return .openNewArchiveWindow(archiveURL: standardized)
    }
}

/// Buffers external file-open URLs delivered before the app scene wires its handler,
/// then delivers them once ready without losing or duplicating events.
@MainActor
public final class ExternalURLQueue {
    private var handler: (([URL]) -> Void)?
    private var pendingURLs: [URL] = []

    public init() {}

    public var hasPendingURLs: Bool {
        !pendingURLs.isEmpty
    }

    public func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler {
            handler(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    /// Installs or updates the open handler. Returns any previously buffered URLs so the caller
    /// can dispatch them immediately or on the next run-loop turn (avoiding state mutation during SwiftUI `body`).
    @discardableResult
    public func installHandler(_ newHandler: @escaping ([URL]) -> Void) -> [URL] {
        self.handler = newHandler
        return drainPendingURLs()
    }

    public func drainPendingURLs() -> [URL] {
        guard !pendingURLs.isEmpty else { return [] }
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }
}
