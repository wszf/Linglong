import AppKit
import EngineHost

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var onOpenURLs: (([URL]) -> Void)?
    private var pendingURLs: [URL] = []

    /// Single external open entry point per PLAN.md §3.1 and PLAN_REVIEW_ROUND2.md §4.
    /// Handles both cold-start and warm-start Finder/Dock open requests.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let onOpenURLs {
            onOpenURLs(urls)
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    func flushPendingURLs() -> [URL] {
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.terminateAllAndWait()
    }
}
