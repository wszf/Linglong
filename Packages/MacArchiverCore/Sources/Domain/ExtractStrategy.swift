import Foundation

/// Default extraction destination preference (D4).
public enum ExtractDestinationPreference: String, CaseIterable, Sendable, Codable, Identifiable {
    case archiveDirectory
    case lastUsedDirectory
    case askEveryTime

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .archiveDirectory: return "压缩包所在目录"
        case .lastUsedDirectory: return "上次使用的目录"
        case .askEveryTime: return "每次询问"
        }
    }
}

/// Smart extraction root-folder creation policy (D4).
public enum RootFolderPolicy: String, CaseIterable, Sendable, Codable, Identifiable {
    case whenMultipleTopLevel
    case always
    case never

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .whenMultipleTopLevel: return "仅当顶层不止一项时（智能）"
        case .always: return "总是创建根目录"
        case .never: return "从不创建根目录"
        }
    }
}

/// Strips split-volume and multi-segment archive extensions to derive a clean root folder name (`<压缩包主名>`).
public enum ArchiveStemExtractor {
    private static let multiSegmentExtensions: [String] = [
        ".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lzma", ".tar.z"
    ]

    private static let singleArchiveExtensions: Set<String> = [
        "tgz", "tbz2", "tbz", "txz", "tzst", "taz",
        "zip", "7z", "rar", "tar", "gz", "gzip", "bz2", "xz", "zst", "z", "lzma",
        "cab", "iso", "dmg", "wim", "swm", "esd", "chm",
        "lzh", "lha", "arj", "cpio", "cpgz", "xar", "deb", "rpm", "a",
        "zipx", "jar", "war", "ear", "apk", "ipa", "cbz", "cbr", "epub", "pkg", "exe"
    ]

    /// Derives `<压缩包主名>` per PLAN_FEATURES.md §3 D4:
    /// 1) Strip volume suffixes (`.part01.rar`, `.7z.001`, `.zip.001`, `.001`, `.z01`, `.r00`)
    /// 2) Longest-match multi-segment extensions (`.tar.gz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`, `.tar.Z`, etc.)
    /// 3) Known single archive extension.
    public static func stem(for archiveURL: URL) -> String {
        var name = archiveURL.lastPathComponent

        // Step 1: Strip split-volume suffixes
        if let strippedRarPart = stripRarModernPartSuffix(name) {
            return sanitizeStem(strippedRarPart, fallback: archiveURL.lastPathComponent)
        }
        if let strippedZipOrRarPart = stripSplitAlphaNumericSuffix(name) {
            return sanitizeStem(strippedZipOrRarPart, fallback: archiveURL.lastPathComponent)
        }
        if let strippedNumeric = stripNumericSplitSuffix(name) {
            // e.g. `foo.7z.001` -> `foo.7z`, continue to Step 2/3 so we get `foo`
            name = strippedNumeric
        }

        // Step 2: Longest-match multi-segment tar.* extensions
        let lower = name.lowercased()
        for ext in multiSegmentExtensions {
            if lower.hasSuffix(ext) && name.count > ext.count {
                let candidate = String(name.dropLast(ext.count))
                return sanitizeStem(candidate, fallback: name)
            }
        }

        // Step 3: Known single archive extension
        if let dotIdx = name.lastIndex(of: ".") {
            let ext = String(name[name.index(after: dotIdx)...]).lowercased()
            let base = String(name[..<dotIdx])
            if !base.isEmpty && singleArchiveExtensions.contains(ext) {
                return sanitizeStem(base, fallback: name)
            }
        }

        return sanitizeStem(name, fallback: "Extracted")
    }

    private static func stripRarModernPartSuffix(_ name: String) -> String? {
        let lower = name.lowercased()
        guard lower.hasSuffix(".rar") else { return nil }
        let withoutRar = String(name.dropLast(4))
        let lowerWithoutRar = withoutRar.lowercased()
        guard let partRange = lowerWithoutRar.range(of: ".part", options: .backwards) else { return nil }
        let digitsStart = withoutRar.index(withoutRar.startIndex, offsetBy: lowerWithoutRar.distance(from: lowerWithoutRar.startIndex, to: partRange.upperBound))
        let prefixEnd = withoutRar.index(withoutRar.startIndex, offsetBy: lowerWithoutRar.distance(from: lowerWithoutRar.startIndex, to: partRange.lowerBound))
        let digits = withoutRar[digitsStart...]
        let prefix = String(withoutRar[..<prefixEnd])
        guard !prefix.isEmpty, !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return prefix
    }

    private static func stripSplitAlphaNumericSuffix(_ name: String) -> String? {
        guard let dotIdx = name.lastIndex(of: ".") else { return nil }
        let prefix = String(name[..<dotIdx])
        let ext = String(name[name.index(after: dotIdx)...]).lowercased()
        guard !prefix.isEmpty, ext.count >= 3 else { return nil }
        if (ext.first == "z" || ext.first == "r") && ext.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
            return prefix
        }
        return nil
    }

    private static func stripNumericSplitSuffix(_ name: String) -> String? {
        guard let dotIdx = name.lastIndex(of: ".") else { return nil }
        let prefix = String(name[..<dotIdx])
        let ext = String(name[name.index(after: dotIdx)...])
        guard !prefix.isEmpty, ext.count >= 3, ext.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return prefix
    }

    private static func sanitizeStem(_ value: String, fallback: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return fallback.isEmpty ? "Extracted" : fallback
        }
        return trimmed.replacingOccurrences(of: "/", with: "_")
    }
}

