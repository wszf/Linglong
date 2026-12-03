import Foundation
import Observation

/// Observable state machine driving the "默认程序" Settings section.
/// Holds per-group handler ownership, serial single/batch updates, stop control,
/// re-entrancy guards, busy-time deferred refresh, and delayed LaunchServices compensation refresh.
@MainActor
@Observable
public final class DefaultHandlerModel {
    public struct Row: Sendable, Equatable, Identifiable {
        public enum Phase: Sendable, Equatable {
            case idle
            case working
            case failed(String)
            case cancelled
        }

        public let group: ArchiveTypeGroup
        public var status: DefaultHandlerStatus
        public var handlersByUTI: [String: HandlerApp?]
        public var phase: Phase

        public var id: String { group.id }

        public init(
            group: ArchiveTypeGroup,
            status: DefaultHandlerStatus = .none,
            handlersByUTI: [String: HandlerApp?] = [:],
            phase: Phase = .idle
        ) {
            self.group = group
            self.status = status
            self.handlersByUTI = handlersByUTI
            self.phase = phase
        }
    }

    public private(set) var rows: [Row]
    public private(set) var isBusy: Bool = false
    public private(set) var isBatchRunning: Bool = false
    public private(set) var isStoppingBatch: Bool = false
    public private(set) var isRefreshing: Bool = false
    public var installLocationWarning: String?

    @ObservationIgnored private let service: any DefaultHandlerService
    @ObservationIgnored private let ownBundleIdentifier: String
    @ObservationIgnored private let compensationDelayNanoseconds: UInt64
    @ObservationIgnored private var pendingRefreshAfterBusy = false
    @ObservationIgnored private var pendingRefreshWhileRefreshing = false
    @ObservationIgnored private var compensationTask: Task<Void, Never>?

    public init(
        groups: [ArchiveTypeGroup],
        service: any DefaultHandlerService,
        ownBundleIdentifier: String,
        compensationDelayNanoseconds: UInt64 = 200_000_000,
        installLocationWarning: String? = nil
    ) {
        self.rows = groups.map { Row(group: $0) }
        self.service = service
        self.ownBundleIdentifier = ownBundleIdentifier
        self.compensationDelayNanoseconds = compensationDelayNanoseconds
        self.installLocationWarning = installLocationWarning
    }

    public var commonArchiveRows: [Row] {
        rows.filter { $0.group.category == .commonArchive }
    }

    public var diskImageAndPackageRows: [Row] {
        rows.filter { $0.group.category == .diskImageAndPackage }
    }

    public var linglongCount: Int {
        rows.filter { $0.status == .linglong }.count
    }

    public var totalCount: Int {
        rows.count
    }

    public var commonLinglongCount: Int {
        commonArchiveRows.filter { $0.status == .linglong }.count
    }

    public var commonTotalCount: Int {
        commonArchiveRows.count
    }

    public var hasPendingCommonArchives: Bool {
        commonArchiveRows.contains { $0.status != .linglong }
    }

    public var canModifyDefaults: Bool {
        installLocationWarning == nil
    }

