import Foundation
import AppKit
import Observation
import Domain
import EngineHost
import ArchiveKit

public enum EntrySortKey: String, Sendable {
    case name
    case size
    case packedSize
    case modified
}

@MainActor
@Observable
final class ArchiveSession: Identifiable {
    let id: UUID
    let engine: SevenZipEngine?
    let extractVM = ExtractViewModel()

    private(set) var archiveURL: URL?
    private(set) var listing: ArchiveListing?
    var cachedPassword: String?
    var currentDirectoryPath: String = ""
    var selectedEntryPaths: Set<String> = []
    var sortKey: EntrySortKey = .name
    var sortAscending: Bool = true

    private(set) var isLoading: Bool = false
    private(set) var isDragOutBusy: Bool = false
    private(set) var dragOutStatusText: String?
    private(set) var errorMessage: String?

    /// Hook used in C6 to prompt for password during encrypted drag-out; defaults to nil in C4.
    var requestPasswordForDragOut: ((_ entryPath: String?, _ wasWrongPassword: Bool) async -> String?)?

    private var activeDragOutCount = 0
    private var activeTask: Task<Void, Never>?

    init(id: UUID = UUID(), engine: SevenZipEngine?) {
        self.id = id
        self.engine = engine
    }

    var windowTitle: String {
        if let archiveURL {
            return archiveURL.lastPathComponent
        }
        return "MacArchiver"
    }

    var pathComponents: [(title: String, path: String)] {
        guard !currentDirectoryPath.isEmpty else { return [] }
        let parts = currentDirectoryPath.split(separator: "/", omittingEmptySubsequences: true)
        var result: [(String, String)] = []
        var acc = ""
        for part in parts {
            acc = acc.isEmpty ? String(part) : "\(acc)/\(part)"
            result.append((String(part), acc))
        }
        return result
    }

    var displayedEntries: [ArchiveEntry] {
        guard let listing else { return [] }
        let raw = listing.children(ofDirectory: currentDirectoryPath)
        return raw.sorted { lhs, rhs in
            // Always keep folders above files
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            let comparison: ComparisonResult
            switch sortKey {
            case .name:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .size:
                if lhs.uncompressedSize == rhs.uncompressedSize {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = lhs.uncompressedSize < rhs.uncompressedSize ? .orderedAscending : .orderedDescending
                }
            case .packedSize:
                let lp = lhs.packedSize ?? 0
                let rp = rhs.packedSize ?? 0
                if lp == rp {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = lp < rp ? .orderedAscending : .orderedDescending
                }
            case .modified:
                let ld = lhs.modified ?? .distantPast
                let rd = rhs.modified ?? .distantPast
                if ld == rd {
                    comparison = lhs.name.localizedStandardCompare(rhs.name)
                } else {
                    comparison = ld < rd ? .orderedAscending : .orderedDescending
                }
            }
            return sortAscending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
        }
    }

    var selectedEntries: [ArchiveEntry] {
        guard let listing else { return [] }
        return selectedEntryPaths.compactMap { listing.entriesByPath[$0] }
    }

    func open(url: URL, password: String? = nil) {
        let standardized = url.standardizedFileURL
        activeTask?.cancel()

        self.archiveURL = standardized
        self.errorMessage = nil
        self.isLoading = true
        self.selectedEntryPaths = []
        self.currentDirectoryPath = ""

        NSDocumentController.shared.noteNewRecentDocumentURL(standardized)

        guard let engine else {
            self.isLoading = false
            self.errorMessage = "未找到可用的官方 7zz 引擎。"
            return
        }

        activeTask = Task { [weak self] in
            do {
                let result = try await engine.list(url: standardized, password: password)
                guard !Task.isCancelled else { return }
                self?.listing = result
                self?.isLoading = false
                self?.errorMessage = nil
            } catch is CancellationError {
                self?.isLoading = false
            } catch ArchiveError.cancelled {
                self?.isLoading = false
            } catch {
                guard !Task.isCancelled else { return }
                self?.listing = nil
                self?.isLoading = false
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func reload() {
        guard let archiveURL else { return }
        open(url: archiveURL)
    }

    func navigateTo(directoryPath: String) {
        currentDirectoryPath = directoryPath
        selectedEntryPaths = []
    }

    func navigateUp() {
        guard !currentDirectoryPath.isEmpty else { return }
        if let slash = currentDirectoryPath.lastIndex(of: "/") {
            currentDirectoryPath = String(currentDirectoryPath[..<slash])
        } else {
            currentDirectoryPath = ""
        }
        selectedEntryPaths = []
    }

    func activate(entry: ArchiveEntry) {
        if entry.isDirectory {
            navigateTo(directoryPath: entry.path)
        }
    }

    func setDragOutBusy(_ busy: Bool, itemName: String? = nil) {
        if busy {
            activeDragOutCount += 1
            isDragOutBusy = true
            dragOutStatusText = itemName.map { "正在拖出「\($0)」…" } ?? "正在拖出解压…"
        } else {
            activeDragOutCount = max(0, activeDragOutCount - 1)
            if activeDragOutCount == 0 {
                isDragOutBusy = false
                dragOutStatusText = nil
            }
        }
    }

    func cancelActiveWork() {
        activeTask?.cancel()
        activeTask = nil
        extractVM.cancelExtraction()
        cachedPassword = nil
    }
}
