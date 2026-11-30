import Foundation

public struct ArchiveNode: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let entry: ArchiveEntry?
    public var children: [ArchiveNode]

    public var isDirectory: Bool {
        if let entry { return entry.isDirectory }
        return true
    }

    public init(path: String, name: String, entry: ArchiveEntry? = nil, children: [ArchiveNode] = []) {
        self.path = path
        self.name = name
        self.entry = entry
        self.children = children
    }
}

public struct ArchiveListing: Sendable, Equatable {
    public let archiveURL: URL
    public let volumeURLs: [URL]
    public let format: ArchiveFormat
    public let entries: [ArchiveEntry]
    public let entriesByPath: [String: ArchiveEntry]
    public let rootChildren: [ArchiveNode]
    public let requiresPasswordToList: Bool
    public let totalUncompressedSize: UInt64
    public let totalPackedSize: UInt64?
    public let isSolid: Bool
    public let usesCompressedTarPipeline: Bool
    public let selectedEncoding: FilenameEncoding
    public let resolvedEncoding: FilenameEncoding
    public let usedFallbackEncoding: Bool
    public let supportsFilenameEncodingSelection: Bool
    public let looksGarbled: Bool

    public var isMultiVolume: Bool {
        volumeURLs.count > 1
    }

    /// True when at least one non-synthetic entry has a decoded path that differs from 7zz's raw path,
    /// requiring staging remapping on extraction and drag-out.
    public var hasEncodedPathRemapping: Bool {
        entries.contains { entry in
            !entry.isSynthetic && entry.rawFileNameBytes != nil && entry.path != entry.rawPath
        }
    }

    public init(
        archiveURL: URL,
        format: ArchiveFormat,
        entries: [ArchiveEntry],
        requiresPasswordToList: Bool = false,
        isSolid: Bool = false,
        usesCompressedTarPipeline: Bool = false,
        volumeURLs: [URL]? = nil,
        selectedEncoding: FilenameEncoding = .auto,
        resolvedEncoding: FilenameEncoding = .utf8,
        usedFallbackEncoding: Bool = false,
        supportsFilenameEncodingSelection: Bool = false,
        looksGarbled: Bool = false
    ) {
        self.archiveURL = archiveURL
        self.volumeURLs = (volumeURLs?.isEmpty == false) ? volumeURLs! : [archiveURL]
        self.format = format
        self.requiresPasswordToList = requiresPasswordToList
        self.isSolid = isSolid
        self.usesCompressedTarPipeline = usesCompressedTarPipeline
        self.selectedEncoding = selectedEncoding
        self.resolvedEncoding = resolvedEncoding
        self.usedFallbackEncoding = usedFallbackEncoding
        self.supportsFilenameEncodingSelection = supportsFilenameEncodingSelection
        self.looksGarbled = looksGarbled

        let completedEntries = Self.ensureIntermediateDirectories(for: entries)
        self.entries = completedEntries

        var byPath: [String: ArchiveEntry] = [:]
        byPath.reserveCapacity(completedEntries.count)
        var totalUncompressed: UInt64 = 0
        var totalPacked: UInt64 = 0
        var hasAnyPacked = false

        for entry in completedEntries {
            byPath[entry.path] = entry
            if !entry.isDirectory {
                totalUncompressed &+= entry.uncompressedSize
                if let p = entry.packedSize {
                    totalPacked &+= p
                    hasAnyPacked = true
                }
            }
        }

        self.entriesByPath = byPath
        self.totalUncompressedSize = totalUncompressed
        self.totalPackedSize = hasAnyPacked ? totalPacked : nil
        self.rootChildren = Self.buildTree(from: completedEntries)
    }

    public static func passwordRequired(
        archiveURL: URL,
        format: ArchiveFormat,
        volumeURLs: [URL]? = nil
    ) -> ArchiveListing {
        ArchiveListing(
            archiveURL: archiveURL,
            format: format,
            entries: [],
            requiresPasswordToList: true,
            volumeURLs: volumeURLs
        )
    }

    public func children(ofDirectory path: String) -> [ArchiveEntry] {
        let normalized = path.isEmpty ? "" : ArchiveEntry.normalizePath(path)
        return entries
            .filter { $0.parentPath == normalized }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    /// Ensure missing parent directories are synthesized so tree navigation is always complete.
    private static func ensureIntermediateDirectories(for entries: [ArchiveEntry]) -> [ArchiveEntry] {
        var existingByPath: [String: ArchiveEntry] = [:]
        var ordered: [ArchiveEntry] = []

        for entry in entries {
            guard !entry.path.isEmpty else { continue }
            if existingByPath[entry.path] == nil {
                existingByPath[entry.path] = entry
                ordered.append(entry)
            } else if let existing = existingByPath[entry.path], existing.isSynthetic, !entry.isSynthetic {
                existingByPath[entry.path] = entry
                if let idx = ordered.firstIndex(where: { $0.path == entry.path }) {
                    ordered[idx] = entry
                }
            }
        }

        var synthesized: [ArchiveEntry] = []
        var syntheticPaths: Set<String> = []

        for entry in ordered {
            let parts = entry.path.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count > 1 {
                var current = ""
                for part in parts.dropLast() {
                    current = current.isEmpty ? String(part) : "\(current)/\(part)"
                    if existingByPath[current] == nil && !syntheticPaths.contains(current) {
                        syntheticPaths.insert(current)
                        let dirEntry = ArchiveEntry(
                            path: current,
                            isDirectory: true,
                            isSynthetic: true
                        )
                        synthesized.append(dirEntry)
                    }
                }
            }
        }

        return ordered + synthesized
    }

    private static func buildTree(from entries: [ArchiveEntry]) -> [ArchiveNode] {
        var childrenMap: [String: [ArchiveEntry]] = [:]
        for entry in entries {
            childrenMap[entry.parentPath, default: []].append(entry)
        }

        func makeNodes(parentPath: String) -> [ArchiveNode] {
            let items = (childrenMap[parentPath] ?? []).sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory {
                    return lhs.isDirectory && !rhs.isDirectory
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return items.map { entry in
                let sub = entry.isDirectory ? makeNodes(parentPath: entry.path) : []
                return ArchiveNode(path: entry.path, name: entry.name, entry: entry, children: sub)
            }
        }

        return makeNodes(parentPath: "")
    }
}