    /// Queries the current default handlers for all rows.
    /// When `isBusy` is true, records a deferred refresh request instead of disrupting active work or error phases.
    public func refresh() async {
        if isBusy {
            pendingRefreshAfterBusy = true
            return
        }
        if isRefreshing {
            pendingRefreshWhileRefreshing = true
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        repeat {
            pendingRefreshWhileRefreshing = false
            await performRefresh(respectBusyCheck: true)
        } while pendingRefreshWhileRefreshing && !isBusy
    }

    /// Sets Linglong as the default application for every UTI in a single group serially.
    /// Re-entrant calls while busy are ignored.
    public func setDefault(groupID: String) async {
        guard !isBusy, canModifyDefaults else { return }
        guard let index = rows.firstIndex(where: { $0.id == groupID }) else { return }

        compensationTask?.cancel()
        isBusy = true
        pendingRefreshAfterBusy = false

        rows[index].phase = .working
        let utis = rows[index].group.contentTypeIdentifiers
        var succeededUTIs = 0
        var outcomePhase: Row.Phase = .idle

        for uti in utis {
            do {
                try await service.setDefault(forContentType: uti)
                succeededUTIs += 1
            } catch {
                let failure = DefaultHandlerSetFailure.classify(error: error)
                switch failure {
                case .userCancelled:
                    outcomePhase = .cancelled
                case .failed(let message):
                    outcomePhase = .failed(message)
                }
                break
            }
        }

        rows[index].phase = outcomePhase

        let needsRefresh = (outcomePhase == .idle) || (succeededUTIs > 0) || pendingRefreshAfterBusy
        if needsRefresh {
            pendingRefreshAfterBusy = false
            await performRefresh(respectBusyCheck: false)
        }
        if pendingRefreshAfterBusy {
            pendingRefreshAfterBusy = false
            await performRefresh(respectBusyCheck: false)
        }

        let shouldCompensate = (outcomePhase == .idle)
            && (rows.first(where: { $0.id == groupID })?.status != .linglong)

        isBusy = false

        if shouldCompensate {
            scheduleCompensationRefresh(targetGroupIDs: [groupID])
        }
    }

    /// Sets Linglong as the default application for all `.commonArchive` rows that are not yet `.linglong`.
    /// Disk images and package formats (`.diskImageAndPackage`) are intentionally skipped.
    /// Stops immediately on `.userCancelled` or `stopBatch()`; continues to the next row on other failures.
    public func setAll() async {
        guard !isBusy, canModifyDefaults else { return }

        let targetIDs = rows
            .filter { $0.group.category == .commonArchive && $0.status != .linglong }
            .map(\.id)
        guard !targetIDs.isEmpty else { return }

        compensationTask?.cancel()
        isBusy = true
        isBatchRunning = true
        isStoppingBatch = false
        pendingRefreshAfterBusy = false

        var anyUTISucceeded = false
        var completedGroupIDs: Set<String> = []

        for groupID in targetIDs {
            if isStoppingBatch || Task.isCancelled {
                break
            }
            guard let index = rows.firstIndex(where: { $0.id == groupID }) else { continue }
            rows[index].phase = .working

            let utis = rows[index].group.contentTypeIdentifiers
            var rowOutcome: Row.Phase = .idle
            var hitUserCancel = false
            var stoppedMidRow = false

            for uti in utis {
                if isStoppingBatch || Task.isCancelled {
                    stoppedMidRow = true
                    break
                }
                do {
                    try await service.setDefault(forContentType: uti)
                    anyUTISucceeded = true
                } catch {
                    let failure = DefaultHandlerSetFailure.classify(error: error)
                    switch failure {
                    case .userCancelled:
                        rowOutcome = .cancelled
                        hitUserCancel = true
                    case .failed(let message):
                        rowOutcome = .failed(message)
                    }
                    break
                }
            }

            rows[index].phase = rowOutcome

            if rowOutcome == .idle && !stoppedMidRow && !isStoppingBatch {
                completedGroupIDs.insert(groupID)
            }

            if hitUserCancel || stoppedMidRow || isStoppingBatch || Task.isCancelled {
                break
            }
        }

        if anyUTISucceeded || pendingRefreshAfterBusy {
            pendingRefreshAfterBusy = false
            await performRefresh(respectBusyCheck: false)
        }
        if pendingRefreshAfterBusy {
            pendingRefreshAfterBusy = false
            await performRefresh(respectBusyCheck: false)
        }

        let unreflectedIDs = completedGroupIDs.filter { id in
            rows.first(where: { $0.id == id })?.status != .linglong
        }

        isStoppingBatch = false
        isBatchRunning = false
        isBusy = false

        if !unreflectedIDs.isEmpty {
            scheduleCompensationRefresh(targetGroupIDs: unreflectedIDs)
        }
    }

    /// Requests a graceful stop of an active `setAll()` batch after the current UTI finishes.
    public func stopBatch() {
        guard isBatchRunning else { return }
        isStoppingBatch = true
    }

    /// Applies preloaded handler statuses directly (useful for previews and offscreen rendering).
    public func applySnapshot(
        handlersByUTI: [String: HandlerApp],
        phasesByGroupID: [String: Row.Phase] = [:]
    ) {
        for index in rows.indices {
            let utis = rows[index].group.contentTypeIdentifiers
            var perUTI: [String: HandlerApp?] = [:]
            var ordered: [HandlerApp?] = []
            for uti in utis {
                let app = handlersByUTI[uti]
                perUTI[uti] = app
                ordered.append(app)
            }
            rows[index].handlersByUTI = perUTI
            rows[index].status = DefaultHandlerEvaluator.status(
                for: ordered,
                ownBundleIdentifier: ownBundleIdentifier
            )
            if let explicitPhase = phasesByGroupID[rows[index].id] {
                rows[index].phase = explicitPhase
            } else if rows[index].status == .linglong {
                rows[index].phase = .idle
            }
        }
    }

    private func performRefresh(respectBusyCheck: Bool) async {
        var allUTIs: [String] = []
        var seen: Set<String> = []
        for row in rows {
            for uti in row.group.contentTypeIdentifiers where seen.insert(uti).inserted {
                allUTIs.append(uti)
            }
        }

        let map = await service.currentHandlers(forContentTypes: allUTIs)
        if respectBusyCheck && isBusy {
            pendingRefreshAfterBusy = true
            return
        }

        for index in rows.indices {
            let utis = rows[index].group.contentTypeIdentifiers
            var perUTI: [String: HandlerApp?] = [:]
            var ordered: [HandlerApp?] = []
            for uti in utis {
                let app = map[uti]
                perUTI[uti] = app
                ordered.append(app)
            }
            let newStatus = DefaultHandlerEvaluator.status(
                for: ordered,
                ownBundleIdentifier: ownBundleIdentifier
            )
            rows[index].handlersByUTI = perUTI
            rows[index].status = newStatus
            // Preserve existing `.failed` / `.cancelled` feedback until the row actually becomes `.linglong`.
            if newStatus == .linglong && rows[index].phase != .working {
                rows[index].phase = .idle
            }
        }
    }

    private func scheduleCompensationRefresh(targetGroupIDs: Set<String>) {
        compensationTask?.cancel()
        guard compensationDelayNanoseconds > 0 else { return }
        let delay = compensationDelayNanoseconds
        compensationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, !self.isBusy else { return }
            let stillPending = targetGroupIDs.contains { id in
                self.rows.first(where: { $0.id == id })?.status != .linglong
            }
            if stillPending {
                await self.refresh()
            }
        }
    }
}
