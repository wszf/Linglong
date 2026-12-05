import Foundation

/// High-level grouping for declared archive document types.
/// Batch "set all" only targets `.commonArchive` so disk images and installers are never hijacked silently.
public enum ArchiveTypeCategory: String, Sendable, Equatable, CaseIterable {
    case commonArchive
    case diskImageAndPackage
}

/// A single document type entry parsed from `CFBundleDocumentTypes` in `Info.plist`.
public struct ArchiveTypeGroup: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let displayName: String
    public let category: ArchiveTypeCategory
    public let contentTypeIdentifiers: [String]
    /// Clean filename extensions declared in `UTImportedTypeDeclarations` / `UTExportedTypeDeclarations`,
    /// keyed by content type identifier (multi-segment dotted items excluded).
    public let declaredExtensionsByUTI: [String: [String]]
    /// Deduplicated clean extensions declared directly in `Info.plist` for this group.
    public let declaredExtensions: [String]
    /// Optional Chinese note explaining compound extensions handled by this outer compression UTI
    /// (e.g. `（含 .tar.gz）` on GZIP).
    public let extensionSupplementNote: String?

    public init(
        id: String,
        name: String,
        displayName: String? = nil,
        category: ArchiveTypeCategory = .commonArchive,
        contentTypeIdentifiers: [String],
        declaredExtensionsByUTI: [String: [String]] = [:],
        declaredExtensions: [String] = [],
        extensionSupplementNote: String? = nil
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName ?? name
        self.category = category
        self.contentTypeIdentifiers = contentTypeIdentifiers
        self.declaredExtensionsByUTI = declaredExtensionsByUTI
        self.declaredExtensions = declaredExtensions
        self.extensionSupplementNote = extensionSupplementNote
    }
}

/// Parses `CFBundleDocumentTypes` and `UTImportedTypeDeclarations` from an `Info.plist` dictionary
/// into ordered, deduplicated `ArchiveTypeGroup` entries without depending on `UTType` or AppKit.
public enum DocumentTypeCatalog {
    /// Disk image and installer/package UTIs that should not be changed automatically by batch "set all".
    public static let diskImageAndPackageUTIs: Set<String> = [
        "com.apple.disk-image-udif",
        "public.iso-image",
        "com.microsoft.wim-archive",
        "com.microsoft.chm-archive",
        "org.debian.deb-archive",
        "com.redhat.rpm-archive",
        "com.sun.java-archive",
        "com.sun.web-application-archive",
        "com.sun.enterprise-application-archive",
        "com.android.package-archive",
        "com.apple.itunes.ipa",
    ]

    /// Concise Chinese UI labels keyed by `CFBundleTypeName`.
    /// Unmapped entries added to `Info.plist` automatically fall back to their original `CFBundleTypeName`.
    private static let localizedDisplayNamesByTypeName: [String: String] = [
        "ZIP Archive": "ZIP 压缩包",
        "RAR Archive": "RAR 压缩包",
        "7-Zip Archive": "7-Zip 压缩包",
        "TAR Archive": "TAR 归档",
        "GZIP Archive": "GZIP",
        "GZIP-Compressed TAR Archive": "TGZ（TAR+GZIP）",
        "BZIP2 Archive": "BZIP2",
        "BZIP2-Compressed TAR Archive": "TBZ（TAR+BZIP2）",
        "XZ Archive": "XZ",
        "XZ-Compressed TAR Archive": "TXZ（TAR+XZ）",
        "Cabinet Archive": "CAB 压缩包",
        "ISO Disk Image": "ISO 光盘映像",
        "Disk Image": "macOS 磁盘映像",
        "Windows Imaging Archive": "WIM 磁盘映像",
        "Compiled HTML Help Archive": "CHM 帮助文档",
        "LHA Archive": "LHA / LZH 压缩包",
        "ARJ Archive": "ARJ 压缩包",
        "CPIO Archive": "CPIO 归档",
        "XAR Archive": "XAR 归档",
        "Zstandard Archive": "Zstandard",
        "Unix Compress Archive": "Unix 压缩包",
        "LZMA Archive": "LZMA",
        "Debian Package Archive": "Debian 安装包",
        "RPM Package Archive": "RPM 安装包",
        "ZIPX Archive": "ZIPX 压缩包",
        "Java Archive": "Java 归档",
        "Mobile Application Package": "移动应用安装包",
        "Comic Book Archive": "漫画归档",
        "Split Archive Entry Volume": "分卷压缩首卷",
    ]

