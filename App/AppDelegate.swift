import AppKit
import Domain
import EngineHost
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: "com.wszf.MacArchiver", category: "open")

    private let urlQueue = ExternalURLQueue()
    private var onReopenWithoutVisibleWindows: (() -> Void)?

    func configure(
        onOpenURLs: @escaping ([URL]) -> Void,
        onReopenWithoutVisibleWindows: @escaping () -> Void
    ) {
        self.onReopenWithoutVisibleWindows = onReopenWithoutVisibleWindows
        let pending = urlQueue.installHandler(onOpenURLs)
        if !pending.isEmpty {
            DispatchQueue.main.async {
                onOpenURLs(pending)
            }
        }
    }

    /// Single external open entry point per PLAN.md §3.1 and PLAN_REVIEW_ROUND2.md §4.
    /// Handles both cold-start and warm-start Finder/Dock open requests.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        Self.logger.info("application(_:open:) received \(urls.count, privacy: .public) URL(s): \(names, privacy: .public)")
        urlQueue.enqueue(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            Self.logger.info("applicationShouldHandleReopen with no visible windows -> opening empty archive window")
            onReopenWithoutVisibleWindows?()
            return false
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.terminateAllAndWait()
    }
}
