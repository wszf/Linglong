import Foundation
import Observation

/// Observable state machine driving the "默认程序" Settings section.
/// Holds per-group handler ownership, serial single/batch updates, restore support, stop control,
/// re-entrancy guards, busy-time deferred refresh, and delayed LaunchServices compensation refresh.
@MainActor
@Observable
public final class DefaultHandlerModel {
    /// Built-in macOS system default handlers used as restore fallbacks when a disk image type
    /// is currently owned by Linglong without a recorded previous handler.
    public static let builtInSystemFallbacks: [String: HandlerApp] = {
        let diskImageMounter = HandlerApp(
            bundleIdentifier: "com.apple.DiskImageMounter",
            displayName: "DiskImageMounter",
            url: URL(fileURLWithPath: "/System/Library/CoreServices/DiskImageMounter.app")
        )
        return [
            "com.apple.disk-image-udif": diskImageMounter,
            "public.iso-image": diskImageMounter,
        ]
    }()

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
        public var restoreTargets: [String: HandlerApp]
        public var isSoleSystemHandler: Bool
        public var phase: Phase

        public var id: String { group.id }

        /// Deduplicated restore target apps ordered by the group's declared UTIs.
        public var distinctRestoreApps: [HandlerApp] {
            var result: [HandlerApp] = []
            var seenKeys: Set<String> = []
            for uti in group.contentTypeIdentifiers {
                guard let app = restoreTargets[uti] else { continue }
                let trimmedID = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = trimmedID.isEmpty ? "path:\(app.url.standardizedFileURL.path)" : "id:\(trimmedID)"
                if seenKeys.insert(key).inserted {
                    result.append(app)
                }
            }
            return result
        }