/// Top-level item descriptor used by `SmartExtractPlanner`.
public struct StagedTopLevelItem: Sendable, Equatable {
    public let name: String
    public let isDirectory: Bool

    public init(name: String, isDirectory: Bool) {
        self.name = name
        self.isDirectory = isDirectory
    }
}

/// Pure smart-extraction decision planner (D4).
public enum SmartExtractPlanner {
    private static let ignoredMetadataNames: Set<String> = ["__MACOSX", ".DS_Store"]

    /// Decides whether staging contents should be wrapped inside `<destination>/<archiveStem>/`.
    /// - Ignores `__MACOSX` and top-level `.DS_Store` when counting effective top-level items.
    /// - Prevents `Archive/Archive/...` double-nesting (case-insensitive for APFS) when policy is `.always`.
    /// - Selected-entry extraction: wraps ONLY when policy is `.always` (never for `.never` or `.whenMultipleTopLevel`).
    public static func shouldCreateRootFolder(
        topLevelItems: [StagedTopLevelItem],
        policy: RootFolderPolicy,
        archiveStem: String,
        isSelectedExtraction: Bool
    ) -> Bool {
        guard !topLevelItems.isEmpty else { return false }

        let filtered = topLevelItems.filter { !ignoredMetadataNames.contains($0.name) }
        let effective = filtered.isEmpty ? topLevelItems : filtered

        // Selected-entry extraction follows the single unambiguous D4 rule:
        // preserve relative paths; wrap in `<stem>/` ONLY under `.always` (still avoiding same-name double nesting).
        if isSelectedExtraction {
            guard policy == .always else { return false }
            if effective.count == 1,
               effective[0].isDirectory,
               effective[0].name.caseInsensitiveCompare(archiveStem) == .orderedSame {
                return false
            }
            return true
        }

        switch policy {
        case .never:
            return false
        case .whenMultipleTopLevel:
            return effective.count > 1
        case .always:
            if effective.count == 1,
               effective[0].isDirectory,
               effective[0].name.caseInsensitiveCompare(archiveStem) == .orderedSame {
                return false
            }
            return true
        }
    }
}

public struct ResolvedExtractDestination: Sendable, Equatable {
    public let url: URL
    public let requiresUserPrompt: Bool
    public let didFallbackFromUnwritableSource: Bool

    public init(url: URL, requiresUserPrompt: Bool, didFallbackFromUnwritableSource: Bool) {
        self.url = url
        self.requiresUserPrompt = requiresUserPrompt
        self.didFallbackFromUnwritableSource = didFallbackFromUnwritableSource
    }
}

/// Pure destination resolver supporting same-directory default, nested-archive origin directory,
/// and read-only source fallback (D4 + D8).
public enum ExtractDestinationResolver {
    public static func resolve(
        preference: ExtractDestinationPreference,
        archiveURL: URL,
        originDirectoryURL: URL? = nil,
        lastUsedDirectoryURL: URL? = nil,
        downloadsDirectoryURL: URL = defaultDownloadsDirectory(),
        isWritableDirectory: (URL) -> Bool = defaultIsWritableDirectory
    ) -> ResolvedExtractDestination {
        // For nested archives (D8), `originDirectoryURL` points to the outermost user archive's directory,
        // NEVER the private temporary directory holding the extracted nested archive.
        let sourceDir = (originDirectoryURL ?? archiveURL.deletingLastPathComponent()).standardizedFileURL

        switch preference {
        case .askEveryTime:
            let suggested = firstWritable([sourceDir, lastUsedDirectoryURL, downloadsDirectoryURL], check: isWritableDirectory)
                ?? downloadsDirectoryURL
            return ResolvedExtractDestination(
                url: suggested,
                requiresUserPrompt: true,
                didFallbackFromUnwritableSource: false
            )

        case .archiveDirectory:
            if isWritableDirectory(sourceDir) {
                return ResolvedExtractDestination(
                    url: sourceDir,
                    requiresUserPrompt: false,
                    didFallbackFromUnwritableSource: false
                )
            }
            if let fallback = firstWritable([lastUsedDirectoryURL, downloadsDirectoryURL], check: isWritableDirectory) {
                return ResolvedExtractDestination(
                    url: fallback,
                    requiresUserPrompt: false,
                    didFallbackFromUnwritableSource: true
                )
            }
            return ResolvedExtractDestination(
                url: downloadsDirectoryURL,
                requiresUserPrompt: true,
                didFallbackFromUnwritableSource: true
            )

        case .lastUsedDirectory:
            if let last = lastUsedDirectoryURL, isWritableDirectory(last) {
                return ResolvedExtractDestination(
                    url: last.standardizedFileURL,
                    requiresUserPrompt: false,
                    didFallbackFromUnwritableSource: false
                )
            }
            if let fallback = firstWritable([sourceDir, downloadsDirectoryURL], check: isWritableDirectory) {
                return ResolvedExtractDestination(
                    url: fallback,
                    requiresUserPrompt: false,
                    didFallbackFromUnwritableSource: false
                )
            }
            return ResolvedExtractDestination(
                url: downloadsDirectoryURL,
                requiresUserPrompt: true,
                didFallbackFromUnwritableSource: true
            )
        }
    }

    public static func defaultDownloadsDirectory() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    public static func defaultIsWritableDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return exists && isDir.boolValue && FileManager.default.isWritableFile(atPath: url.path)
    }

    private static func firstWritable(_ candidates: [URL?], check: (URL) -> Bool) -> URL? {
        for candidate in candidates {
            if let url = candidate, check(url) {
                return url.standardizedFileURL
            }
        }
        return nil
    }
}
