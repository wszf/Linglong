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

/// Structured external open event carrying the URLs and Option-key state captured synchronously on arrival.
public struct ExternalOpenBatch: Equatable, Sendable {
    public let urls: [URL]
    public let optionKeyHeld: Bool

    public init(urls: [URL], optionKeyHeld: Bool = false) {
        self.urls = urls
        self.optionKeyHeld = optionKeyHeld
    }
}

/// Buffers external file-open URLs delivered before the app scene wires its handler,
/// then delivers them once ready without losing or duplicating events.
@MainActor
public final class ExternalURLQueue {
    private var batchHandler: ((ExternalOpenBatch) -> Void)?
    private var pendingBatches: [ExternalOpenBatch] = []

    public init() {}

    public var hasPendingURLs: Bool {
        !pendingBatches.isEmpty
    }

    public func enqueue(_ urls: [URL], optionKeyHeld: Bool = false) {
        guard !urls.isEmpty else { return }
        let batch = ExternalOpenBatch(urls: urls, optionKeyHeld: optionKeyHeld)
        if let batchHandler {
            batchHandler(batch)
        } else {
            pendingBatches.append(batch)
        }
    }

    /// Installs or updates the batch-aware open handler. Returns any previously buffered batches
    /// preserving each batch's captured `optionKeyHeld` flag.
    @discardableResult
    public func installBatchHandler(_ newHandler: @escaping (ExternalOpenBatch) -> Void) -> [ExternalOpenBatch] {
        self.batchHandler = newHandler
        return drainPendingBatches()
    }

    public func drainPendingBatches() -> [ExternalOpenBatch] {
        guard !pendingBatches.isEmpty else { return [] }
        let batches = pendingBatches
        pendingBatches.removeAll()
        return batches
    }

    /// Legacy convenience wrapper that installs a URL-only handler and returns flattened pending URLs.
    @discardableResult
    public func installHandler(_ newHandler: @escaping ([URL]) -> Void) -> [URL] {
        self.batchHandler = { batch in
            newHandler(batch.urls)
        }
        return drainPendingURLs()
    }

    public func drainPendingURLs() -> [URL] {
        drainPendingBatches().flatMap(\.urls)
    }
}
