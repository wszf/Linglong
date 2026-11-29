import SwiftUI

@main
struct MacArchiverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("MacArchiver", id: "main") {
            MainWindowView(appState: appState)
                .onAppear {
                    appDelegate.onOpenURLs = { urls in
                        appState.handleExternalOpen(urls: urls)
                    }
                    let pending = appDelegate.flushPendingURLs()
                    if !pending.isEmpty {
                        appState.handleExternalOpen(urls: pending)
                    }
                }
        }
        // External URL opening goes exclusively through AppDelegate.application(_:open:) per PLAN.md §3.1.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
            }
        }

        Window("关于 MacArchiver", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
    }
}

private struct AboutMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("关于 MacArchiver") {
            openWindow(id: "about")
        }
    }
}
