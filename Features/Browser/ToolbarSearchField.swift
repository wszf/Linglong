import SwiftUI
import AppKit

/// Native macOS toolbar search field wrapping `NSSearchField` directly (single-layer standard bezel,
/// native clear button, native focus ring) while preserving SwiftUI query binding, ⌘F focus,
/// Esc clear+blur, and `isActive` synchronization for Quick Look Spacebar gating.
struct ToolbarSearchField: NSViewRepresentable {
    @Binding var text: String
    @Binding var isActive: Bool
    var placeholder: String = "搜索文件名…"
    var isDisabled: Bool = false
    var focusRequestID: Int = 0
    var width: CGFloat = 200
    var onClear: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = FocusTrackingSearchField(frame: .zero)
        searchField.placeholderString = placeholder
        searchField.bezelStyle = .roundedBezel
        searchField.isBezeled = true
        searchField.controlSize = .regular
        searchField.focusRingType = .default
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.maximumNumberOfLines = 1
        if let cell = searchField.cell as? NSSearchFieldCell {
            cell.usesSingleLineMode = true
            cell.wraps = false
            cell.isScrollable = true
        }
        searchField.stringValue = text
        searchField.isEnabled = !isDisabled
        searchField.delegate = context.coordinator
        searchField.target = context.coordinator
        searchField.action = #selector(Coordinator.searchFieldAction(_:))
        searchField.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.setActive(focused)
        }
        return searchField
    }

    func updateNSView(_ nsView: NSSearchField, context: Context) {
        context.coordinator.parent = self

        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }

        let shouldBeEnabled = !isDisabled
        if nsView.isEnabled != shouldBeEnabled {
            nsView.isEnabled = shouldBeEnabled
        }

        if isDisabled {
            let isEditingThisField = nsView.window?.firstResponder === nsView.currentEditor()
                || nsView.window?.firstResponder === nsView
            if isEditingThisField || isActive {
                Task { @MainActor in
                    if let window = nsView.window,
                       window.firstResponder === nsView.currentEditor() || window.firstResponder === nsView {
                        window.makeFirstResponder(nil)
                    }
                    context.coordinator.setActive(false)
                }
            }
        }

        if nsView.stringValue != text {
            nsView.stringValue = text
        }

        if context.coordinator.lastFocusRequestID != focusRequestID {
            context.coordinator.lastFocusRequestID = focusRequestID
            if !isDisabled {
                Task { @MainActor in
                    guard let window = nsView.window, window.isKeyWindow else { return }
                    if window.makeFirstResponder(nsView) {
                        nsView.currentEditor()?.selectAll(nil)
                        context.coordinator.setActive(true)
                    }
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        let intrinsic = nsView.intrinsicContentSize
        let height = intrinsic.height > 0 ? intrinsic.height : 24
        return CGSize(width: width, height: height)
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: ToolbarSearchField
        var lastFocusRequestID: Int

        init(parent: ToolbarSearchField) {
            self.parent = parent
            self.lastFocusRequestID = parent.focusRequestID
        }

        func setActive(_ active: Bool) {
            if parent.isActive != active {
                parent.isActive = active
            }
        }

        private func syncText(_ value: String) {
            if parent.text != value {
                parent.text = value
            }
        }

        @objc func searchFieldAction(_ sender: NSSearchField) {
            syncText(sender.stringValue)
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            setActive(true)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let searchField = obj.object as? NSSearchField else { return }
            syncText(searchField.stringValue)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            setActive(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                if let searchField = control as? NSSearchField {
                    searchField.stringValue = ""
                }
                parent.onClear()
                setActive(false)
                control.window?.makeFirstResponder(nil)
                return true
            }
            return false
        }
    }
}

private final class FocusTrackingSearchField: NSSearchField {
    var onFocusChange: ((Bool) -> Void)?

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocusChange?(true)
        }
        return accepted
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }
}
