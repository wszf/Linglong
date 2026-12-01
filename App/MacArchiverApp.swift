import SwiftUI
import AppKit

extension Notification.Name {
    static let macArchiverFocusSearchField = Notification.Name("com.wszf.Linglong.focusSearchField")
    static let macArchiverToggleQuickLook = Notification.Name("com.wszf.Linglong.toggleQuickLook")
}

@main
struct MacArchiverApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let openArchiveWindow: @MainActor (UUID) -> Void = { [openWindow] id in
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "archive", value: id)
        }
        let _ = {
            appState.configureOpenWindow(openArchiveWindow)
            appDelegate.configure(
                onOpenURLs: { [appState] urls in
                    appState.handleExternalOpen(urls: urls)
                },
                onReopenWithoutVisibleWindows: { [appState] in
                    appState.openNewEmptyWindow()
                },
                onFinderService: { [appState] kind, urls in
                    appState.handleFinderService(kind: kind, urls: urls)
                }
            )
            // Defer starting update checks/preview to next main runloop turn so NSApp is initialized.
            DispatchQueue.main.async { [appState] in
                appState.startAutomaticUpdateChecksIfNeeded()
            }
        }()

        WindowGroup("玲珑", id: "archive", for: UUID.self) { $sessionID in
            ArchiveWindowHost(
                appState: appState,
                sessionID: sessionID
            )
        } defaultValue: {
            UUID()
        }
        .defaultSize(width: 1000, height: 640)
        // External URL opening goes exclusively through AppDelegate.application(_:open:).
        // The About window is presented via AboutWindowController (not a SwiftUI Window scene) so external
        // file-open events can never be misrouted to About or restore About on launch.
        .handlesExternalEvents(matching: [])
        .commands {
            CommandGroup(replacing: .appInfo) {
                AboutMenuButton()
                Button("检查更新…") {
                    appState.updateController.checkForUpdates(userInitiated: true)
                }
            }
            CommandGroup(replacing: .newItem) {
                FileMenuCommands(appState: appState)
            }
            CommandGroup(after: .textEditing) {
                Button("查找…") {
                    NotificationCenter.default.post(name: .macArchiverFocusSearchField, object: nil)
                }
                .keyboardShortcut("f", modifiers: .command)

                Button("快速查看") {
                    NotificationCenter.default.post(name: .macArchiverToggleQuickLook, object: nil)
                }
                .keyboardShortcut("y", modifiers: .command)
            }
        }

        Settings {
            SettingsView(
                settings: appState.settings,
                passwordStore: appState.passwordStore,
                updateController: appState.updateController
            )
        }
    }
}

private struct ArchiveWindowHost: View {
    let appState: AppState
    let sessionID: UUID
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MainWindowView(appState: appState, sessionID: sessionID)
            .onAppear {
                appState.configureOpenWindow { id in
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "archive", value: id)
                }
            }
    }
}

private struct AboutMenuButton: View {
    var body: some View {
        Button("关于玲珑") {
            AboutWindowController.shared.show()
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
            openWindow(id: "archive", value: UUID())
        }
        .keyboardShortcut("n", modifiers: .command)
    }
}
