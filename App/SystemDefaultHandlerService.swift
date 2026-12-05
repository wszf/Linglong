import Foundation
import AppKit
import CoreServices
import UniformTypeIdentifiers
import OSLog
import Domain

/// `UserDefaults`-backed persistence for recording original default handlers before Linglong takes over.
final class UserDefaultsPreviousHandlerStore: PreviousHandlerStore, @unchecked Sendable {
    static let keyPrefix = "Linglong.defaultHandler.previous."

    private struct StoredHandler: Codable {
        let bundleIdentifier: String
        let displayName: String
        let path: String
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func previous(forContentType id: String) -> HandlerApp? {
        let key = Self.keyPrefix + id
        let data: Data?
        if let jsonString = defaults.string(forKey: key) {
            data = jsonString.data(using: .utf8)
        } else {
            data = defaults.data(forKey: key)
        }
        guard let data,
              let decoded = try? JSONDecoder().decode(StoredHandler.self, from: data),
              !decoded.path.isEmpty else {
            return nil
        }
        return HandlerApp(
            bundleIdentifier: decoded.bundleIdentifier,
            displayName: decoded.displayName,
            url: URL(fileURLWithPath: decoded.path)
        )
    }

    func record(_ app: HandlerApp, forContentType id: String) {
        let payload = StoredHandler(
            bundleIdentifier: app.bundleIdentifier,
            displayName: app.displayName,
            path: app.url.path
        )
        guard let data = try? JSONEncoder().encode(payload),
              let jsonString = String(data: data, encoding: .utf8) else {
            return
        }
        defaults.set(jsonString, forKey: Self.keyPrefix + id)
    }

    func clear(forContentType id: String) {
        defaults.removeObject(forKey: Self.keyPrefix + id)
    }
}

/// Production macOS implementation of `DefaultHandlerService` backed by `NSWorkspace` and `UTType`.
struct SystemDefaultHandlerService: DefaultHandlerService, Sendable {
    private let ownBundleURL: URL
    private let declaredImportedUTIs: Set<String>
    private let logger: Logger

    init(
        ownBundleURL: URL = Bundle.main.bundleURL,
        infoDictionary: [String: Any] = Bundle.main.infoDictionary ?? [:],
        bundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.wszf.Linglong"
    ) {
        self.ownBundleURL = ownBundleURL
        let imported = (infoDictionary["UTImportedTypeDeclarations"] as? [[String: Any]]) ?? []
        let exported = (infoDictionary["UTExportedTypeDeclarations"] as? [[String: Any]]) ?? []
        self.declaredImportedUTIs = Set(
            (imported + exported).compactMap { $0["UTTypeIdentifier"] as? String }
        )
        let subsystem = bundleIdentifier.isEmpty ? "com.wszf.Linglong" : bundleIdentifier
        self.logger = Logger(subsystem: subsystem, category: "defaultHandler")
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
            logger.error("setDefault uti=\(id, privacy: .public) outcome=failed reason=unrecognized_uti")
            throw DefaultHandlerSetFailure.failed("系统无法识别该文件类型")
        }

        do {
            try await NSWorkspace.shared.setDefaultApplication(at: ownBundleURL, toOpen: contentType)
            logger.info("setDefault uti=\(id, privacy: .public) outcome=success")
        } catch {
            let nsError = error as NSError
            let classified = DefaultHandlerSetFailure.classify(error: error)
            switch classified {
            case .userCancelled:
                logger.info(
                    "setDefault uti=\(id, privacy: .public) outcome=cancelled domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            case .failed(let message):
                logger.error(
                    "setDefault uti=\(id, privacy: .public) outcome=failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) reason=\(message, privacy: .public)"
                )
            }
            throw classified
        }
    }

    func restore(forContentType id: String, to app: HandlerApp) async throws {
        guard let contentType = resolveWritableContentType(for: id) else {
            logger.error(
                "restore uti=\(id, privacy: .public) target=\(app.bundleIdentifier, privacy: .public) outcome=failed reason=unrecognized_uti"
            )
            throw DefaultHandlerSetFailure.failed("系统无法识别该文件类型")
        }

        let resolvedAppURL: URL? = {
            let fm = FileManager.default
            if fm.fileExists(atPath: app.url.path) {
                return app.url
            }
            let trimmedID = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedID.isEmpty,
               let located = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmedID),
               fm.fileExists(atPath: located.path) {
                return located
            }
            return nil
        }()

        guard let targetURL = resolvedAppURL else {
            logger.error(
                "restore uti=\(id, privacy: .public) target=\(app.bundleIdentifier, privacy: .public) outcome=failed reason=app_not_found"
            )
            throw DefaultHandlerSetFailure.failed("找不到原来的程序")
        }

        do {
            try await NSWorkspace.shared.setDefaultApplication(at: targetURL, toOpen: contentType)
            logger.info(
                "restore uti=\(id, privacy: .public) target=\(app.bundleIdentifier, privacy: .public) outcome=success"
            )
        } catch {
            let nsError = error as NSError
            let classified = DefaultHandlerSetFailure.classify(error: error)
            switch classified {
            case .userCancelled:
                logger.info(
                    "restore uti=\(id, privacy: .public) target=\(app.bundleIdentifier, privacy: .public) outcome=cancelled domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public)"
                )
            case .failed(let message):
                logger.error(
                    "restore uti=\(id, privacy: .public) target=\(app.bundleIdentifier, privacy: .public) outcome=failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code, privacy: .public) reason=\(message, privacy: .public)"
                )
            }
            throw classified
        }
    }

    func hasOtherDeclaredHandlers(forContentTypes ids: [String], ownBundleIdentifier: String) async -> [String: Bool] {
        let declaredUTIs = self.declaredImportedUTIs
        let ownURL = self.ownBundleURL.standardizedFileURL
        let trimmedOwnID = ownBundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)

        return await Task.detached(priority: .userInitiated) {
            var result: [String: Bool] = [:]
            let workspace = NSWorkspace.shared

            for id in ids {
                guard let contentType = Self.resolveReadContentType(for: id, declaredUTIs: declaredUTIs) else {
                    continue
                }
                let candidateURLs = workspace.urlsForApplications(toOpen: contentType)
                let hasOther = candidateURLs.contains { url in
                    let candidateBundleID = Bundle(url: url)?.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !trimmedOwnID.isEmpty && !candidateBundleID.isEmpty {
                        return candidateBundleID != trimmedOwnID
                    }
                    return url.standardizedFileURL != ownURL
                }
                result[id] = hasOther
            }
            return result
        }.value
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

    /// Formats a per-UTI restore target breakdown for multi-app restore button tooltips.
    static func restoreBreakdownText(for row: DefaultHandlerModel.Row) -> String {
        var lines: [String] = []
        for uti in row.group.contentTypeIdentifiers {
            guard let app = row.restoreTargets[uti] else { continue }
            let exts = extensions(forUTI: uti, in: row.group)
            let label = exts.isEmpty
                ? uti
                : exts.prefix(3).map { ".\($0)" }.joined(separator: ", ")
            lines.append("\(label) → \(app.displayName)")
        }
        return lines.joined(separator: "\n")
    }
}