    /// Compound `.tar.*` files resolve in macOS Finder by their final extension to the outer compression UTI.
    private static let extensionSupplementByPrimaryUTI: [String: String] = [
        "org.gnu.gnu-zip-archive": "（含 .tar.gz）",
        "public.bzip2-archive": "（含 .tar.bz2）",
        "org.tukaani.xz-archive": "（含 .tar.xz）",
        "com.facebook.zst-archive": "（含 .tar.zst）",
        "public.z-archive": "（含 .tar.Z）",
    ]

    public static func category(forContentTypeIdentifiers utis: [String]) -> ArchiveTypeCategory {
        if utis.contains(where: { diskImageAndPackageUTIs.contains($0) }) {
            return .diskImageAndPackage
        }
        return .commonArchive
    }

    public static func displayName(forTypeName name: String) -> String {
        localizedDisplayNamesByTypeName[name] ?? name
    }

    public static func extensionSupplementNote(forContentTypeIdentifiers utis: [String]) -> String? {
        for uti in utis {
            if let note = extensionSupplementByPrimaryUTI[uti] {
                return note
            }
        }
        return nil
    }

    /// Extracts declared single-segment filename extensions from `UTImportedTypeDeclarations`
    /// and `UTExportedTypeDeclarations` in an `Info.plist` dictionary.
    public static func declaredExtensionsByUTI(infoDictionary: [String: Any]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        let keys = ["UTImportedTypeDeclarations", "UTExportedTypeDeclarations"]
        for key in keys {
            guard let declarations = infoDictionary[key] as? [[String: Any]] else { continue }
            for decl in declarations {
                guard let rawID = decl["UTTypeIdentifier"] as? String else { continue }
                let uti = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !uti.isEmpty else { continue }
                guard let tags = decl["UTTypeTagSpecification"] as? [String: Any] else { continue }

                let rawExtensions: [String]
                if let list = tags["public.filename-extension"] as? [String] {
                    rawExtensions = list
                } else if let single = tags["public.filename-extension"] as? String {
                    rawExtensions = [single]
                } else {
                    continue
                }

                let cleaned = ArchiveExtensionFormatter.cleanDeclaredExtensions(rawExtensions)
                if !cleaned.isEmpty {
                    var existing = result[uti] ?? []
                    var seenLower = Set(existing.map { $0.lowercased() })
                    for ext in cleaned {
                        if seenLower.insert(ext.lowercased()).inserted {
                            existing.append(ext)
                        }
                    }
                    result[uti] = existing
                }
            }
        }
        return result
    }

