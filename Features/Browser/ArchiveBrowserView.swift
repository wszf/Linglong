import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain
import ArchiveKit

struct ArchiveBrowserView: View {
    let appState: AppState
    @Bindable var session: ArchiveSession
    @Environment(\.openWindow) private var openWindow
    @State private var isDropTargeted = false
    @State private var isShowingCreateSheet = false
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let listing = session.listing {
                if listing.requiresPasswordToList {
                    encryptedHeaderPlaceholder(url: listing.archiveURL)
                } else {
                    breadcrumbBar(listing: listing)
                    if listing.supportsFilenameEncodingSelection && listing.usedFallbackEncoding && !session.hasUserConfirmedEncoding {
                        encodingFallbackBanner(listing: listing)
                    }
                    Divider()
                    HSplitView {
                        DirectoryOutlineView(
                            rootTitle: listing.archiveURL.lastPathComponent,
                            rootNodes: session.displayedRootNodes,
                            selectedDirectoryPath: $session.currentDirectoryPath
                        )
                        .frame(minWidth: 180, idealWidth: 220, maxWidth: 340)

                        EntryTableView(
                            entries: session.displayedEntries,
                            selectedPaths: $session.selectedEntryPaths,
                            sortKey: $session.sortKey,
                            sortAscending: $session.sortAscending,
                            session: session,
                            showRelativePathHint: session.isSearching,
                            onActivateEntry: { entry in
                                if entry.isDirectory {
                                    session.activate(entry: entry)
                                } else if NestedArchiveManager.isOpenableNestedArchive(entry: entry) {
                                    appState.openNestedArchive(
                                        from: session,
                                        entry: entry,
                                        openWindow: { id in
                                            openWindow(id: "archive", value: id)
                                        }
                                    )
                                }
                            },
                            onNavigateUp: {
                                session.navigateUp()
                            },
                            onClearSearch: {
                                session.clearSearch()
                            },
                            onToggleQuickLook: {
                                session.toggleQuickLook()
                            }
                        )
                        .frame(minWidth: 420)
                    }
                    Divider()
                    statusBar(listing: listing)
                }
            } else if session.isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text("正在读取压缩包…")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage = session.errorMessage {
                VStack(spacing: 14) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 40))
                        .foregroundStyle(.orange)
                    Text("无法打开压缩包")
                        .font(.title3.bold())
                    Text(errorMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    HStack(spacing: 12) {
                        Button("重新加载") {
                            session.reload()
                        }
                        Button("打开其他压缩包…") {
                            openPanelAndLoad()
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyStateView
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 4]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .overlay {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 36))
                                .foregroundStyle(Color.accentColor)
                            Text("松开以打开压缩包")
                                .font(.headline)
                        }
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .navigationTitle(session.windowTitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    openPanelAndLoad()
                } label: {
                    Label("打开", systemImage: "folder")
                }
                .help("打开压缩包 (⌘O)")

                Button {
                    session.extractVM.presentOptions(
                        selectedOnly: false,
                        archiveURL: session.archiveURL,
                        originDirectoryURL: session.originDirectoryURL,
                        settings: session.settings
                    )
                } label: {
                    Label("解压全部", systemImage: "arrow.down.doc")
                }
                .disabled(!canExtract)
                .help("将全部文件解压到指定目录")

                Button {
                    session.extractVM.presentOptions(
                        selectedOnly: true,
                        archiveURL: session.archiveURL,
                        originDirectoryURL: session.originDirectoryURL,
                        settings: session.settings
                    )
                } label: {
                    Label("解压选中", systemImage: "doc.on.doc")
                }
                .disabled(!canExtract || session.selectedEntryPaths.isEmpty)
                .help("仅解压选中的文件或目录")

                if let nestedEntry = session.selectedSingleNestedArchiveEntry {
                    Button {
                        appState.openNestedArchive(
                            from: session,
                            entry: nestedEntry,
                            openWindow: { id in
                                openWindow(id: "archive", value: id)
                            }
                        )
                    } label: {
                        Label("打开嵌套压缩包", systemImage: "shippingbox")
                    }
                    .disabled(session.isOpeningNestedArchive)
                    .help("在新窗口中浏览选中的嵌套压缩包")
                }

                Button {
                    session.toggleQuickLook()
                } label: {
                    Label("快速查看", systemImage: "eye")
                }
                .disabled(session.selectedSinglePreviewableEntry == nil || session.isPreparingQuickLook)
                .help("快速查看选中的文件 (空格 / ⌘Y)")

                Button {
                    if let engine = session.engine, let archiveURL = session.archiveURL {
                        session.testVM.startTest(
                            engine: engine,
                            archiveURL: archiveURL,
                            listing: session.listing,
                            cachedPassword: session.resolvedInitialPassword(),
                            passwordProvider: { ctx in
                                await session.passwordPrompt.requestPassword(context: ctx)
                            },
                            onPasswordUpdated: { newPassword in
                                session.cachedPassword = newPassword
                                session.persistPasswordIfRequested(newPassword, for: archiveURL)
                            }
                        )
                    }
                } label: {
                    Label("测试", systemImage: "checkmark.shield")
                }
                .disabled(session.archiveURL == nil || session.engine == nil || session.isLoading || session.testVM.isTesting)
                .help("测试压缩包完整性")

                Button {
                    isShowingCreateSheet = true
                } label: {
                    Label("新建", systemImage: "plus.rectangle.on.folder")
                }
                .disabled(session.engine == nil)
                .help("创建新的 ZIP 或 7z 压缩包")

                Button {
                    session.reload()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(session.archiveURL == nil || session.isLoading)
                .help("重新读取当前压缩包")

                Menu {
                    ForEach(FilenameEncoding.allCases) { enc in
                        Button {
                            session.selectFilenameEncoding(enc)
                        } label: {
                            HStack {
                                Text(enc.displayName)
                                if session.listing?.selectedEncoding == enc {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(session.encodingMenuLabel, systemImage: "character.book.closed")
                }
                .disabled(!(session.listing?.supportsFilenameEncodingSelection ?? false) || session.isLoading)
                .help("切换 ZIP 文件名编码（7z / RAR 等自带 Unicode 格式无需切换）")
            }

            ToolbarItem(placement: .automatic) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    TextField("搜索文件名…", text: $session.searchQuery)
                        .textFieldStyle(.plain)
                        .frame(width: 150)
                        .focused($isSearchFieldFocused)
                        .onExitCommand {
                            session.clearSearch()
                            isSearchFieldFocused = false
                        }
                        .disabled(session.listing == nil || session.listing?.requiresPasswordToList == true)
                    if session.isSearching {
                        Button {
                            session.clearSearch()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                                .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .help("清空搜索 (Esc)")
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
            }
        }
        .onChange(of: isSearchFieldFocused) { _, focused in
            session.isSearchFieldActive = focused
        }
        .onReceive(NotificationCenter.default.publisher(for: .macArchiverFocusSearchField)) { _ in
            guard session.listing != nil, session.listing?.requiresPasswordToList == false else { return }
            if NSApp.keyWindow?.title == session.windowTitle {
                isSearchFieldFocused = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macArchiverToggleQuickLook)) { _ in
            guard session.listing != nil, session.listing?.requiresPasswordToList == false else { return }
            if NSApp.keyWindow?.title == session.windowTitle {
                session.toggleQuickLook()
            }
        }
        .sheet(isPresented: $isShowingCreateSheet) {
            if let engine = session.engine {
                CreateArchiveSheet(
                    engine: engine,
                    onDismiss: {
                        isShowingCreateSheet = false
                    },
                    onCreated: { createdURL, shouldOpen in
                        isShowingCreateSheet = false
                        if shouldOpen {
                            appState.openArchive(url: createdURL, preferredSessionID: session.id, openWindow: { id in
                                openWindow(id: "archive", value: id)
                            })
                        }
                    }
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { session.extractVM.isPresentingOptions },
            set: { session.extractVM.isPresentingOptions = $0 }
        )) {
            if let archiveURL = session.archiveURL, let listing = session.listing, let engine = session.engine {
                ExtractOptionsSheet(
                    viewModel: session.extractVM,
                    archiveName: archiveURL.lastPathComponent,
                    selectedCount: session.selectedEntryPaths.count,
                    showEncodingWarning: session.needsGarbledEncodingWarningBeforeExtract,
                    currentEncoding: listing.selectedEncoding,
                    resolvedEncoding: listing.resolvedEncoding,
                    sampleEntryNames: Array(listing.entries.filter { !$0.isSynthetic }.prefix(3).map(\.path)),
                    isNestedTemporaryArchive: session.isNestedTemporaryArchive,
                    onSelectEncoding: { newEncoding in
                        session.selectFilenameEncoding(newEncoding)
                    },
                    onConfirm: {
                        let activeListing = session.listing ?? listing
                        session.hasUserConfirmedEncoding = true
                        session.extractVM.startExtraction(
                            engine: engine,
                            archiveURL: archiveURL,
                            listing: activeListing,
                            selectedPaths: session.selectedEntryPaths,
                            password: session.resolvedInitialPassword(),
                            isNestedTemporaryArchive: session.isNestedTemporaryArchive,
                            passwordProvider: { ctx in
                                await session.passwordPrompt.requestPassword(context: ctx)
                            },
                            onPasswordUpdated: { newPassword in
                                session.cachedPassword = newPassword
                                session.persistPasswordIfRequested(newPassword, for: archiveURL)
                            }
                        )
                    }
                )
            }
        }
        .sheet(isPresented: Binding(
            get: { session.extractVM.isExtracting },
            set: { _ in }
        )) {
            ExtractProgressSheet(
                viewModel: session.extractVM,
                archiveName: session.archiveURL?.lastPathComponent ?? ""
            )
            .interactiveDismissDisabled(true)
            // Allow password sheet to present cleanly over extraction progress when an encrypted entry needs a password!
            .sheet(isPresented: Binding(
                get: { session.passwordPrompt.isPresenting },
                set: { if !$0 { session.passwordPrompt.cancel() } }
            )) {
                PasswordSheet(controller: session.passwordPrompt)
            }
        }
        .sheet(isPresented: Binding(
            get: { session.testVM.isPresented },
            set: { if !$0 { session.testVM.dismiss() } }
        )) {
            TestArchiveSheet(
                viewModel: session.testVM,
                archiveName: session.archiveURL?.lastPathComponent ?? ""
            )
            .interactiveDismissDisabled(session.testVM.isTesting)
            .sheet(isPresented: Binding(
                get: { session.passwordPrompt.isPresenting },
                set: { if !$0 { session.passwordPrompt.cancel() } }
            )) {
                PasswordSheet(controller: session.passwordPrompt)
            }
        }
        .sheet(isPresented: Binding(
            get: { !session.extractVM.isExtracting && !session.testVM.isPresented && session.passwordPrompt.isPresenting },
            set: { if !$0 { session.passwordPrompt.cancel() } }
        )) {
            PasswordSheet(controller: session.passwordPrompt)
        }
        .alert("解压失败", isPresented: Binding(
            get: { session.extractVM.lastError != nil },
            set: { if !$0 { session.extractVM.lastError = nil } }
        )) {
            Button("好", role: .cancel) {
                session.extractVM.lastError = nil
            }
        } message: {
            Text(session.extractVM.lastError ?? "")
        }
        .alert("解压提示", isPresented: Binding(
            get: { session.extractVM.lastNotice != nil },
            set: { if !$0 { session.extractVM.lastNotice = nil } }
        )) {
            Button("好", role: .cancel) {
                session.extractVM.lastNotice = nil
            }
        } message: {
            Text(session.extractVM.lastNotice ?? "")
        }
        .alert("无法打开嵌套压缩包", isPresented: Binding(
            get: { session.nestedOpenError != nil },
            set: { if !$0 { session.nestedOpenError = nil } }
        )) {
            Button("好", role: .cancel) {
                session.nestedOpenError = nil
            }
        } message: {
            Text(session.nestedOpenError ?? "")
        }
        .alert("快速查看失败", isPresented: Binding(
            get: { session.quickLookError != nil },
            set: { if !$0 { session.quickLookError = nil } }
        )) {
            Button("好", role: .cancel) {
                session.quickLookError = nil
            }
        } message: {
            Text(session.quickLookError ?? "")
        }
        .onDisappear {
            session.cancelActiveWork()
            appState.sessionWindowClosed(sessionID: session.id)
        }
    }

    private var canExtract: Bool {
        guard let listing = session.listing else { return false }
        return !listing.requiresPasswordToList && !session.isLoading && !session.extractVM.isExtracting
    }

    private func encodingFallbackBanner(listing: ArchiveListing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("文件名编码置信度较低，已按默认回退编码（\(listing.resolvedEncoding.shortName)）显示。若发现乱码可手动切换：")
                .font(.caption)
            Menu("选择编码") {
                ForEach(FilenameEncoding.concreteEncodings) { enc in
                    Button(enc.displayName) {
                        session.selectFilenameEncoding(enc)
                    }
                }
            }
            .controlSize(.small)
            Spacer()
            Button("保持当前") {
                session.hasUserConfirmedEncoding = true
            }
            .buttonStyle(.borderless)
            .font(.caption)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.10))
    }

    private func breadcrumbBar(listing: ArchiveListing) -> some View {
        HStack(spacing: 6) {
            Button {
                session.navigateUp()
            } label: {
                Image(systemName: "chevron.up")
            }
            .buttonStyle(.borderless)
            .disabled(session.currentDirectoryPath.isEmpty)
            .help("返回上级目录")

            Divider()
                .frame(height: 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button {
                        session.navigateTo(directoryPath: "")
                    } label: {
                        Label(listing.archiveURL.lastPathComponent, systemImage: "archivebox")
                            .font(.callout)
                    }
                    .buttonStyle(.borderless)

                    ForEach(session.pathComponents, id: \.path) { item in
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Button(item.title) {
                            session.navigateTo(directoryPath: item.path)
                        }
                        .buttonStyle(.borderless)
                        .font(.callout)
                    }
                }
            }

            Spacer()

            Text(listing.format.displayName)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(.quaternary, in: Capsule())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private func statusBar(listing: ArchiveListing) -> some View {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let totalUncompressed = formatter.string(fromByteCount: Int64(min(listing.totalUncompressedSize, UInt64(Int64.max))))
        let totalPacked = listing.totalPackedSize.map {
            formatter.string(fromByteCount: Int64(min($0, UInt64(Int64.max))))
        } ?? "—"

        return HStack(spacing: 12) {
            Text("当前目录 \(session.displayedEntries.count) 项")
            if !session.selectedEntryPaths.isEmpty {
                Text("已选 \(session.selectedEntryPaths.count) 项")
                    .foregroundStyle(.primary)
            }
            if session.isNestedTemporaryArchive {
                Text("嵌套压缩包")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
            }
            if session.isPreparingQuickLook {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在准备快速查看…")
                    Button("取消") {
                        session.cancelQuickLookPreparation()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            if session.isOpeningNestedArchive {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("正在准备嵌套压缩包…")
                }
            }
            if session.isDragOutBusy {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(session.dragOutStatusText ?? "正在拖出解压…")
                }
                .foregroundStyle(Color.accentColor)
            }
            Spacer()
            Text("总大小：\(totalUncompressed)（压缩后：\(totalPacked)）")
            if listing.isSolid {
                Text("固实")
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func encryptedHeaderPlaceholder(url: URL) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.doc")
                .font(.system(size: 46))
                .foregroundStyle(.orange)
            Text("需要密码才能浏览")
                .font(.title2.bold())
            Text("「\(url.lastPathComponent)」启用了文件名/文件头加密，请输入密码以解锁浏览与解压。")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("输入密码解锁…") {
                    session.unlockEncryptedArchive()
                }
                .buttonStyle(.borderedProminent)
                Button("打开其他压缩包…") {
                    openPanelAndLoad()
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateView: some View {
        let recentURLs = NSDocumentController.shared.recentDocumentURLs.prefix(6)

        return VStack(spacing: 18) {
            Spacer()

            Image(systemName: "archivebox")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)

            Text("打开压缩包或将压缩包拖入窗口")
                .font(.title2.bold())

            Text("支持 ZIP、RAR / RAR5、7z、TAR、GZ、BZ2、XZ 及 .tar.gz / .tar.bz2 / .tar.xz")
                .font(.callout)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button {
                    openPanelAndLoad()
                } label: {
                    Label("打开压缩包…", systemImage: "folder")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button {
                    isShowingCreateSheet = true
                } label: {
                    Label("新建压缩包…", systemImage: "plus.rectangle.on.folder")
                }
                .controlSize(.large)
                .disabled(session.engine == nil)
            }

            if !recentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近打开")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(Array(recentURLs), id: \.self) { url in
                        Button {
                            appState.openArchive(url: url, preferredSessionID: session.id, openWindow: { id in
                                openWindow(id: "archive", value: id)
                            })
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "doc.zipper")
                                    .foregroundStyle(.secondary)
                                Text(url.lastPathComponent)
                                    .lineLimit(1)
                                Spacer()
                                Text(url.deletingLastPathComponent().lastPathComponent)
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .frame(width: 360)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }

            engineStatusBadge

            Spacer()

            HStack {
                Spacer()
                Button("关于与 7-Zip 许可") {
                    AboutWindowController.shared.show()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var engineStatusBadge: some View {
        switch appState.engineStatus {
        case .ready:
            Label("官方 7zz 引擎就绪（含 RAR5 解码器）", systemImage: "checkmark.seal.fill")
                .foregroundStyle(.green)
                .font(.caption.weight(.medium))
        case .unavailable(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
        }
    }

    private func openPanelAndLoad() {
        let urls = ArchiveOpenPanel.selectArchives()
        guard !urls.isEmpty else { return }
        for (index, url) in urls.enumerated() {
            let preferred: UUID? = (index == 0) ? session.id : nil
            appState.openArchive(url: url, preferredSessionID: preferred, openWindow: { id in
                openWindow(id: "archive", value: id)
            })
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        let sessionID = session.id
        let appState = self.appState
        let openWindowAction = self.openWindow

        for (index, provider) in fileProviders.enumerated() {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let url = item as? URL {
                    resolvedURL = url
                } else if let str = item as? String {
                    resolvedURL = URL(string: str)
                } else {
                    resolvedURL = nil
                }

                guard let url = resolvedURL, url.isFileURL else { return }
                guard ArchiveFormat.canOpenInApp(url: url) else {
                    return
                }

                Task { @MainActor in
                    let preferred: UUID? = (index == 0) ? sessionID : nil
                    appState.openArchive(url: url, preferredSessionID: preferred, openWindow: { id in
                        openWindowAction(id: "archive", value: id)
                    })
                }
            }
        }
        return true
    }
}
