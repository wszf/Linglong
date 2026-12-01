import SwiftUI
import AppKit
import OSLog

/// Presents the Software Update window via AppKit so it is never a SwiftUI `Window` scene
/// that could intercept external file-open events or be auto-restored across launches.
@MainActor
final class UpdateWindowController {
    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "update")

    private let controller: UpdateController
    private var window: NSWindow?
    private var hasPositionedOnce = false

    init(controller: UpdateController) {
        self.controller = controller
    }

    func show() {
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        Self.logger.info("Creating Software Update window")
        let hostingController = NSHostingController(rootView: UpdateView(controller: controller))
        hostingController.sizingOptions = [.preferredContentSize]

        let panel = NSWindow(contentViewController: hostingController)
        panel.title = "软件更新"
        panel.styleMask = [.titled, .closable]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.backgroundColor = LinglongNSColors.windowBackground
        if !hasPositionedOnce {
            panel.center()
            hasPositionedOnce = true
        }
        self.window = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }
}
