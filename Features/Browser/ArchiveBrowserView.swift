import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Domain
import ArchiveKit

struct ArchiveBrowserView: View {
    let appState: AppState
    @Bindable var session: ArchiveSession
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var isDropTargeted = false
    @State private var isShowingCreateSheet = false
    @State private var searchFocusRequestID = 0
    @State private var isShowingExtractProgressSheet = false
    @State private var extractCompletionResult: ExtractResult?
    @State private var extractProgressShownAt: Date?
    @State private var extractCompletionPresentedAt: Date?
    @State private var completionDismissTask: Task<Void, Never>?

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || session.settings.preferReducedMotion
    }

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
                    LinglongHairline(palette: palette)
                    HSplitView {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("归档层级")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 14)
                                .frame(height: 36, alignment: .leading)
                            DirectoryOutlineView(
                                rootTitle: listing.archiveURL.lastPathComponent,
                                rootNodes: session.displayedRootNodes,
                                selectedDirectoryPath: $session.currentDirectoryPath
                            )
                        }
                        .background(palette.sidebarBackground)
                        .frame(minWidth: 180, idealWidth: 204, maxWidth: 340)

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
                    LinglongHairline(palette: palette)
                    statusBar(listing: listing)
                }
            } else if session.isLoading {
                LinglongLoadingView(
                    archiveName: session.archiveURL?.lastPathComponent,
                    reduceMotion: effectiveReduceMotion
                )
            } else if let errorMessage = session.errorMessage {
                VStack(spacing: 14) {
                    LinglongIconView(kind: .warning, size: 42, color: palette.warningText)
                    Text("无法打开压缩包")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 460)
                    HStack(spacing: 12) {
                        Button("重新加载") {
                            session.reload()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                        Button("打开其他压缩包…") {
                            openPanelAndLoad()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette))
                    }
                    .padding(.top, 4)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyStateView
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .background(palette.windowBackground)
        .tint(palette.copper)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(palette.copper, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                    .background(palette.copperWash, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        VStack(spacing: 10) {
                            WoodSlideBoxEmblem(opening: 0.72, detail: false)
                                .frame(width: 84, height: 64)
                            Text("松开以打开压缩包")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 16)
                        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.glassBorder, lineWidth: 0.7)
                        )
                    }
                    .padding(12)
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
                .modifier(ToolbarPrimaryActionEmphasisModifier(isProminent: canExtract, tint: palette.copper))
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
                .tint(nil)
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
                    .tint(nil)
                    .disabled(session.isOpeningNestedArchive)
                    .help("在新窗口中浏览选中的嵌套压缩包")
                }

                Button {
                    session.toggleQuickLook()
                } label: {
                    Label("快速查看", systemImage: "eye")
                }
                .tint(nil)
                .disabled(session.listing == nil || session.selectedSinglePreviewableEntry == nil || session.isPreparingQuickLook || session.isLoading)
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
                .tint(nil)
                .disabled(session.archiveURL == nil || session.engine == nil || session.isLoading || session.testVM.isTesting)
                .help("测试压缩包完整性")

                Button {
                    isShowingCreateSheet = true
                } label: {
                    Label("新建", systemImage: "plus.rectangle.on.folder")
                }
                .tint(nil)
                .disabled(session.engine == nil)
                .help("创建新的 ZIP 或 7z 压缩包")

                Button {
                    session.reload()
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .tint(nil)
                .disabled(session.archiveURL == nil || session.isLoading)
                .help("重新读取当前压缩包")
            }

            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker(
                        "文件名编码",
                        selection: Binding(
                            get: { session.listing?.selectedEncoding ?? .auto },
                            set: { session.selectFilenameEncoding($0) }
                        )
                    ) {
                        ForEach(FilenameEncoding.allCases) { enc in
                            Text(enc.displayName).tag(enc)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    Text(session.encodingToolbarLabel)
                }
                .tint(nil)
                .disabled(!(session.listing?.supportsFilenameEncodingSelection ?? false) || session.isLoading)
                .help(session.encodingToolbarHelp)
            }

            if #available(macOS 26.0, *) {
                ToolbarItem(placement: .automatic) {
                    searchFieldToolbarControl
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .automatic) {
                    searchFieldToolbarControl
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .macArchiverFocusSearchField)) { _ in
            guard session.listing != nil, session.listing?.requiresPasswordToList == false else { return }
            if NSApp.keyWindow?.title == session.windowTitle {
                searchFocusRequestID &+= 1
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
        .onChange(of: session.extractVM.isExtracting) { _, isExtracting in
            if isExtracting {
                completionDismissTask?.cancel()
                completionDismissTask = nil
                extractCompletionResult = nil
                extractCompletionPresentedAt = nil
                extractProgressShownAt = Date()
                isShowingExtractProgressSheet = true
            } else if let result = session.extractVM.lastResult, session.extractVM.lastError == nil {
                completionDismissTask?.cancel()
                if effectiveReduceMotion {
                    extractCompletionPresentedAt = Date()
                    extractCompletionResult = result
                    let dismissNanoseconds = UInt64(LinglongExtractionEmblem.reducedMotionDismissDuration * 1_000_000_000)
                    completionDismissTask = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: dismissNanoseconds)
                        guard !Task.isCancelled else { return }
                        dismissExtractProgressSheet()
                    }
                } else {
                    let startedAt = extractProgressShownAt ?? Date()
                    let elapsed = max(0, Date().timeIntervalSince(startedAt))
                    let remainingActive = max(0, LinglongExtractionEmblem.minimumActiveDuration - elapsed)
                    let activeNanoseconds = UInt64(remainingActive * 1_000_000_000)
                    let completionNanoseconds = UInt64(LinglongExtractionEmblem.completionDisplayDuration * 1_000_000_000)
                    completionDismissTask = Task { @MainActor in
                        if activeNanoseconds > 0 {
                            try? await Task.sleep(nanoseconds: activeNanoseconds)
                            guard !Task.isCancelled else { return }
                        }
                        extractCompletionPresentedAt = Date()
                        extractCompletionResult = result
                        try? await Task.sleep(nanoseconds: completionNanoseconds)
                        guard !Task.isCancelled else { return }
                        dismissExtractProgressSheet()
                    }
                }
            } else {
                dismissExtractProgressSheet()
            }
        }
        .sheet(isPresented: $isShowingExtractProgressSheet, onDismiss: {
            dismissExtractProgressSheet()
        }) {
            ExtractProgressSheet(
                viewModel: session.extractVM,
                archiveName: session.archiveURL?.lastPathComponent ?? "",
                completedResult: extractCompletionResult,
                completedAt: extractCompletionPresentedAt,
                reduceMotion: effectiveReduceMotion,
                onRevealInFinder: extractCompletionResult.map { result in
                    {
                        let urls = result.extractedRootURLs.isEmpty
                            ? [result.destinationURL]
                            : result.extractedRootURLs
                        NSWorkspace.shared.activateFileViewerSelecting(urls)
                    }
                },
                onClose: {
                    dismissExtractProgressSheet()
                }
            )
            .interactiveDismissDisabled(session.extractVM.isExtracting)
            // Allow password sheet to present cleanly over extraction progress when an encrypted entry needs a password!
            .sheet(isPresented: Binding(
                get: { session.extractVM.isExtracting && session.passwordPrompt.isPresenting },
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
            get: { !isShowingExtractProgressSheet && !session.testVM.isPresented && session.passwordPrompt.isPresenting },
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
            completionDismissTask?.cancel()
            completionDismissTask = nil
            session.cancelActiveWork()
            appState.sessionWindowClosed(sessionID: session.id)
        }
    }

    private var searchFieldToolbarControl: some View {
        ToolbarSearchField(
            text: $session.searchQuery,
            isActive: $session.isSearchFieldActive,
            placeholder: "搜索文件名…",
            isDisabled: session.listing == nil || session.listing?.requiresPasswordToList == true,
            focusRequestID: searchFocusRequestID,
            width: 200,
            onClear: {
                session.clearSearch()
            }
        )
        .help("搜索文件名 (⌘F，Esc 清空)")
    }

    private var canExtract: Bool {
        guard let listing = session.listing else { return false }
        return !listing.requiresPasswordToList && !session.isLoading && !session.extractVM.isExtracting
    }

    private func dismissExtractProgressSheet() {
        completionDismissTask?.cancel()
        completionDismissTask = nil
        extractCompletionResult = nil
        extractCompletionPresentedAt = nil
        extractProgressShownAt = nil
        isShowingExtractProgressSheet = false
    }

    private func encodingFallbackBanner(listing: ArchiveListing) -> some View {
        HStack(spacing: 10) {
            LinglongIconView(kind: .warning, size: 15, color: palette.warningText)
            Text("文件名编码置信度较低，已按默认回退编码（\(listing.resolvedEncoding.shortName)）显示。若发现乱码可手动切换：")
                .font(.system(size: 12))
                .foregroundStyle(palette.textPrimary)
            Menu("选择编码") {
                ForEach(FilenameEncoding.concreteEncodings) { enc in
                    Button(enc.displayName) {
                        session.selectFilenameEncoding(enc)
                    }
                }
            }
            .controlSize(.small)
            .tint(palette.copper)
            Spacer()
            Button("保持当前") {
                session.hasUserConfirmedEncoding = true
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(palette.copper)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.warningWash)
    }

    private func breadcrumbBar(listing: ArchiveListing) -> some View {
        HStack(spacing: 8) {
            Button {
                session.navigateUp()
            } label: {
                ChevronShape()
                    .stroke(
                        session.currentDirectoryPath.isEmpty ? palette.textTertiary.opacity(0.45) : palette.textSecondary,
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round)
                    )
                    .rotationEffect(.degrees(180))
                    .frame(width: 9, height: 5)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(session.currentDirectoryPath.isEmpty)
            .help("返回上级目录")

            LinglongHairline(palette: palette, vertical: true)
                .frame(height: 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        session.navigateTo(directoryPath: "")
                    } label: {
                        HStack(spacing: 6) {
                            LinglongIconView(kind: .forArchiveURL(listing.archiveURL), size: 16, color: palette.copper)
                            Text(listing.archiveURL.lastPathComponent)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                        }
                    }
                    .buttonStyle(.plain)

                    ForEach(session.pathComponents, id: \.path) { item in
                        Text("›")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textTertiary)
                        Button {
                            session.navigateTo(directoryPath: item.path)
                        } label: {
                            HStack(spacing: 5) {
                                LinglongIconView(kind: .folder, size: 15, color: palette.copper)
                                Text(item.title)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.textPrimary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            Text(listing.format.displayName)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.isDark ? palette.copperLight : palette.copperDeep)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(palette.copperWash, in: Capsule())
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(palette.windowBackgroundSecondary.opacity(0.65))
    }

    private func statusBar(listing: ArchiveListing) -> some View {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let totalUncompressed = formatter.string(fromByteCount: Int64(min(listing.totalUncompressedSize, UInt64(Int64.max))))
        let totalPacked = listing.totalPackedSize.map {
            formatter.string(fromByteCount: Int64(min($0, UInt64(Int64.max))))
        } ?? "—"

        return HStack(spacing: 12) {
            engineStatusBadge

            if session.isNestedTemporaryArchive {
                Text("嵌套压缩包")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(palette.isDark ? palette.copperLight : palette.copperDeep)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.copperWash, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.copper.opacity(0.35), lineWidth: 0.6))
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
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.copper)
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
                .foregroundStyle(palette.copper)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Text("当前目录 \(session.displayedEntries.count) 项")
                if !session.selectedEntryPaths.isEmpty {
                    Text("·")
                        .foregroundStyle(palette.textTertiary)
                    Text("已选 \(session.selectedEntryPaths.count) 项")
                        .foregroundStyle(palette.textPrimary)
                }
                Text("·")
                    .foregroundStyle(palette.textTertiary)
                Text("总大小：\(totalUncompressed)（压缩后：\(totalPacked)）")
                    .monospacedDigit()
                if listing.isSolid {
                    Text("固实")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(palette.isDark ? palette.copperLight : palette.copperDeep)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(palette.copperWash, in: Capsule())
                }
            }
        }
        .font(.system(size: 11.5))
        .foregroundStyle(palette.textSecondary)
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(palette.windowBackground)
    }

    private func encryptedHeaderPlaceholder(url: URL) -> some View {
        VStack(spacing: 14) {
            LinglongIconView(kind: .encrypted, size: 46, color: palette.copper)
            Text("需要密码才能浏览")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
            Text("「\(url.lastPathComponent)」启用了文件名/文件头加密，请输入密码以解锁浏览与解压。")
                .font(.system(size: 13))
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            HStack(spacing: 12) {
                Button("输入密码解锁…") {
                    session.unlockEncryptedArchive()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                Button("打开其他压缩包…") {
                    openPanelAndLoad()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
            }
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.windowBackground)
    }

    private var emptyStateView: some View {
        let recentURLs = Array(NSDocumentController.shared.recentDocumentURLs.prefix(6))

        return VStack(spacing: 0) {
            HStack(spacing: 24) {
                VStack(spacing: 22) {
                    Spacer(minLength: 12)
                    WoodSlideBoxEmblem(opening: 0.6)
                        .frame(width: 205, height: 155)
                    Text("将压缩包拖入窗口")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    HStack(spacing: 8) {
                        ForEach(["ZIP", "7Z", "RAR5", "TAR.GZ"], id: \.self) { name in
                            Text(name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.isDark ? palette.copperLight : palette.copperDeep)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(palette.copperWash, in: Capsule())
                        }
                    }
                    Spacer(minLength: 12)
                }
                .frame(minWidth: 260, idealWidth: 314, maxWidth: 330, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isDropTargeted ? palette.copperWash : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            palette.copper.opacity(isDropTargeted ? 0.95 : 0.65),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.4 : 0.85, dash: [5, 5])
                        )
                )

                LinglongHairline(palette: palette, vertical: true)

                VStack(alignment: .leading, spacing: 11) {
                    Text("打开压缩包或将压缩包拖入窗口")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Text("支持 ZIP、RAR / RAR5、7Z、TAR、GZ、BZ2、XZ 及 .tar.gz")
                        .font(.system(size: 14))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    HStack(spacing: 12) {
                        Button("打开压缩包…") {
                            openPanelAndLoad()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))

                        Button("新建压缩包") {
                            isShowingCreateSheet = true
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette))
                        .disabled(session.engine == nil)
                    }
                    .padding(.top, 8)

                    Text("最近打开")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .padding(.top, 20)

                    if recentURLs.isEmpty {
                        VStack(spacing: 0) {
                            LinglongHairline(palette: palette)
                            HStack(spacing: 10) {
                                LinglongIconView(kind: .open, size: 22, color: palette.textTertiary)
                                Text("暂无最近打开的压缩包")
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                                Spacer()
                            }
                            .frame(height: 54)
                            LinglongHairline(palette: palette)
                        }
                    } else {
                        ScrollView(.vertical, showsIndicators: false) {
                            VStack(spacing: 0) {
                                ForEach(recentURLs, id: \.self) { url in
                                    LinglongHairline(palette: palette)
                                    Button {
                                        appState.openArchive(url: url, preferredSessionID: session.id, openWindow: { id in
                                            openWindow(id: "archive", value: id)
                                        })
                                    } label: {
                                        HStack(spacing: 12) {
                                            LinglongIconView(
                                                kind: .forArchiveURL(url),
                                                size: 30,
                                                color: palette.copper,
                                                accentColor: palette.copperLight
                                            )
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(url.lastPathComponent)
                                                    .font(.system(size: 13.5, weight: .medium))
                                                    .foregroundStyle(palette.textPrimary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Text((url.path as NSString).abbreviatingWithTildeInPath)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(palette.textSecondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                            }
                                            Spacer(minLength: 8)
                                            if let sizeLabel = formattedRecentFileSize(for: url) {
                                                Text(sizeLabel)
                                                    .font(.system(size: 12))
                                                    .monospacedDigit()
                                                    .foregroundStyle(palette.textSecondary)
                                            }
                                        }
                                        .frame(height: 58)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                                LinglongHairline(palette: palette)
                            }
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            LinglongHairline(palette: palette)
            HStack(spacing: 10) {
                engineStatusBadge
                Spacer(minLength: 8)
                Button("关于与 7-Zip 许可") {
                    AboutWindowController.shared.show()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
            }
            .padding(.horizontal, 18)
            .frame(height: 34)
            .background(palette.windowBackground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.windowBackground)
    }

    private func formattedRecentFileSize(for url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]),
              let fileSize = values.fileSize else {
            return nil
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(fileSize))
    }

    @ViewBuilder
    private var engineStatusBadge: some View {
        switch appState.engineStatus {
        case .ready:
            HStack(spacing: 7) {
                LinglongIconView(kind: .verify, size: 15, color: palette.copper)
                Text("官方 7zz 引擎就绪（含 RAR5 解码器）")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textPrimary)
            }
        case .unavailable(let message):
            HStack(spacing: 7) {
                LinglongIconView(kind: .warning, size: 15, color: palette.dangerText)
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.dangerText)
                    .lineLimit(1)
            }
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

private struct ToolbarPrimaryActionEmphasisModifier: ViewModifier {
    let isProminent: Bool
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if isProminent {
            content
                .buttonStyle(.borderedProminent)
                .tint(tint)
        } else {
            content
                .buttonStyle(.automatic)
                .tint(nil)
        }
    }
}
