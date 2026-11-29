import SwiftUI

@main
struct MacArchiverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("MacArchiver", id: "archive", for: UUID.self) { $sessionID in
            ArchiveWindowHost(
                appState: appState,
                appDelegate: appDelegate,
                sessionID: sessionID
            )
        } defaultValue: {
            appState.createEmptySessionID()
        }
        // External URL opening goes exclusively through AppDelegate.application(_:open:) per PLAN.md §3.1.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
            }
            CommandGroup(replacing: .newItem) {
                FileMenuCommands(appState: appState)
            }
        }

        Window("关于 MacArchiver", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
    }
}

private struct ArchiveWindowHost: View {
    let appState: AppState
    let appDelegate: AppDelegate
    let sessionID: UUID
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWindowView(appState: appState, sessionID: sessionID)
            .onAppear {
                appState.openWindowAction = { id in
                    openWindow(id: "archive", value: id)
                }
                appDelegate.onOpenURLs = { urls in
                    appState.handleExternalOpen(urls: urls)
                }
                let pending = appDelegate.flushPendingURLs()
                if !pending.isEmpty {
                    appState.handleExternalOpen(urls: pending)
                }
            }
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

private struct FileMenuCommands: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("打开压缩包…") {
            let urls = ArchiveOpenPanel.selectArchives()
            for url in urls {
                appState.openArchive(url: url, openWindow: { id in
                    openWindow(id: "archive", value: id)
                })
            }
        }
        .keyboardShortcut("o", modifiers: .command)

        Button("新建空窗口") {
            let id = appState.createEmptySessionID()
            openWindow(id: "archive", value: id)
        }
        .keyboardShortcut("n", modifiers: .command)
    }
}
