import AppKit
import Domain
import EngineHost
import ArchiveKit
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "open")
    private static let openDocumentsEventID: AEEventID = 0x6F646F63 // 'odoc' (kAEOpenDocuments)
    private static let openApplicationEventID: AEEventID = 0x6F617070 // 'oapp' (kAEOpenApplication)
    private static let unknownEventGraceWindow: TimeInterval = 0.30

    private let urlQueue = ExternalURLQueue()
    let servicesProvider = FinderServicesProvider()

    private var onReopen: ((Bool) -> Bool)?
    private var launchOptionKeyHeld = false
    private var didFinishLaunching = false
    private var launchFinishedAt: Date?
    /// `nil` = undecided, `true` = launched via open-document AppleEvent, `false` = locked out as normal launch.
    private var launchedByOpenEvent: Bool?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = servicesProvider
        launchOptionKeyHeld = NSEvent.modifierFlags.contains(.option)
        recordCurrentLaunchAppleEventIfUndecided()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        launchFinishedAt = Date()
        if NSApp.servicesProvider == nil {
            NSApp.servicesProvider = servicesProvider
        }
        recordCurrentLaunchAppleEventIfUndecided()
        // Clear launch-time Option state so subsequent warm-start events read their own modifier state.
        launchOptionKeyHeld = false
    }

    func configure(
        onOpenBatch: @escaping (ExternalOpenBatch, Bool) -> Void,
        onReopen: @escaping (Bool) -> Bool,
        onFinderService: ((FinderServicesProvider.ServiceKind, [URL]) -> Void)? = nil,
        onPrepareColdBatches: (([ExternalOpenBatch], Bool) -> Void)? = nil
    ) {
        self.onReopen = onReopen
        if let onFinderService {
            servicesProvider.installHandler(onFinderService)
        }

        let pending = urlQueue.installBatchHandler { [weak self] batch in
            let isCold = self?.isWithinColdOpenLaunchWindow ?? false
            onOpenBatch(batch, isCold)
        }

        if !pending.isEmpty {
            let launchedByOpen = (launchedByOpenEvent == true)
            onPrepareColdBatches?(pending, launchedByOpen)
            DispatchQueue.main.async {
                for batch in pending {
                    onOpenBatch(batch, launchedByOpen)
                }
            }
        }
    }

    /// Single external open entry point.
    /// Captures the Option modifier synchronously on arrival so cold-start delays never drop it.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }

        var optionKeyHeld = NSEvent.modifierFlags.contains(.option)
        if !didFinishLaunching {
            optionKeyHeld = optionKeyHeld || launchOptionKeyHeld
            launchOptionKeyHeld = false
            if launchedByOpenEvent == nil {
                launchedByOpenEvent = true
            }
        } else if launchedByOpenEvent == nil {
            if let finishedAt = launchFinishedAt,
               Date().timeIntervalSince(finishedAt) <= Self.unknownEventGraceWindow {
                launchedByOpenEvent = true
            } else {
                launchedByOpenEvent = false
            }
        }

        let names = urls.map(\.lastPathComponent).joined(separator: ", ")
        Self.logger.info(
            "application(_:open:) received \(urls.count, privacy: .public) URL(s) (option=\(optionKeyHeld, privacy: .public)): \(names, privacy: .public)"
        )
        urlQueue.enqueue(urls, optionKeyHeld: optionKeyHeld)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let onReopen {
            return onReopen(flag)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ProcessRegistry.shared.terminateAllAndWait()
        ActiveExtractWorkDirRegistry.shared.cleanupAll()
        NestedArchiveTempRegistry.shared.cleanupAll()
        QuickLookTempRegistry.shared.cleanupAll()
    }

    private var isWithinColdOpenLaunchWindow: Bool {
        guard launchedByOpenEvent == true else { return false }
        if !didFinishLaunching {
            return true
        }
        if let launchFinishedAt,
           Date().timeIntervalSince(launchFinishedAt) <= Self.unknownEventGraceWindow {
            return true
        }
        return false
    }

    private func recordCurrentLaunchAppleEventIfUndecided() {
        guard launchedByOpenEvent == nil,
              let eventID = NSAppleEventManager.shared().currentAppleEvent?.eventID else {
            return
        }
        if eventID == Self.openDocumentsEventID {
            launchedByOpenEvent = true
        } else if eventID == Self.openApplicationEventID {
            launchedByOpenEvent = false
        }
    }
}
