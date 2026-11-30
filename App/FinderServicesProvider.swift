import AppKit
import Foundation
import OSLog

/// macOS Finder Services provider registered on `NSApp.servicesProvider` (D6).
/// Receives file URLs via pasteboard (separate from `application(_:open:)`) and dispatches to `BatchExtractCoordinator`.
@MainActor
final class FinderServicesProvider: NSObject {
    enum ServiceKind: Sendable {
        case extractToCurrentFolder
        case extractToDesktop
        case extractToChosenFolder
    }

    struct PendingInvocation {
        let kind: ServiceKind
        let urls: [URL]
    }

    private static let logger = Logger(subsystem: "com.wszf.MacArchiver", category: "services")

    private var handler: ((ServiceKind, [URL]) -> Void)?
    private var pendingInvocations: [PendingInvocation] = []

    func installHandler(_ handler: @escaping (ServiceKind, [URL]) -> Void) {
        self.handler = handler
        if !pendingInvocations.isEmpty {
            let queued = pendingInvocations
            pendingInvocations.removeAll()
            DispatchQueue.main.async {
                for item in queued {
                    handler(item.kind, item.urls)
                }
            }
        }
    }

    @objc func extractToCurrentFolder(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        handleService(kind: .extractToCurrentFolder, pboard: pboard, error: error)
    }

    @objc func extractToDesktop(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        handleService(kind: .extractToDesktop, pboard: pboard, error: error)
    }

    @objc func extractToChosenFolder(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        handleService(kind: .extractToChosenFolder, pboard: pboard, error: error)
    }

    private func handleService(
        kind: ServiceKind,
        pboard: NSPasteboard,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        let urls = extractFileURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "未检测到有效的压缩包文件。" as NSString
            return
        }

        Self.logger.info("Finder service received \(urls.count, privacy: .public) archive URL(s)")

        if let handler {
            handler(kind, urls)
        } else {
            pendingInvocations.append(PendingInvocation(kind: kind, urls: urls))
        }
    }

    private func extractFileURLs(from pboard: NSPasteboard) -> [URL] {
        var result: [URL] = []

        if let objects = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            result.append(contentsOf: objects.filter(\.isFileURL))
        }

        if result.isEmpty,
           let paths = pboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            result.append(contentsOf: paths.map { URL(fileURLWithPath: $0) })
        }

        return result.map(\.standardizedFileURL)
    }
}