    /// Parses `CFBundleDocumentTypes`, keeping plist order, deduplicating UTIs globally
    /// (retaining only first occurrence across groups), and skipping empty entries.
    public static func groups(infoDictionary: [String: Any]) -> [ArchiveTypeGroup] {
        guard let documentTypes = infoDictionary["CFBundleDocumentTypes"] as? [[String: Any]] else {
            return []
        }

        let allDeclaredExtensions = declaredExtensionsByUTI(infoDictionary: infoDictionary)
        var seenUTIs: Set<String> = []
        var usedIDs: Set<String> = []
        var groups: [ArchiveTypeGroup] = []

        for entry in documentTypes {
            let rawName = (entry["CFBundleTypeName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard let rawUTIs = entry["LSItemContentTypes"] as? [String] else { continue }

            var uniqueUTIs: [String] = []
            for rawUTI in rawUTIs {
                let uti = rawUTI.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !uti.isEmpty else { continue }
                if seenUTIs.insert(uti).inserted {
                    uniqueUTIs.append(uti)
                }
            }

            guard !uniqueUTIs.isEmpty else { continue }

            let name = rawName.isEmpty ? uniqueUTIs[0] : rawName
            // Use the first globally unique UTI as the group ID so duplicate CFBundleTypeName values never collide.
            let baseID = uniqueUTIs[0]
            var uniqueID = baseID
            var suffix = 2
            while !usedIDs.insert(uniqueID).inserted {
                uniqueID = "\(baseID)#\(suffix)"
                suffix += 1
            }

            var groupDeclaredByUTI: [String: [String]] = [:]
            var flattenedDeclared: [String] = []
            var seenExtLower: Set<String> = []
            for uti in uniqueUTIs {
                if let exts = allDeclaredExtensions[uti], !exts.isEmpty {
                    groupDeclaredByUTI[uti] = exts
                    for ext in exts {
                        if seenExtLower.insert(ext.lowercased()).inserted {
                            flattenedDeclared.append(ext)
                        }
                    }
                }
            }

            groups.append(
                ArchiveTypeGroup(
                    id: uniqueID,
                    name: name,
                    displayName: displayName(forTypeName: name),
                    category: category(forContentTypeIdentifiers: uniqueUTIs),
                    contentTypeIdentifiers: uniqueUTIs,
                    declaredExtensionsByUTI: groupDeclaredByUTI,
                    declaredExtensions: flattenedDeclared,
                    extensionSupplementNote: extensionSupplementNote(forContentTypeIdentifiers: uniqueUTIs)
                )
            )
        }

        return groups
    }
}

/// Pure formatting and filtering utilities for archive filename extensions displayed in Settings.
public enum ArchiveExtensionFormatter {
    /// Cleans extensions declared in `Info.plist`: strips leading dots/whitespace, drops multi-segment dotted items
    /// (such as `tar.gz` / `tar.xz` which macOS Finder never matches as a single extension), and deduplicates.
    public static func cleanDeclaredExtensions(_ extensions: [String]) -> [String] {
        var result: [String] = []
        var seenLower: Set<String> = []
        for raw in extensions {
            let normalized = normalizeSingleExtension(raw)
            guard !normalized.isEmpty, !normalized.contains(".") else { continue }
            if seenLower.insert(normalized.lowercased()).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    /// Cleans fallback extensions queried from system `UTType` tags: filters out dotted multi-segment entries
    /// and split-volume sequence noise (`r00`..`r99`, `000`..`099`) often injected by third-party archivers.
    public static func cleanSystemFallbackExtensions(_ extensions: [String]) -> [String] {
        var result: [String] = []
        var seenLower: Set<String> = []
        for raw in extensions {
            let normalized = normalizeSingleExtension(raw)
            guard !normalized.isEmpty, !normalized.contains(".") else { continue }
            guard !isSplitVolumeNoise(normalized) else { continue }
            if seenLower.insert(normalized.lowercased()).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    /// Returns `true` for split-volume numeric sequences (`000`..`999`, `r00`..`r99`, `z00`..`z99`)
    /// that pollute system UTI extension lists when third-party apps register hundreds of split extensions.
    public static func isSplitVolumeNoise(_ ext: String) -> Bool {
        let lower = ext.lowercased()
        if lower.count == 3, lower.allSatisfy(\.isASCII), lower.allSatisfy(\.isNumber) {
            return true
        }
        if lower.count == 3,
           let first = lower.first,
           (first == "r" || first == "z") {
            let rest = lower.dropFirst()
            if rest.allSatisfy(\.isASCII) && rest.allSatisfy(\.isNumber) {
                return true
            }
        }
        return false
    }

    /// Formats up to `maxCount` deduplicated extensions as `.ext1, .ext2` with an optional Chinese supplement note.
    public static func formatSummary(
        extensions: [String],
        supplementNote: String? = nil,
        maxCount: Int = 4
    ) -> String {
        var deduplicated: [String] = []
        var seenLower: Set<String> = []
        for raw in extensions {
            let normalized = normalizeSingleExtension(raw)
            guard !normalized.isEmpty, !normalized.contains(".") else { continue }
            if seenLower.insert(normalized.lowercased()).inserted {
                deduplicated.append(".\(normalized)")
                if deduplicated.count >= maxCount {
                    break
                }
            }
        }

        let joined = deduplicated.joined(separator: ", ")
        if let supplementNote, !supplementNote.isEmpty {
            return joined.isEmpty ? supplementNote : "\(joined)\(supplementNote)"
        }
        return joined
    }

    private static func normalizeSingleExtension(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") {
            s.removeFirst()
        }
        return s
    }
}

/// Identifies an application currently registered as the default handler for a content type.
public struct HandlerApp: Sendable, Equatable {
    public let bundleIdentifier: String
    public let displayName: String
    public let url: URL

    public init(bundleIdentifier: String, displayName: String, url: URL) {
        self.bundleIdentifier = bundleIdentifier
        self.displayName = displayName
        self.url = url
    }
}

/// Resolves a clean user-facing application display name without trailing `.app`.
public enum AppDisplayName {
    public static func resolve(
        localizedInfoDictionary: [String: Any]?,
        infoDictionary: [String: Any]?,
        fileManagerDisplayName: String?,
        bundleURL: URL
    ) -> String {
        let candidates: [String?] = [
            localizedInfoDictionary?["CFBundleDisplayName"] as? String,
            localizedInfoDictionary?["CFBundleName"] as? String,
            infoDictionary?["CFBundleDisplayName"] as? String,
            infoDictionary?["CFBundleName"] as? String,
            fileManagerDisplayName,
        ]
        for candidate in candidates {
            if let cleaned = normalized(candidate) {
                return cleaned
            }
        }
        let stem = strippingAppExtension(bundleURL.deletingPathExtension().lastPathComponent)
        if !stem.isEmpty {
            return stem
        }
        return bundleURL.lastPathComponent
    }

    public static func strippingAppExtension(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasSuffix(".app"), trimmed.count > 4 {
            return String(trimmed.dropLast(4))
        }
        return trimmed
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let stripped = strippingAppExtension(value)
        return stripped.isEmpty ? nil : stripped
    }
}

/// Aggregated default-handler ownership status for an `ArchiveTypeGroup`.
public enum DefaultHandlerStatus: Sendable, Equatable {
    case linglong
    case other(HandlerApp)
    case none
    case mixed
}

/// Pure status evaluator mapping per-UTI handlers to a group's `DefaultHandlerStatus`.
public enum DefaultHandlerEvaluator {
    public static func status(
        for handlers: [HandlerApp?],
        ownBundleIdentifier: String
    ) -> DefaultHandlerStatus {
        guard !handlers.isEmpty else { return .none }

        let nonNil = handlers.compactMap { $0 }
        if nonNil.isEmpty {
            return .none
        }
        if nonNil.count != handlers.count {
            return .mixed
        }

        let ownID = ownBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ownID.isEmpty,
           nonNil.allSatisfy({ $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == ownID }) {
            return .linglong
        }

        guard let first = nonNil.first else { return .none }
        let firstID = first.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !firstID.isEmpty {
            if nonNil.allSatisfy({ $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines) == firstID }) {
                return .other(first)
            }
            return .mixed
        }

        // When bundleIdentifier is missing, only treat handlers as identical if their standardized URLs match.
        let firstURL = first.url.standardizedFileURL
        if nonNil.allSatisfy({
            $0.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.url.standardizedFileURL == firstURL
        }) {
            return .other(first)
        }
        return .mixed
    }
}

/// Snapshot of one error layer in an `NSError` / `NSUnderlyingErrorKey` chain.
public struct ErrorChainLink: Sendable, Equatable {
    public let domain: String
    public let code: Int
    public let description: String

    public init(domain: String, code: Int, description: String) {
        self.domain = domain
        self.code = code
        self.description = description
    }
}

/// Normalized failure outcomes when changing a default handler via LaunchServices / NSWorkspace.
public enum DefaultHandlerSetFailure: Error, Sendable, Equatable, LocalizedError {
    case userCancelled
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .userCancelled:
            return "已取消"
        case .failed(let message):
            return message
        }
    }

    /// Classifies an error chain (outer error followed by underlying errors).
    public static func classify(errorChain: [ErrorChainLink]) -> DefaultHandlerSetFailure {
        // 1. Check every layer for user cancellation (Cocoa 3072, OSStatus -128, or localized cancel text).
        for link in errorChain {
            if link.domain == NSCocoaErrorDomain && link.code == NSUserCancelledError {
                return .userCancelled
            }
            if link.domain == NSOSStatusErrorDomain && link.code == -128 {
                return .userCancelled
            }
            if link.description.localizedCaseInsensitiveContains("cancel")
                || link.description.contains("取消") {
                return .userCancelled
            }
        }

        // 2. Map well-known LaunchServices / Carbon OSStatus codes to readable Chinese messages.
        for link in errorChain where link.domain == NSOSStatusErrorDomain {
            if let mapped = localizedOSStatusMessage(for: link.code) {
                return .failed(mapped)
            }
        }

        // 3. Fallback for unmapped OSStatus errors.
        if let osLink = errorChain.first(where: { $0.domain == NSOSStatusErrorDomain }) {
            return .failed("无法修改系统默认程序（错误码 \(osLink.code)）")
        }

        // 4. Fallback for other domains: surface readable descriptions or a generic Chinese message.
        for link in errorChain {
            let trimmed = link.description.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.hasPrefix("The operation couldn’t be completed"),
               !trimmed.hasPrefix("The operation couldn't be completed"),
               !trimmed.hasPrefix("操作未能完成") {
                return .failed(trimmed)
            }
        }

        return .failed("无法修改系统默认程序，请稍后重试")
    }

    /// Convenience single-layer overload.
    public static func classify(domain: String, code: Int, description: String) -> DefaultHandlerSetFailure {
        classify(errorChain: [ErrorChainLink(domain: domain, code: code, description: description)])
    }

    /// Walks an `Error` and its `NSUnderlyingErrorKey` chain and classifies it.
    public static func classify(error: any Error) -> DefaultHandlerSetFailure {
        if let alreadyClassified = error as? DefaultHandlerSetFailure {
            return alreadyClassified
        }

        var chain: [ErrorChainLink] = []
        var current: NSError? = error as NSError
        var depth = 0
        while let err = current, depth < 8 {
            chain.append(
                ErrorChainLink(
                    domain: err.domain,
                    code: err.code,
                    description: err.localizedDescription
                )
            )
            current = err.userInfo[NSUnderlyingErrorKey] as? NSError
            depth += 1
        }
        return classify(errorChain: chain)
    }

    private static func localizedOSStatusMessage(for code: Int) -> String? {
        switch code {
        case -10814:
            return "系统尚未注册玲珑，请将应用移至「应用程序」后重试"
        case -54:
            return "权限不足，无法修改系统默认程序"
        case -10815:
            return "系统无法识别该文件类型"
        case -10811:
            return "当前应用包无效，请将应用移至「应用程序」后重试"
        case -10820:
            return "应用未声明支持该文件类型"
        default:
            return nil
        }
    }
}

/// Persistence abstraction recording the original non-Linglong handler before Linglong takes over a UTI.
public protocol PreviousHandlerStore: Sendable {
    func previous(forContentType id: String) -> HandlerApp?
    func record(_ app: HandlerApp, forContentType id: String)
    func clear(forContentType id: String)
}

/// Thread-safe in-memory implementation of `PreviousHandlerStore` for tests, previews, and default injection.
public final class InMemoryPreviousHandlerStore: PreviousHandlerStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: HandlerApp]

