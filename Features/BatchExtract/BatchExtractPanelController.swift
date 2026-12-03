import Foundation
import AppKit
import SwiftUI
import Observation
import Domain
import ArchiveKit

@MainActor
@Observable
final class BatchExtractPanelViewModel {
    var isRunning = false
    var currentIndex = 0
    var totalCount = 0
    var currentArchiveName = ""
    var fractionCompleted: Double? = 0
    var statusText = "准备批量解压…"
    var summary: BatchExtractSummary?

    let passwordPrompt = PasswordPromptController()
    private var activeTask: Task<Void, Never>?

    func start(
        engine: SevenZipEngine,
        urls: [URL],
        options: BatchExtractOptions,
        revealWhenDone: Bool,
        passwordStore: (any PasswordStore)? = nil
    ) {
        activeTask?.cancel()
        isRunning = true
        summary = nil
        currentIndex = 0
        totalCount = BatchExtractCoordinator.deduplicateArchiveURLs(urls).count
        currentArchiveName = urls.first?.lastPathComponent ?? ""
        fractionCompleted = 0
        statusText = "正在准备批量解压…"

        let coordinator = BatchExtractCoordinator(engine: engine, passwordStore: passwordStore)
        activeTask = Task { [weak self] in
            guard let self else { return }
            let result = await coordinator.runBatch(
                urls: urls,
                options: options,
                passwordProvider: { [weak self] ctx in
                    guard let self else { return nil }
                    return await self.passwordPrompt.requestPassword(context: ctx)
                },
                shouldRememberLastPassword: { [weak self] in
                    await MainActor.run {
                        self?.passwordPrompt.consumeRememberChoice() ?? false
                    }
                },
                onProgress: { [weak self] update in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.currentIndex = update.currentIndex
                        self.totalCount = update.totalCount
                        self.currentArchiveName = update.currentArchiveName
                        self.fractionCompleted = update.itemProgress.fractionCompleted
                        self.statusText = update.itemProgress.statusText ?? update.itemProgress.currentPath ?? "正在解压…"
                    }
                }
            )

            self.isRunning = false
            self.summary = result
            self.fractionCompleted = 1.0
            self.statusText = result.wasCancelled ? "批量解压已取消" : "批量解压完成"

            if revealWhenDone && !result.allExtractedRootURLs.isEmpty && result.failedCount == 0 && !result.wasCancelled {
                NSWorkspace.shared.activateFileViewerSelecting(result.allExtractedRootURLs)
            }
        }
    }

    func cancel() {
        passwordPrompt.cancel()
        activeTask?.cancel()
        activeTask = nil
    }
}

private struct BatchExtractPanelView: View {
    @Bindable var viewModel: BatchExtractPanelViewModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.isRunning {
                HStack {
                    Text("批量解压（\(max(1, viewModel.currentIndex)) / \(max(1, viewModel.totalCount))）")
                        .font(.headline)
                    Spacer()
                }

                Text(viewModel.currentArchiveName)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let frac = viewModel.fractionCompleted {
                    ProgressView(value: min(max(frac, 0), 1))
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                Text(viewModel.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack {
                    Spacer()
                    Button("取消", role: .cancel) {
                        viewModel.cancel()
                    }
                }
            } else if let summary = viewModel.summary {
                HStack(spacing: 8) {
                    Image(systemName: summary.failedCount == 0 && !summary.wasCancelled ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(summary.failedCount == 0 && !summary.wasCancelled ? .green : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.wasCancelled ? "批量解压已中止" : "批量解压汇总")
                            .font(.headline)
                        Text("成功 \(summary.succeededCount) 项，失败 \(summary.failedCount) 项")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if !summary.notices.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(summary.notices, id: \.self) { notice in
                            Label(notice, systemImage: "info.circle")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }

                let failedItems = summary.outcomes.filter { !$0.succeeded }
                if !failedItems.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(failedItems, id: \.archiveURL) { item in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.archiveURL.lastPathComponent)
                                        .font(.caption.weight(.medium))
                                    Text(item.errorMessage ?? "未知错误")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                }

                HStack {
                    if !summary.allExtractedRootURLs.isEmpty {
                        Button("在 Finder 中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting(summary.allExtractedRootURLs)
                        }
                    }
                    Spacer()
                    Button("关闭") {
                        onClose()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        .sheet(isPresented: Binding(
            get: { viewModel.passwordPrompt.isPresenting },
            set: { if !$0 { viewModel.passwordPrompt.cancel() } }
        )) {
            PasswordSheet(controller: viewModel.passwordPrompt)
        }
    }
}

/// AppKit `NSPanel` controller for Finder Services batch extraction (D6).
/// Intentionally NOT a SwiftUI `Window` scene so external open routing remains exclusively owned by `AppDelegate`.
@MainActor
final class BatchExtractPanelController: NSWindowController, NSWindowDelegate {
    static let shared = BatchExtractPanelController()

    private let viewModel = BatchExtractPanelViewModel()

    var liveWindow: NSWindow? { window }
    var isRunning: Bool { viewModel.isRunning }

    private init() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 180),
            styleMask: [.titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "玲珑 批量解压"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        super.init(window: panel)
        panel.delegate = self

        let hosting = NSHostingController(
            rootView: BatchExtractPanelView(
                viewModel: viewModel,
                onClose: { [weak self] in
                    self?.window?.close()
                }
            )
        )
        panel.contentViewController = hosting
        panel.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func runBatch(
        engine: SevenZipEngine,
        urls: [URL],
        options: BatchExtractOptions,
        revealWhenDone: Bool,
        passwordStore: (any PasswordStore)? = nil
    ) {
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        viewModel.start(
            engine: engine,
            urls: urls,
            options: options,
            revealWhenDone: revealWhenDone,
            passwordStore: passwordStore
        )
    }

    func windowWillClose(_ notification: Notification) {
        if viewModel.isRunning {
            viewModel.cancel()
        }
    }
}
