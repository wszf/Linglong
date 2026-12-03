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
    private var hostingController: NSHostingController<UpdateView>?
    private var hasPositionedOnce = false

    var liveWindow: NSWindow? { window }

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
        // Automatic preferred-content-size tracking loops with the release-notes ScrollView,
        // so the window is sized explicitly from the SwiftUI fitting size instead.
        hostingController.sizingOptions = []
        self.hostingController = hostingController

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
        panel.setContentSize(hostingController.view.fittingSize)
        self.window = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// Resizes the window to fit the current phase, keeping its top edge in place.
    func refit() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, let hosting = self.hostingController else { return }
            hosting.view.layoutSubtreeIfNeeded()
            let size = hosting.view.fittingSize
            guard size.width > 0, size.height > 0 else { return }
            let current = window.contentRect(forFrameRect: window.frame)
            guard abs(current.height - size.height) > 0.5 || abs(current.width - size.width) > 0.5 else { return }
            var frame = window.frameRect(forContentRect: NSRect(origin: current.origin, size: size))
            frame.origin.y = window.frame.maxY - frame.height
            window.setFrame(frame, display: true, animate: window.isVisible)
        }
    }

    #if DEBUG
    /// Debug-only: renders the window content to a PNG (used for UI screenshots).
    func writeSnapshot(to url: URL) {
        guard let view = window?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
    #endif

    func close() {
        window?.close()
    }
}
