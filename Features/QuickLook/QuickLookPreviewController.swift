import Foundation
import AppKit
import Quartz
import ArchiveKit

/// Bridges `QLPreviewPanelDataSource` & `QLPreviewPanelDelegate` for a browser window's table responder (D11).
@MainActor
final class QuickLookPanelBridge: NSObject, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private final class PreviewBox: NSObject, QLPreviewItem {
        let previewItemURL: URL?
        let previewItemTitle: String?

        init(url: URL, title: String) {
            self.previewItemURL = url
            self.previewItemTitle = title
        }
    }

    private var currentItem: QuickLookPreviewItem?
    private var previewBox: PreviewBox?

    var isPanelVisible: Bool {
        QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible
    }

    func show(item: QuickLookPreviewItem) {
        cleanupCurrentItem()
        self.currentItem = item
        self.previewBox = PreviewBox(url: item.fileURL, title: item.fileURL.lastPathComponent)

        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
            panel.reloadData()
        }
    }

    func closePanelAndCleanup() {
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        cleanupCurrentItem()
    }

    func cleanupCurrentItem() {
        previewBox = nil
        if let old = currentItem {
            currentItem = nil
            old.cleanup()
        }
    }

    // MARK: - QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewBox == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        previewBox
    }

    // MARK: - QLPreviewPanelDelegate

    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        // Spacebar while QLPreviewPanel is key closes the preview cleanly
        if event.type == .keyDown && event.keyCode == 49 {
            closePanelAndCleanup()
            return true
        }
        return false
    }
}