        public init(
            group: ArchiveTypeGroup,
            status: DefaultHandlerStatus = .none,
            handlersByUTI: [String: HandlerApp?] = [:],
            restoreTargets: [String: HandlerApp] = [:],
            isSoleSystemHandler: Bool = false,
            phase: Phase = .idle
        ) {
            self.group = group
            self.status = status
            self.handlersByUTI = handlersByUTI
            self.restoreTargets = restoreTargets
            self.isSoleSystemHandler = isSoleSystemHandler
            self.phase = phase
        }
    }

    public private(set) var rows: [Row]
    public private(set) var isBusy: Bool = false
    public private(set) var isBatchRunning: Bool = false
    public private(set) var isStoppingBatch: Bool = false
    public private(set) var isRefreshing: Bool = false
    public private(set) var lastBatchSummary: BatchSetSummary? = nil
    public var installLocationWarning: String?

    @ObservationIgnored private let service: any DefaultHandlerService
    @ObservationIgnored private let previousStore: any PreviousHandlerStore
    @ObservationIgnored private let ownBundleIdentifier: String
    @ObservationIgnored private let compensationDelayNanoseconds: UInt64
    @ObservationIgnored private var pendingRefreshAfterBusy = false
    @ObservationIgnored private var pendingRefreshWhileRefreshing = false
    @ObservationIgnored private var compensationTask: Task<Void, Never>?

    public init(
        groups: [ArchiveTypeGroup],
        service: any DefaultHandlerService,
        previousStore: any PreviousHandlerStore = InMemoryPreviousHandlerStore(),
        ownBundleIdentifier: String,
        compensationDelayNanoseconds: UInt64 = 200_000_000,
        installLocationWarning: String? = nil
    ) {
        self.rows = groups.map { Row(group: $0) }
        self.service = service
        self.previousStore = previousStore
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
    /// Records the first non-Linglong previous handler per UTI upon success.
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
            let previousCandidate = rows[index].handlersByUTI[uti] ?? nil
            do {
                try await service.setDefault(forContentType: uti)
                recordPreviousHandlerIfNeeded(previousCandidate, forContentType: uti)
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
            scheduleCompensationRefresh(targetGroupIDs: [groupID], expectingLinglong: true)
        }
    }

    /// Restores every UTI in a group that has a recorded previous handler or built-in system fallback.
    /// Clears stored records as each UTI succeeds; shares `isBusy` with `setDefault` and `setAll`.
    public func restoreDefault(groupID: String) async {
        guard !isBusy else { return }
        guard let index = rows.firstIndex(where: { $0.id == groupID }) else { return }

        let targets = rows[index].restoreTargets
        let orderedTargets: [(String, HandlerApp)] = rows[index].group.contentTypeIdentifiers.compactMap { uti in
            guard let app = targets[uti] else { return nil }
            return (uti, app)
        }
        guard !orderedTargets.isEmpty else { return }

        compensationTask?.cancel()
        isBusy = true
        pendingRefreshAfterBusy = false

        rows[index].phase = .working
        var outcomePhase: Row.Phase = .idle

        for (uti, targetApp) in orderedTargets {
            do {
                try await service.restore(forContentType: uti, to: targetApp)
                previousStore.clear(forContentType: uti)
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

        pendingRefreshAfterBusy = false
        await performRefresh(respectBusyCheck: false)
        if pendingRefreshAfterBusy {
            pendingRefreshAfterBusy = false
            await performRefresh(respectBusyCheck: false)
        }

        let shouldCompensate = (outcomePhase == .idle)
            && (rows.first(where: { $0.id == groupID })?.status == .linglong)

        isBusy = false

        if shouldCompensate {
            scheduleCompensationRefresh(targetGroupIDs: [groupID], expectingLinglong: false)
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
        lastBatchSummary = nil
        isBusy = true
        isBatchRunning = true
        isStoppingBatch = false
        pendingRefreshAfterBusy = false

        var anyUTISucceeded = false
        var completedGroupIDs: Set<String> = []
        var stoppedAtName: String? = nil

        for groupID in targetIDs {
            if isStoppingBatch || Task.isCancelled {
                if stoppedAtName == nil {
                    stoppedAtName = rows.first(where: { $0.id == groupID })?.group.displayName
                }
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
                let previousCandidate = rows[index].handlersByUTI[uti] ?? nil
                do {
                    try await service.setDefault(forContentType: uti)
                    recordPreviousHandlerIfNeeded(previousCandidate, forContentType: uti)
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

            if rowOutcome == .idle && !stoppedMidRow {
                completedGroupIDs.insert(groupID)
            }

            if hitUserCancel || stoppedMidRow {
                stoppedAtName = rows[index].group.displayName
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

        let incompleteNames: [String] = targetIDs.compactMap { id in
            guard !completedGroupIDs.contains(id) else { return nil }
            return rows.first(where: { $0.id == id })?.group.displayName
        }
        lastBatchSummary = BatchSetSummary(
            succeededCount: completedGroupIDs.count,
            incompleteNames: incompleteNames,
            stoppedAtName: stoppedAtName
        )

        let unreflectedIDs = completedGroupIDs.filter { id in
            rows.first(where: { $0.id == id })?.status != .linglong
        }

        isStoppingBatch = false
        isBatchRunning = false
        isBusy = false

        if !unreflectedIDs.isEmpty {
            scheduleCompensationRefresh(targetGroupIDs: unreflectedIDs, expectingLinglong: true)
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
        phasesByGroupID: [String: Row.Phase] = [:],
        soleHandlerGroupIDs: Set<String> = [],
        batchSummary: BatchSetSummary? = nil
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
            let newStatus = DefaultHandlerEvaluator.status(
                for: ordered,
                ownBundleIdentifier: ownBundleIdentifier
            )
            let targets = computeRestoreTargets(for: utis, status: newStatus)
            rows[index].handlersByUTI = perUTI
            rows[index].status = newStatus
            rows[index].restoreTargets = targets
            rows[index].isSoleSystemHandler = (newStatus == .linglong)
                && targets.isEmpty
                && soleHandlerGroupIDs.contains(rows[index].id)
            if let explicitPhase = phasesByGroupID[rows[index].id] {
                rows[index].phase = explicitPhase
            } else if newStatus == .linglong {
                rows[index].phase = .idle
            }
        }
        lastBatchSummary = batchSummary
    }

    private func isOwnApp(_ app: HandlerApp) -> Bool {
        let ownID = ownBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ownID.isEmpty else { return false }
        return app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == ownID
    }

    private func recordPreviousHandlerIfNeeded(_ current: HandlerApp?, forContentType uti: String) {
        guard let current, !isOwnApp(current) else { return }
        if previousStore.previous(forContentType: uti) == nil {
            previousStore.record(current, forContentType: uti)
        }
    }

    private func computeRestoreTargets(
        for utis: [String],
        status: DefaultHandlerStatus
    ) -> [String: HandlerApp] {
        guard status == .linglong else { return [:] }
        var targets: [String: HandlerApp] = [:]
        for uti in utis {
            if let recorded = previousStore.previous(forContentType: uti), !isOwnApp(recorded) {
                targets[uti] = recorded
            } else if let fallback = Self.builtInSystemFallbacks[uti], !isOwnApp(fallback) {
                targets[uti] = fallback
            }
        }
        return targets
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

        // Precompute statuses & restore targets, collecting UTIs that might be sole-supported by Linglong.
        var computed: [(perUTI: [String: HandlerApp?], status: DefaultHandlerStatus, targets: [String: HandlerApp])] = []
        computed.reserveCapacity(rows.count)
        var soleCheckUTIs: [String] = []
        var seenSoleCheck: Set<String> = []

        for row in rows {
            let utis = row.group.contentTypeIdentifiers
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
            let targets = computeRestoreTargets(for: utis, status: newStatus)
            computed.append((perUTI, newStatus, targets))
            if newStatus == .linglong && targets.isEmpty {
                for uti in utis where seenSoleCheck.insert(uti).inserted {
                    soleCheckUTIs.append(uti)
                }
            }
        }

        let otherHandlersMap: [String: Bool]
        if soleCheckUTIs.isEmpty {
            otherHandlersMap = [:]
        } else {
            otherHandlersMap = await service.hasOtherDeclaredHandlers(
                forContentTypes: soleCheckUTIs,
                ownBundleIdentifier: ownBundleIdentifier
            )
            if respectBusyCheck && isBusy {
                pendingRefreshAfterBusy = true
                return
            }
        }

        for index in rows.indices {
            let utis = rows[index].group.contentTypeIdentifiers
            let item = computed[index]
            let oldStatus = rows[index].status
            rows[index].handlersByUTI = item.perUTI
            rows[index].status = item.status
            rows[index].restoreTargets = item.targets
            if item.status == .linglong && item.targets.isEmpty && !utis.isEmpty {
                rows[index].isSoleSystemHandler = utis.allSatisfy { otherHandlersMap[$0] == false }
            } else {
                rows[index].isSoleSystemHandler = false
            }
            // Clear stale `.failed` / `.cancelled` feedback when a row transitions to `.linglong`,
            // while preserving error/cancel feedback when a restore fails on a row that stays `.linglong`.
            if oldStatus != .linglong && item.status == .linglong && rows[index].phase != .working {
                rows[index].phase = .idle
            }
        }
    }

    private func scheduleCompensationRefresh(targetGroupIDs: Set<String>, expectingLinglong: Bool) {
        compensationTask?.cancel()
        guard compensationDelayNanoseconds > 0 else { return }
        let delay = compensationDelayNanoseconds
        compensationTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !Task.isCancelled, !self.isBusy else { return }
            let stillPending = targetGroupIDs.contains { id in
                guard let status = self.rows.first(where: { $0.id == id })?.status else { return false }
                return expectingLinglong ? (status != .linglong) : (status == .linglong)
            }
            if stillPending {
                await self.refresh()
            }
        }
    }
}
