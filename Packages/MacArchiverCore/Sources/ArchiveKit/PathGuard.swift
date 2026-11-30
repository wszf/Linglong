import Foundation
import Domain

/// Pre-extraction full static path & link security validator per PLAN.md §4.2.
/// Must run BEFORE launching extraction; rejects zip-slip, absolute paths, drive letters,
/// escaping symlinks/hardlinks, and two-stage symlink traversal (including APFS case-insensitive collisions).
public struct PathGuard: Sendable {
    public init() {}

    public func validate(
        entries: [ArchiveEntry],
        allowLinks: Bool = true
    ) throws {
        try validateRawPaths(entries: entries, allowLinks: allowLinks)
        try validateDecodedPaths(entries: entries, allowLinks: allowLinks)
    }

    /// Pass 1 (before 7zz extracts into staging): validates raw paths reported by 7zz.
    public func validateRawPaths(
        entries: [ArchiveEntry],
        allowLinks: Bool = true
    ) throws {
        try validateEntries(entries, useDecodedPath: false, allowLinks: allowLinks)
    }

    /// Pass 2 (before moving staging items into destination): validates decoded paths after encoding conversion,
    /// catching any `..`, absolute paths, NULs, drive letters, or APFS case-insensitive symlink collisions.
    public func validateDecodedPaths(
        entries: [ArchiveEntry],
        allowLinks: Bool = true
    ) throws {
        try validateEntries(entries, useDecodedPath: true, allowLinks: allowLinks)
    }

    private func validateEntries(
        _ entries: [ArchiveEntry],
        useDecodedPath: Bool,
        allowLinks: Bool
    ) throws {
        // Track all symbolic link paths in lowercased form to catch APFS case-insensitive collisions (e.g. Sub vs sub).
        var symlinkPathsLower: Set<String> = []
        var nonSyntheticEntries: [ArchiveEntry] = []

        for entry in entries {
            let candidateRaw = useDecodedPath ? entry.path : entry.rawPath
            let candidateNormalized = useDecodedPath ? entry.path : ArchiveEntry.normalizePath(entry.rawPath)
            try validateRelativePath(candidateRaw, normalized: candidateNormalized)

            if !entry.isSynthetic {
                nonSyntheticEntries.append(entry)
            }

            if entry.isSymbolicLink {
                guard allowLinks else {
                    throw ArchiveError.unsafePath(
                        path: candidateNormalized,
                        reason: "直解降级模式禁止包含符号链接条目"
                    )
                }
                if let target = entry.symbolicLinkTarget {
                    try validateLinkTarget(
                        entryPath: candidateNormalized,
                        target: target,
                        kind: "符号链接"
                    )
                }
                symlinkPathsLower.insert(candidateNormalized.lowercased())
            }

            if entry.isHardLink {
                guard allowLinks else {
                    throw ArchiveError.unsafePath(
                        path: candidateNormalized,
                        reason: "直解降级模式禁止包含硬链接条目"
                    )
                }
                if let target = entry.hardLinkTarget {
                    try validateHardLinkTarget(entryPath: candidateNormalized, target: target)
                }
            }
        }

        // Two-stage symlink traversal check (handles both ordering directions and APFS case-insensitivity):
        // If ANY entry has a parent directory prefix that matches a symlink entry, reject the entire extraction.
        if !symlinkPathsLower.isEmpty {
            for entry in nonSyntheticEntries {
                let candidatePath = useDecodedPath ? entry.path : ArchiveEntry.normalizePath(entry.rawPath)
                let components = candidatePath.split(separator: "/", omittingEmptySubsequences: true)
                if components.count > 1 {
                    var prefix = ""
                    for comp in components.dropLast() {
                        prefix = prefix.isEmpty ? String(comp) : "\(prefix)/\(comp)"
                        if symlinkPathsLower.contains(prefix.lowercased()) {
                            throw ArchiveError.unsafePath(
                                path: candidatePath,
                                reason: "路径经过符号链接「\(prefix)」，存在两段式符号链接穿越风险"
                            )
                        }
                    }
                }
            }
        }
    }

    /// Validates that an entry path is strictly relative with no drive letters, leading slashes, NULs, or `..`.
    public func validateRelativePath(_ rawPath: String, normalized: String) throws {
        if rawPath.isEmpty || normalized.isEmpty {
            throw ArchiveError.unsafePath(path: rawPath, reason: "条目路径为空")
        }

        if rawPath.contains("\0") || normalized.contains("\0") {
            throw ArchiveError.unsafePath(path: rawPath, reason: "路径包含非法空字节")
        }

        if rawPath.hasPrefix("/") || rawPath.hasPrefix("\\") || normalized.hasPrefix("/") {
            throw ArchiveError.unsafePath(path: rawPath, reason: "禁止解压绝对路径")
        }

        // Windows drive-letter prefix (e.g. "C:", "C:/foo", "D:\bar")
        if rawPath.count >= 2 {
            let chars = Array(rawPath)
            if chars[0].isASCII && chars[0].isLetter && chars[1] == ":" {
                throw ArchiveError.unsafePath(path: rawPath, reason: "禁止解压包含盘符的路径")
            }
        }

        let unified = rawPath.replacingOccurrences(of: "\\", with: "/")
        for segment in unified.split(separator: "/", omittingEmptySubsequences: false) {
            if segment == ".." {
                throw ArchiveError.unsafePath(path: rawPath, reason: "路径包含上级目录穿越成分（..）")
            }
        }
    }

    /// Validates that a symlink target is relative and stays within the extraction root when resolved lexically.
    public func validateLinkTarget(entryPath: String, target: String, kind: String) throws {
        if target.contains("\0") {
            throw ArchiveError.unsafePath(path: entryPath, reason: "\(kind)目标包含空字节")
        }
        if target.hasPrefix("/") || target.hasPrefix("\\") {
            throw ArchiveError.unsafePath(path: entryPath, reason: "\(kind)指向绝对路径「\(target)」")
        }
        if target.count >= 2 {
            let chars = Array(target)
            if chars[0].isASCII && chars[0].isLetter && chars[1] == ":" {
                throw ArchiveError.unsafePath(path: entryPath, reason: "\(kind)指向含盘符路径「\(target)」")
            }
        }

        // Compute lexical path from symlink's parent directory
        let parentComponents = entryPath
            .split(separator: "/", omittingEmptySubsequences: true)
            .dropLast()
            .map(String.init)

        var stack = parentComponents
        let targetUnified = target.replacingOccurrences(of: "\\", with: "/")
        for part in targetUnified.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                if stack.isEmpty {
                    throw ArchiveError.unsafePath(
                        path: entryPath,
                        reason: "\(kind)目标「\(target)」越出解压根目录"
                    )
                }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
    }

    /// Validates hardlink targets (in tar/7z, hardlink targets are archive-root-relative).
    public func validateHardLinkTarget(entryPath: String, target: String) throws {
        try validateRelativePath(target, normalized: ArchiveEntry.normalizePath(target))
        // Also verify resolving from archive root stays inside root
        var stack: [String] = []
        let unified = target.replacingOccurrences(of: "\\", with: "/")
        for part in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." {
                continue
            } else if part == ".." {
                if stack.isEmpty {
                    throw ArchiveError.unsafePath(
                        path: entryPath,
                        reason: "硬链接目标「\(target)」越出解压根目录"
                    )
                }
                stack.removeLast()
            } else {
                stack.append(String(part))
            }
        }
    }
}
