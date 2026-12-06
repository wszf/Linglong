import Foundation

/// Default action taken when an archive is opened externally (e.g. Finder double-click or "Open With").
public enum ArchiveOpenAction: String, CaseIterable, Sendable, Codable, Identifiable, Equatable, Hashable {
    case extract
    case browse

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .extract: return "直接解压"
        case .browse: return "打开浏览窗口"
        }
    }
}

/// Resolves the effective action for an external open event given the configured default and Option key state.
public enum OpenRoutingPolicy {
    public static func resolve(action: ArchiveOpenAction, optionKeyHeld: Bool) -> ArchiveOpenAction {
        guard optionKeyHeld else { return action }
        switch action {
        case .extract: return .browse
        case .browse: return .extract
        }
    }
}

/// Pure destination policy for Quick Extract ("Open-to-Extract").
/// Always targets the archive's parent directory, ignoring the browser window's
/// `defaultDestinationPreference` and `lastExtractDestinationPath`.
/// When the archive's directory is unwritable, falls back only to `downloadsDirectoryURL`
/// (or requests user prompt if Downloads is also unwritable).
public enum QuickExtractDestinationPolicy {
    public static func resolveDestination(
        archiveURL: URL,
        userDefaultPreference _: ExtractDestinationPreference = .archiveDirectory,
        lastUsedDirectoryURL _: URL? = nil,
        downloadsDirectoryURL: URL = ExtractDestinationResolver.defaultDownloadsDirectory(),
        isWritableDirectory: (URL) -> Bool = ExtractDestinationResolver.defaultIsWritableDirectory
    ) -> ResolvedExtractDestination {
        ExtractDestinationResolver.resolve(
            preference: .archiveDirectory,
            archiveURL: archiveURL,
            originDirectoryURL: nil,
            lastUsedDirectoryURL: nil,
            downloadsDirectoryURL: downloadsDirectoryURL,
            isWritableDirectory: isWritableDirectory
        )
    }
}

/// Pure policy deciding whether the app may terminate automatically after completing a cold-start quick extract.
public enum QuickExtractQuitPolicy {
    public static func shouldQuit(
        enabled: Bool,
        launchedByOpenEvent: Bool,
        otherVisibleWindowCount: Int,
        pendingJobs: Int,
        miniaturizedWindowCount: Int = 0,
        isApplicationHidden: Bool = false,
        hasActiveBackgroundWork: Bool = false
    ) -> Bool {
        enabled
            && launchedByOpenEvent
            && otherVisibleWindowCount == 0
            && miniaturizedWindowCount == 0
            && !isApplicationHidden
            && pendingJobs == 0
            && !hasActiveBackgroundWork
    }
}

/// Naming convention used when auto-renaming colliding extraction targets.
public enum CollisionNaming: String, CaseIterable, Sendable, Codable, Equatable, Hashable {
    /// Parenthesized index starting at 1: `file (1).txt`, `dir (1)`.
    case parenthesized
    /// Space-separated index starting at 2: `file 2.txt`, `dir 2`.
    case spaceIndex

    public var startingIndex: Int {
        switch self {
        case .parenthesized: return 1
        case .spaceIndex: return 2
        }
    }
}

/// Pure filename/directory-name collision generator shared by staging movers and tests.
public enum CollisionNamer {
    /// Known macOS package directory extensions where inserting the suffix before the extension
    /// keeps the bundle type intact (e.g. `Demo 2.app` instead of `Demo.app 2`).
    private static let packageDirectoryExtensions: Set<String> = [
        "app", "bundle", "framework", "kext", "plugin",
        "prefpane", "qlgenerator", "rtfd", "scptd",
        "xcodeproj", "xcworkspace", "playground"
    ]

    public static func candidateName(
        filename: String,
        index: Int,
        style: CollisionNaming,
        isDirectory: Bool = false
    ) -> String {
        let (stem, ext) = splitStemAndExtension(filename: filename, isDirectory: isDirectory)
        switch style {
        case .parenthesized:
            return ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
        case .spaceIndex:
            return ext.isEmpty ? "\(stem) \(index)" : "\(stem) \(index).\(ext)"
        }
    }

    private static func splitStemAndExtension(filename: String, isDirectory: Bool) -> (stem: String, ext: String) {
        let ext = (filename as NSString).pathExtension
        guard !ext.isEmpty, filename.count > ext.count + 1 else {
            return (filename, "")
        }

        if isDirectory && !packageDirectoryExtensions.contains(ext.lowercased()) {
            return (filename, "")
        }

        let stem = String(filename.dropLast(ext.count + 1))
        return (stem, ext)
    }
}
