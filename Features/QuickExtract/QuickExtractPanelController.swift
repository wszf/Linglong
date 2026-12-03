import AppKit
import SwiftUI

/// Borderless floating `NSPanel` that can become key (for Escape / button interaction) and be dragged
/// by its background, keeping Quick Extract outside SwiftUI's `Window` scene lifecycle.
final class QuickExtractHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Hosts the compact Quick Extract HUD panel and an independent titled floating password panel
/// so password `SecureField` focus and Escape/Return work reliably without sheet clipping.
@MainActor
final class QuickExtractPanelController {
    private static let hudSize = NSSize(width: 360, height: 110)
    private static let hudWindowTitle = "玲珑 解压"
    private static let hudAccessibilityID = "LinglongQuickExtractPanel"

    private let hudModel: QuickExtractHUDModel
    private let settings: AppSettingsStore
    private let onCancel: () -> Void

    private var hudPanel: QuickExtractHUDPanel?
    private var hudHostingController: NSHostingController<QuickExtractHUDView>?
    private var hasCenteredOnce = false

    private var passwordPanelController: QuickExtractPasswordPanelController?

    init(
        hudModel: QuickExtractHUDModel,
        settings: AppSettingsStore,
        onCancel: @escaping () -> Void
    ) {
        self.hudModel = hudModel
        self.settings = settings
        self.onCancel = onCancel
    }

    var managedWindows: [NSWindow] {
        var list: [NSWindow] = []
        if let hudPanel {
            list.append(hudPanel)
        }
        if let passwordWindow = passwordPanelController?.panel {
            list.append(passwordWindow)
        }
        return list
    }

    var isHUDVisible: Bool {
        hudPanel?.isVisible ?? false
    }

    func showHUD(centerIfNeeded: Bool) {
        let panel = ensureHUDPanel()
        if centerIfNeeded || !hasCenteredOnce {
            positionCentered(panel)
            hasCenteredOnce = true
        }
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    func hideHUD() {
        hidePasswordPrompt()
        hudPanel?.orderOut(nil)
        hasCenteredOnce = false
    }

    func showPasswordPrompt(controller: PasswordPromptController) {
        if passwordPanelController == nil {
            passwordPanelController = QuickExtractPasswordPanelController(passwordPrompt: controller)
        }
        passwordPanelController?.show(relativeTo: hudPanel)
    }

    func hidePasswordPrompt() {
        passwordPanelController?.hide()
    }

    private func ensureHUDPanel() -> QuickExtractHUDPanel {
        if let existing = hudPanel {
            return existing
        }

        let panel = QuickExtractHUDPanel(
            contentRect: NSRect(origin: .zero, size: Self.hudSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        panel.title = Self.hudWindowTitle
        panel.setAccessibilityTitle(Self.hudWindowTitle)
        panel.setAccessibilityIdentifier(Self.hudAccessibilityID)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isMovableByWindowBackground = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let rootView = QuickExtractHUDView(
            model: hudModel,
            settings: settings,
            onCancel: onCancel
        )
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = []
        hosting.view.frame = NSRect(origin: .zero, size: Self.hudSize)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor

        panel.contentViewController = hosting
        panel.setContentSize(Self.hudSize)

        self.hudHostingController = hosting
        self.hudPanel = panel
        return panel
    }

    private func positionCentered(_ panel: NSPanel) {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            panel.center()
            return
        }
        let frame = panel.frame
        let x = visible.midX - frame.width / 2
        // Place slightly above geometric center for classic macOS HUD balance.
        let y = visible.midY - frame.height / 2 + visible.height * 0.06
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}

/// Independent titled floating `NSPanel` presenting `PasswordSheet` for encrypted archives
/// during Quick Extract, ensuring reliable keyboard focus, Return/Escape handling, and full 420pt layout.
@MainActor
private final class QuickExtractPasswordPanelController: NSObject, NSWindowDelegate {
    private static let passwordFootnote = "勾选后仅在验证成功时加密保存至钥匙串，若钥匙串不可用将静默回退。"

    private let passwordPrompt: PasswordPromptController
    private(set) var panel: NSPanel?
    private var hostingController: NSHostingController<PasswordSheet>?

    init(passwordPrompt: PasswordPromptController) {
        self.passwordPrompt = passwordPrompt
        super.init()
    }

    func show(relativeTo anchorPanel: NSPanel?) {
        let panel = ensurePanel()
        refitPanel(panel)
        position(panel, relativeTo: anchorPanel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)

        // SwiftUI's @Observable invalidation may flush on the next runloop turn; refit once settled.
        DispatchQueue.main.async { [weak self, weak panel, weak anchorPanel] in
            guard let self, let panel, panel.isVisible else { return }
            self.refitPanel(panel)
            self.position(panel, relativeTo: anchorPanel)
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let sheet = PasswordSheet(
            controller: passwordPrompt,
            footnote: Self.passwordFootnote
        )
        let hosting = NSHostingController(rootView: sheet)
        hosting.sizingOptions = []

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 260),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        panel.title = "输入压缩包密码"
        panel.setAccessibilityIdentifier("LinglongQuickExtractPasswordPanel")
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.backgroundColor = LinglongNSColors.windowBackground
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentViewController = hosting
        panel.delegate = self

        self.hostingController = hosting
        self.panel = panel
        return panel
    }

    private func refitPanel(_ panel: NSPanel) {
        guard let hosting = hostingController else { return }
        hosting.view.layoutSubtreeIfNeeded()
        let fitting = hosting.view.fittingSize
        if fitting.width > 0, fitting.height > 0 {
            panel.setContentSize(NSSize(width: max(420, fitting.width), height: max(220, fitting.height)))
        }
    }

    private func position(_ panel: NSPanel, relativeTo anchorPanel: NSPanel?) {
        let panelSize = panel.frame.size
        if let anchor = anchorPanel, anchor.isVisible {
            let anchorFrame = anchor.frame
            var origin = NSPoint(
                x: anchorFrame.midX - panelSize.width / 2,
                y: anchorFrame.midY - panelSize.height / 2
            )
            if let visible = (anchor.screen ?? NSScreen.main)?.visibleFrame {
                origin.x = min(max(origin.x, visible.minX + 12), visible.maxX - panelSize.width - 12)
                origin.y = min(max(origin.y, visible.minY + 12), visible.maxY - panelSize.height - 12)
            }
            panel.setFrameOrigin(NSPoint(x: round(origin.x), y: round(origin.y)))
        } else {
            panel.center()
        }
    }

    func windowWillClose(_ notification: Notification) {
        if passwordPrompt.isPresenting {
            passwordPrompt.cancel()
        }
    }
}