    public init(initial: [String: HandlerApp] = [:]) {
        self.storage = initial
    }

    public func previous(forContentType id: String) -> HandlerApp? {
        lock.lock()
        defer { lock.unlock() }
        return storage[id]
    }

    public func record(_ app: HandlerApp, forContentType id: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[id] = app
    }

    public func clear(forContentType id: String) {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: id)
    }

    public func snapshot() -> [String: HandlerApp] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Summary of a completed `DefaultHandlerModel.setAll()` batch operation.
public struct BatchSetSummary: Sendable, Equatable {
    public let succeededCount: Int
    public let incompleteNames: [String]
    public let stoppedAtName: String?

    public var incompleteCount: Int {
        incompleteNames.count
    }

    public init(
        succeededCount: Int,
        incompleteNames: [String],
        stoppedAtName: String? = nil
    ) {
        self.succeededCount = succeededCount
        self.incompleteNames = incompleteNames
        self.stoppedAtName = stoppedAtName
    }

    /// Concise Chinese one-line summary rendered at the bottom of the Settings summary card.
    public var formattedDescription: String {
        var result = "本次已设置 \(succeededCount) 项，\(incompleteCount) 项未完成"
        if !incompleteNames.isEmpty {
            let preview: String
            if incompleteNames.count > 4 {
                preview = incompleteNames.prefix(4).joined(separator: "、") + "…"
            } else {
                preview = incompleteNames.joined(separator: "、")
            }
            result += "（\(preview)）"
        }
        if let stoppedAtName, !stoppedAtName.isEmpty {
            result += "，已在 “\(stoppedAtName)” 处停止"
        }
        return result
    }
}

/// Abstraction over macOS LaunchServices default-handler lookup, assignment, and restoration.
public protocol DefaultHandlerService: Sendable {
    func currentHandlers(forContentTypes ids: [String]) async -> [String: HandlerApp]
    func setDefault(forContentType id: String) async throws
    func restore(forContentType id: String, to app: HandlerApp) async throws
    func hasOtherDeclaredHandlers(forContentTypes ids: [String], ownBundleIdentifier: String) async -> [String: Bool]
}

public extension DefaultHandlerService {
    func restore(forContentType id: String, to app: HandlerApp) async throws {
        throw DefaultHandlerSetFailure.failed("当前服务不支持恢复默认程序")
    }

    func hasOtherDeclaredHandlers(forContentTypes ids: [String], ownBundleIdentifier: String) async -> [String: Bool] {
        [:]
    }
}
