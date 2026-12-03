import Foundation
import AppKit
import CoreServices
import UniformTypeIdentifiers
import Domain

/// Production macOS implementation of `DefaultHandlerService` backed by `NSWorkspace` and `UTType`.
struct SystemDefaultHandlerService: DefaultHandlerService, Sendable {
    private let ownBundleURL: URL
    private let declaredImportedUTIs: Set<String>

    init(
        ownBundleURL: URL = Bundle.main.bundleURL,
        infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:]
    ) {
        self.ownBundleURL = ownBundleURL
        let imported = (infoDictionary["UTImportedTypeDeclarations"] as? [[String: Any]]) ?? []
        let exported = (infoDictionary["UTExportedTypeDeclarations"] as? [[String: Any]]) ?? []
        self.declaredImportedUTIs = Set(
            (imported + exported).compactMap { $0["UTTypeIdentifier"] as? String }
        )
    }

    /// Detects App Translocation or read-only volume execution (e.g., running directly from a mounted DMG).
    /// Setting a transient or read-only bundle path as default handler would break file opening after reboot/eject.
    static func installLocationWarning(for appURL: URL = Bundle.main.bundleURL) -> String? {
        let resolvedApp = appURL.resolvingSymlinksInPath().standardizedFileURL
        if resolvedApp.path.contains("/AppTranslocation/") {
            return "请先将玲珑移到「应用程序」文件夹，再设为默认解压程序。"
        }
        if let values = try? resolvedApp.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           values.volumeIsReadOnly == true {
            return "请先将玲珑移到「应用程序」文件夹，再设为默认解压程序。"
        }
        let parentDir = resolvedApp.deletingLastPathComponent()
        if let parentValues = try? parentDir.resourceValues(forKeys: [.volumeIsReadOnlyKey]),
           parentValues.volumeIsReadOnly == true {
            return "请先将玲珑移到「应用程序」文件夹，再设为默认解压程序。"
        }
        return nil
    }

    func currentHandlers(forContentTypes ids: [String]) async -> [String: HandlerApp] {
        let declaredUTIs = self.declaredImportedUTIs
        return await Task.detached(priority: .userInitiated) {
            var result: [String: HandlerApp] = [:]
            let workspace = NSWorkspace.shared
            let fm = FileManager.default

            for id in ids {
                guard let contentType = Self.resolveReadContentType(for: id, declaredUTIs: declaredUTIs),
                      let appURL = workspace.urlForApplication(toOpen: contentType) else {
                    continue
                }
                let bundle = Bundle(url: appURL)
                let bundleID = bundle?.bundleIdentifier ?? ""
                let fmDisplayName = fm.displayName(atPath: appURL.path)
                let displayName = AppDisplayName.resolve(
                    localizedInfoDictionary: bundle?.localizedInfoDictionary,
                    infoDictionary: bundle?.infoDictionary,
                    fileManagerDisplayName: fmDisplayName,
                    bundleURL: appURL
                )
                result[id] = HandlerApp(
                    bundleIdentifier: bundleID,
                    displayName: displayName,
                    url: appURL
                )
            }
            return result
        }.value
    }

    func setDefault(forContentType id: String) async throws {
        guard let contentType = resolveWritableContentType(for: id) else {
            throw DefaultHandlerSetFailure.failed("系统无法识别该文件类型")
        }

        do {
            try await NSWorkspace.shared.setDefaultApplication(at: ownBundleURL, toOpen: contentType)
        } catch {
            throw DefaultHandlerSetFailure.classify(error: error)
        }
    }

    private static func resolveReadContentType(for id: String, declaredUTIs: Set<String>) -> UTType? {
        if let known = UTType(id) {
            return known
        }
        if declaredUTIs.contains(id) {
            return UTType(importedAs: id)
        }
        return nil
    }

    private func resolveWritableContentType(for id: String) -> UTType? {
        if let known = UTType(id) {
            return known
        }
        // Freshly unzipped bundles may not be indexed by LaunchServices yet; register current bundle and retry.
        LSRegisterURL(ownBundleURL as CFURL, false)
        if let retried = UTType(id) {
            return retried
        }
        if declaredImportedUTIs.contains(id) {
            return UTType(importedAs: id)
        }
        return nil
    }
}

/// Main-actor icon cache mapping application bundle paths to 20pt `NSImage` icons.
/// Kept separate from `Sendable` services because `NSImage` is not `Sendable` under Swift 6.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private var cache: [String: NSImage] = [:]
    private let iconSize = NSSize(width: 20, height: 20)

    func icon(for appURL: URL) -> NSImage {
        let key = appURL.standardizedFileURL.path
        if let cached = cache[key] {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        image.size = iconSize
        cache[key] = image
        return image
    }
}

/// Resolves user-facing filename extensions for `ArchiveTypeGroup` and per-UTI tooltips in the App layer,
/// preferring clean `Info.plist` imported declarations before falling back to system `UTType` tags.
enum ArchiveExtensionResolver {
    static func extensions(forUTI uti: String, in group: ArchiveTypeGroup) -> [String] {
        if let declared = group.declaredExtensionsByUTI[uti], !declared.isEmpty {
            return declared
        }
        let rawTags = UTType(uti)?.tags[.filenameExtension] ?? []
        return ArchiveExtensionFormatter.cleanSystemFallbackExtensions(rawTags)
    }

    static func extensions(for group: ArchiveTypeGroup) -> [String] {
        var combined: [String] = []
        var seenLower: Set<String> = []

        for uti in group.contentTypeIdentifiers {
            for ext in extensions(forUTI: uti, in: group) {
                if seenLower.insert(ext.lowercased()).inserted {
                    combined.append(ext)
                }
            }
        }
        return combined
    }

    static func displaySubtitle(for group: ArchiveTypeGroup) -> String {
        let exts = extensions(for: group)
        let formatted = ArchiveExtensionFormatter.formatSummary(
            extensions: exts,
            supplementNote: group.extensionSupplementNote,
            maxCount: 4
        )
        if !formatted.isEmpty {
            return formatted
        }
        return group.contentTypeIdentifiers.first ?? ""
    }

    /// Formats a per-UTI ownership breakdown for `.mixed` rows, suitable for `.help(...)` and accessibility values.
    static func mixedBreakdownText(for row: DefaultHandlerModel.Row, ownBundleIdentifier: String) -> String {
        var lines: [String] = []
        for uti in row.group.contentTypeIdentifiers {
            let exts = extensions(forUTI: uti, in: row.group)
            let label = exts.isEmpty
                ? uti
                : exts.prefix(3).map { ".\($0)" }.joined(separator: ", ")
            let appName: String
            if let app = row.handlersByUTI[uti] ?? nil {
                if !ownBundleIdentifier.isEmpty && app.bundleIdentifier == ownBundleIdentifier {
                    appName = "玲珑"
                } else {
                    appName = app.displayName
                }
            } else {
                appName = "无默认程序"
            }
            lines.append("\(label)：\(appName)")
        }
        return lines.joined(separator: "\n")
    }
}
