import SwiftUI
import AppKit

struct MainWindowView: View {
    let appState: AppState
    let sessionID: UUID

    var body: some View {
        let session = appState.session(for: sessionID)
        ArchiveBrowserView(appState: appState, session: session)
            .background(WindowAccessor { window in
                appState.registerWindow(window, for: sessionID)
            })
    }
}

/// Synchronously reports the hosting `NSWindow` inside `viewDidMoveToWindow()` before the first frame
/// renders so cold-start quick extract can suppress auto-created blank windows without flashing.
private struct WindowAccessor: NSViewRepresentable {
    let onWindowAvailable: (NSWindow) -> Void

    final class WindowObserverView: NSView {
        var onWindowAvailable: ((NSWindow) -> Void)?
        private weak var lastReportedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportWindowIfNeeded()
        }

        func reportWindowIfNeeded() {
            guard let window, window !== lastReportedWindow else { return }
            lastReportedWindow = window
            onWindowAvailable?(window)
        }
    }

    func makeNSView(context: Context) -> WindowObserverView {
        let view = WindowObserverView()
        view.onWindowAvailable = onWindowAvailable
        return view
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {
        nsView.onWindowAvailable = onWindowAvailable
        nsView.reportWindowIfNeeded()
    }
}
