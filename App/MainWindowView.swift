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

private struct WindowAccessor: NSViewRepresentable {
    let onWindowAvailable: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window {
                onWindowAvailable(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let window = nsView?.window {
                onWindowAvailable(window)
            }
        }
    }
}
