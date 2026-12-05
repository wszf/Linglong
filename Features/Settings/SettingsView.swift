import SwiftUI
import AppKit
import Domain
import ArchiveKit

/// Scheme B · 细作 Settings window preserving every persistent Linglong setting.
struct SettingsView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case extraction = "解压策略"
        case defaultApps = "默认程序"
        case encoding = "编码识别"
        case keychain = "钥匙串安全"
        case motion = "动态效果"
        case updates = "软件更新"

        var id: String { rawValue }

        var icon: LinglongIconKind {
            switch self {
            case .extraction: return .newArchive
            case .defaultApps: return .zip
            case .encoding: return .document
            case .keychain: return .encrypted
            case .motion: return .inProgress
            case .updates: return .update
            }
        }
    }

    @Bindable var settings: AppSettingsStore
    let passwordStore: any PasswordStore
    let updateController: UpdateController
    let defaultHandlerModel: DefaultHandlerModel
    let autoRefreshDefaultHandlersOnAppear: Bool
    let ownBundleIdentifier: String
    let windowHeight: CGFloat
    var onWindowAvailable: ((NSWindow) -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var selectedSection: SectionTab
    @State private var didClearPasswords = false

    init(
        settings: AppSettingsStore,
        passwordStore: any PasswordStore,
        updateController: UpdateController,
        defaultHandlerModel: DefaultHandlerModel,
        initialSection: SectionTab = .extraction,
        autoRefreshDefaultHandlersOnAppear: Bool = true,
        ownBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.wszf.Linglong",
        windowHeight: CGFloat = 520,
        onWindowAvailable: ((NSWindow) -> Void)? = nil
    ) {
        self.settings = settings
        self.passwordStore = passwordStore
        self.updateController = updateController
        self.defaultHandlerModel = defaultHandlerModel
        self.autoRefreshDefaultHandlersOnAppear = autoRefreshDefaultHandlersOnAppear
        self.ownBundleIdentifier = ownBundleIdentifier
        self.windowHeight = windowHeight
        self.onWindowAvailable = onWindowAvailable
        self._selectedSection = State(initialValue: initialSection)
    }

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            LinglongHairline(palette: palette, vertical: true)
            Group {
                if selectedSection == .defaultApps {
                    defaultAppsPane
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 20) {
                            switch selectedSection {
                            case .extraction:
                                openActionGroup
                                extractionGroup
                                encodingGroup
                                passwordGroup
                            case .defaultApps:
                                EmptyView()
                            case .encoding:
                                encodingGroup
                                infoNote(
                                    title: "保留原始文件名",
                                    body: "优先使用归档内的 Unicode 信息；当自动检测置信度不足时，按上述默认回退编码显示，并在主窗口顶部提示可随时手动切换。"
                                )
                            case .keychain:
                                passwordGroup
                                infoNote(
                                    title: "密码与路径安全",
                                    body: "压缩包密码按文件指纹加密存储于系统钥匙串，可在此一键清除。解压过程始终自动拦截路径穿越等不安全条目。"
                                )
                            case .motion:
                                motionGroup
                            case .updates:
                                updatesGroup
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.windowBackground)
        }
        .frame(width: 720, height: windowHeight)
        .background(palette.windowBackground)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
        .task(id: selectedSection) {
            if selectedSection == .defaultApps && autoRefreshDefaultHandlersOnAppear {
                await defaultHandlerModel.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard selectedSection == .defaultApps,
                  autoRefreshDefaultHandlersOnAppear,
                  !defaultHandlerModel.isBusy else {
                return
            }
            Task { @MainActor in
                await defaultHandlerModel.refresh()
            }
        }
        .background(
            SettingsWindowObserver { window in
                onWindowAvailable?(window)
            }
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(SectionTab.allCases) { tab in
                let isSelected = (selectedSection == tab)
                Button {
                    selectedSection = tab
                } label: {
                    HStack(spacing: 12) {
                        LinglongIconView(
                            kind: tab.icon,
                            size: 20,
                            color: isSelected ? .white : palette.textSecondary
                        )
                        Text(tab.rawValue)
                            .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(isSelected ? Color.white : palette.textPrimary)
                    .padding(.horizontal, 14)
                    .frame(height: 38)
                    .background(
                        isSelected ? palette.copper : Color.clear,
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }

            Spacer(minLength: 12)

            LinglongHairline(palette: palette)
            Text("减少动态效果，自动跟随系统设置。")
                .font(.system(size: 11))
                .foregroundStyle(palette.textSecondary)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 13)
        .padding(.top, 20)
        .padding(.bottom, 18)
        .frame(width: 208)
        .frame(maxHeight: .infinity)
        .background(palette.sidebarBackground)
    }

    private var defaultAppsPane: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                defaultAppsSummaryCard

                if let warning = defaultHandlerModel.installLocationWarning {
                    HStack(alignment: .top, spacing: 8) {
                        LinglongIconView(kind: .warning, size: 15, color: palette.warningText)
                            .padding(.top, 1)
                        Text(warning)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.warningText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(palette.warningWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.warningText.opacity(0.32), lineWidth: 0.65)
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("安装位置提示：\(warning)")
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 14)

            LinglongHairline(palette: palette)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 18) {
                    defaultAppsSectionCard(
                        title: "常用压缩格式",
                        countBadge: "\(defaultHandlerModel.commonLinglongCount) / \(defaultHandlerModel.commonTotalCount)",
                        rows: defaultHandlerModel.commonArchiveRows,
                        isWarningStyle: false,
                        innerNotice: nil,
                        footnote: nil
                    )

                    if !defaultHandlerModel.diskImageAndPackageRows.isEmpty {
                        defaultAppsSectionCard(
                            title: "系统类型（建议保持系统默认）",
                            countBadge: nil,
                            rows: defaultHandlerModel.diskImageAndPackageRows,
                            isWarningStyle: true,
                            innerNotice: "这些类型由系统或专用 App 处理。改为玲珑后，双击会直接解压而不是挂载或安装。",
                            footnote: "上方「全部设为玲珑」不会改动这些类型；如已修改，可随时在对应行一键恢复。"
                        )
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        Text("部分系统版本在更改默认程序时可能弹出确认。由玲珑修改过的格式可直接在上方一键恢复；如需改用其他应用，也可在 Finder 中选中文件 →「显示简介」→「打开方式」切换。")
                        Text(".tar.gz、.tar.bz2、.tar.xz 等双后缀文件在 macOS 中按最后后缀归属外层压缩类型，设置「GZIP」「BZIP2」「XZ」即可分别覆盖。")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineSpacing(3)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    private var defaultAppsSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("已有 \(defaultHandlerModel.commonLinglongCount) / \(defaultHandlerModel.commonTotalCount) 种常用格式默认由玲珑打开")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .monospacedDigit()
                    Text("全部已声明格式：\(defaultHandlerModel.linglongCount) / \(defaultHandlerModel.totalCount)（仅批量作用于常用压缩格式）")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                        .monospacedDigit()
                }
                Spacer(minLength: 8)
                if defaultHandlerModel.isBatchRunning {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Button("停止") {
                            defaultHandlerModel.stopBatch()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                        .disabled(defaultHandlerModel.isStoppingBatch)
                        .accessibilityLabel("停止批量设为玲珑")
                    }
                } else {
                    Button("全部设为玲珑") {
                        Task { @MainActor in
                            await defaultHandlerModel.setAll()
                        }
                    }
                    .buttonStyle(LinglongButtonStyle(palette: palette, primary: true, compact: true))
                    .disabled(
                        defaultHandlerModel.isBusy
                            || !defaultHandlerModel.canModifyDefaults
                            || !defaultHandlerModel.hasPendingCommonArchives
                    )
                    .accessibilityLabel("将全部常用压缩格式设为玲珑打开")
                }
            }

            if let summary = defaultHandlerModel.lastBatchSummary {
                LinglongHairline(palette: palette)
                Text(summary.formattedDescription)
                    .font(.system(size: 11.5))
                    .foregroundStyle(summary.incompleteCount == 0 ? palette.copper : palette.warningText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("批量设置结果：\(summary.formattedDescription)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.7)
        )
    }

    private func defaultAppsSectionCard(
        title: String,
        countBadge: String?,
        rows: [DefaultHandlerModel.Row],
        isWarningStyle: Bool,
        innerNotice: String?,
        footnote: String?
    ) -> some View {
        let cardShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let borderColor = isWarningStyle
            ? palette.warningText.opacity(palette.isDark ? 0.38 : 0.34)
            : palette.hairline
        let borderWidth: CGFloat = isWarningStyle ? 0.85 : 0.7

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                if isWarningStyle {
                    LinglongIconView(kind: .warning, size: 15, color: palette.warningText)
                }
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isWarningStyle ? palette.warningText : palette.textPrimary)
                Spacer(minLength: 8)
                if let countBadge {
                    Text(countBadge)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                if let innerNotice {
                    Text(innerNotice)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.warningText)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)

                    Rectangle()
                        .fill(palette.warningText.opacity(palette.isDark ? 0.22 : 0.18))
                        .frame(height: 0.65)
                }

                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        LinglongHairline(palette: palette)
                    }
                    defaultHandlerRow(row)
                }
            }
            .padding(.horizontal, 14)
            .font(.system(size: 13))
            .background {
                cardShape.fill(palette.cardSurface)
                if isWarningStyle {
                    cardShape.fill(palette.warningWash.opacity(palette.isDark ? 0.36 : 0.32))
                }
            }
            .overlay(
                cardShape
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )

            if let footnote {
                Text(footnote)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineSpacing(3)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func defaultHandlerRow(_ row: DefaultHandlerModel.Row) -> some View {
        let subtitle = ArchiveExtensionResolver.displaySubtitle(for: row.group)
        let titleTooltip = row.group.name == row.group.displayName
            ? row.group.displayName
            : "\(row.group.displayName)（\(row.group.name)）"

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.group.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(titleTooltip)

                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(subtitle)
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                defaultHandlerStatusBadge(for: row)

                defaultHandlerActionButton(for: row)
            }

            switch row.phase {
            case .cancelled:
                Text("已取消")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let message):
                Text("失败：\(message)")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            case .idle, .working:
                EmptyView()
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 46, alignment: .center)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.group.displayName)，\(subtitle)")
        .accessibilityValue(accessibilityStatusDescription(for: row))
    }

    @ViewBuilder
    private func defaultHandlerStatusBadge(for row: DefaultHandlerModel.Row) -> some View {
        switch row.status {
        case .linglong:
            HStack(spacing: 5) {
                linglongStatusIcon(for: row)
                Text("玲珑")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.copper)
                    .lineLimit(1)
                CheckmarkShape()
                    .stroke(palette.copper, style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                    .frame(width: 9, height: 7)
                if row.isSoleSystemHandler {
                    Text("（唯一支持）")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                }
            }
            .help(row.isSoleSystemHandler ? "系统中只有玲珑声明了该类型" : "当前默认程序为玲珑")
            .accessibilityLabel(
                row.isSoleSystemHandler
                    ? "当前默认程序：玲珑（系统中只有玲珑声明了该类型）"
                    : "当前默认程序：玲珑"
            )

        case .other(let app):
            HStack(spacing: 6) {
                Image(nsImage: AppIconCache.shared.icon(for: app.url))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                Text(app.displayName)
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(app.displayName)
            }
            .frame(maxWidth: 138, alignment: .trailing)
            .accessibilityLabel("当前默认程序：\(app.displayName)")

        case .mixed:
            let breakdown = ArchiveExtensionResolver.mixedBreakdownText(
                for: row,
                ownBundleIdentifier: ownBundleIdentifier
            )
            Text("混合")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(palette.warningText)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(palette.warningWash, in: Capsule())
                .help(breakdown)
                .accessibilityLabel("当前默认程序：混合")
                .accessibilityValue(breakdown.replacingOccurrences(of: "\n", with: "；"))

        case .none:
            Text("无")
                .font(.system(size: 12))
                .foregroundStyle(palette.textTertiary)
                .accessibilityLabel("当前默认程序：无")
        }
    }

    @ViewBuilder
    private func linglongStatusIcon(for row: DefaultHandlerModel.Row) -> some View {
        if Bundle.main.bundleURL.pathExtension.lowercased() == "app" {
            Image(nsImage: AppIconCache.shared.icon(for: Bundle.main.bundleURL))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        } else if let appURL = row.handlersByUTI.values.compactMap({ $0?.url }).first,
                  appURL.pathExtension.lowercased() == "app",
                  FileManager.default.fileExists(atPath: appURL.path) {
            Image(nsImage: AppIconCache.shared.icon(for: appURL))
                .resizable()
                .interpolation(.high)
                .frame(width: 18, height: 18)
        } else {
            LinglongIconView(kind: .zip, size: 17, color: palette.copper)
        }
    }

    @ViewBuilder
    private func defaultHandlerActionButton(for row: DefaultHandlerModel.Row) -> some View {
        if row.phase == .working {
            ProgressView()
                .controlSize(.small)
                .frame(width: 74, height: 28)
                .accessibilityLabel("正在处理\(row.group.displayName)")
        } else if row.status == .linglong {
            let distinctApps = row.distinctRestoreApps
            if let singleTarget = distinctApps.first, distinctApps.count == 1 {
                let buttonTitle = "恢复为 \(singleTarget.displayName)"
                Button {
                    Task { @MainActor in
                        await defaultHandlerModel.restoreDefault(groupID: row.id)
                    }
                } label: {
                    Text(buttonTitle)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                .disabled(defaultHandlerModel.isBusy)
                .help("将 \(row.group.displayName) 恢复为 \(singleTarget.displayName)")
                .accessibilityLabel("将\(row.group.displayName)恢复为\(singleTarget.displayName)")
            } else if distinctApps.count > 1 {
                let breakdown = ArchiveExtensionResolver.restoreBreakdownText(for: row)
                Button {
                    Task { @MainActor in
                        await defaultHandlerModel.restoreDefault(groupID: row.id)
                    }
                } label: {
                    Text("恢复原默认程序")
                        .lineLimit(1)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                .disabled(defaultHandlerModel.isBusy)
                .help(breakdown)
                .accessibilityLabel("恢复\(row.group.displayName)的原默认程序")
                .accessibilityValue(breakdown.replacingOccurrences(of: "\n", with: "；"))
            } else {
                Button {
                } label: {
                    Text("已设置")
                        .frame(minWidth: 50)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                .disabled(true)
                .accessibilityLabel("\(row.group.displayName)已默认由玲珑打开")
            }
        } else {
            let isRetry: Bool = {
                if case .failed = row.phase { return true }
                return false
            }()
            let buttonTitle = isRetry ? "重试" : "设为玲珑"
            Button {
                if row.group.category == .diskImageAndPackage {
                    guard confirmSystemTypeChange(for: row) else { return }
                }
                Task { @MainActor in
                    await defaultHandlerModel.setDefault(groupID: row.id)
                }
            } label: {
                Text(buttonTitle)
                    .frame(minWidth: 50)
            }
            .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
            .disabled(defaultHandlerModel.isBusy || !defaultHandlerModel.canModifyDefaults)
            .accessibilityLabel("\(buttonTitle)：\(row.group.displayName)")
        }
    }

    /// Presents a warning confirmation alert before taking over a system disk image or package type.
    /// Defaults to "取消" so pressing Return never accidentally overrides system defaults.
    private func confirmSystemTypeChange(for row: DefaultHandlerModel.Row) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "要把 “\(row.group.displayName)” 的默认程序改为玲珑吗？"
        alert.informativeText = systemTypeConfirmationMessage(for: row)
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "改为玲珑")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func systemTypeConfirmationMessage(for row: DefaultHandlerModel.Row) -> String {
        let isDiskImage = row.group.contentTypeIdentifiers.contains {
            $0 == "com.apple.disk-image-udif" || $0 == "public.iso-image"
        }
        if isDiskImage {
            if case .other(let app) = row.status,
               app.bundleIdentifier != "com.apple.DiskImageMounter" {
                return "双击将直接解压，而不是用 \(app.displayName) 打开或挂载。之后可在此处一键恢复。"
            }
            return "双击将直接解压，而不是用 DiskImageMounter 挂载。之后可在此处一键恢复。"
        }
        switch row.status {
        case .other(let app):
            return "双击将由玲珑解压，而不是当前的 \(app.displayName)。之后可在此处一键恢复。"
        case .mixed:
            return "双击将由玲珑解压，而不是当前的多个默认程序。之后可在此处一键恢复。"
        case .none:
            return "双击将由玲珑解压该类型文件。之后可在此处查看，或在 Finder 中更换其他默认程序。"
        case .linglong:
            return "双击将由玲珑解压该类型文件。之后可在此处一键恢复。"
        }
    }

    private func accessibilityStatusDescription(for row: DefaultHandlerModel.Row) -> String {
        let base: String
        switch row.status {
        case .linglong:
            base = row.isSoleSystemHandler ? "当前默认程序为玲珑（系统中只有玲珑声明了该类型）" : "当前默认程序为玲珑"
        case .other(let app):
            base = "当前默认程序为\(app.displayName)"
        case .mixed:
            let breakdown = ArchiveExtensionResolver.mixedBreakdownText(
                for: row,
                ownBundleIdentifier: ownBundleIdentifier
            ).replacingOccurrences(of: "\n", with: "；")
            base = "当前默认程序混合（\(breakdown)）"
        case .none:
            base = "当前无默认程序"
        }

        switch row.phase {
        case .idle:
            return base
        case .working:
            return "\(base)，正在设置"
        case .cancelled:
            return "\(base)，已取消"
        case .failed(let message):
            return "\(base)，失败：\(message)"
        }
    }

    private var openActionGroup: some View {
        settingsSection(
            title: "打开压缩包",
            footnote: "在 Finder 中双击或用「打开方式」打开压缩包时生效。按住 ⌥ 打开会临时切换为另一种方式。从玲珑菜单「打开压缩包…」或拖入窗口始终进入浏览。"
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("打开压缩包时：")
                    Spacer(minLength: 8)
                    Picker("打开压缩包时", selection: $settings.archiveOpenAction) {
                        ForEach(ArchiveOpenAction.allCases) { action in
                            Text(action.displayName).tag(action)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 230)
                }
                .frame(height: 42)

                LinglongHairline(palette: palette)

                toggleRow(
                    "解压完成后若无其他窗口则自动退出",
                    value: $settings.quickExtractQuitWhenDone,
                    isEnabled: settings.archiveOpenAction == .extract
                )
            }
            .padding(.horizontal, 16)
        }
    }

    private var extractionGroup: some View {
        settingsSection(
            title: "解压默认项与智能去层",
            footnote: "「仅当顶层不止一项时」会自动忽略 __MACOSX 与 .DS_Store；仅全量无警告无跳过成功时才移入废纸篓（选中解压与嵌套压缩包始终禁用，且绝不永久删除）。"
        ) {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Text("默认目标位置：")
                    Spacer(minLength: 8)
                    Picker("默认目标位置", selection: $settings.defaultDestinationPreference) {
                        ForEach(ExtractDestinationPreference.allCases) { pref in
                            Text(pref.displayName).tag(pref)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 230)
                }
                .frame(height: 42)

                LinglongHairline(palette: palette)

                HStack(spacing: 12) {
                    Text("创建根目录：")
                    Spacer(minLength: 8)
                    Picker("创建根目录", selection: $settings.defaultRootFolderPolicy) {
                        ForEach(RootFolderPolicy.allCases) { policy in
                            Text(policy.displayName).tag(policy)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 230)
                }
                .frame(height: 42)

                LinglongHairline(palette: palette)

                toggleRow("解压完成后在 Finder 中显示产出项", value: $settings.revealInFinderWhenDone)

                LinglongHairline(palette: palette)

                toggleRow("全部解压成功后将原压缩包移到废纸篓", value: $settings.moveArchiveToTrashAfterExtract)
            }
            .padding(.horizontal, 16)
        }
    }

    private var encodingGroup: some View {
        settingsSection(
            title: "文件名编码",
            footnote: "当自动检测无法确定旧式非 UTF-8 ZIP 压缩包的文件名编码时，将回退使用此编码，并在窗口顶部提示可随时手动切换。"
        ) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("默认回退编码：")
                    Text("兼容 GB18030 / Shift-JIS / Big5 等旧归档")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 8)
                Picker("默认回退编码", selection: $settings.defaultFallbackEncoding) {
                    ForEach(FilenameEncoding.concreteEncodings) { encoding in
                        Text(encoding.displayName).tag(encoding)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 230)
            }
            .padding(.horizontal, 16)
            .frame(height: 62)
        }
    }

    private var passwordGroup: some View {
        settingsSection(
            title: "密码管理",
            footnote: "仅清除由玲珑存入钥匙串的压缩包密码记录（按文件指纹索引）。"
        ) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("钥匙串中已保存的压缩包密码")
                    if didClearPasswords {
                        Text("已清除全部密码记录")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.copper)
                    }
                }
                Spacer(minLength: 8)
                Button(role: .destructive) {
                    passwordStore.clearAllPasswords()
                    didClearPasswords = true
                } label: {
                    Text("清除已保存的压缩包密码")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.dangerText)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.dangerText.opacity(0.45), lineWidth: 0.7)
                        )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .frame(height: 54)
        }
    }

    private var motionGroup: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsSection(title: "动态效果") {
                VStack(spacing: 0) {
                    toggleRow("减少动态效果", value: $settings.preferReducedMotion)
                    LinglongHairline(palette: palette)
                    HStack {
                        Text("系统「减少动态效果」")
                        Spacer()
                        Text(systemReduceMotion ? "已开启" : "未开启")
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(height: 42)
                }
                .padding(.horizontal, 16)
            }

            infoNote(
                title: "轻启，轻合",
                body: "常规模式：读取时滑匣在 1.8 秒内轻轻抽出再收回；解压时匣盖轻抬、文件归位，完成后匣盖落下并呈现铜色对勾。开启减少动态效果（或跟随系统开启）后，滑匣保持静止，仅保留淡入淡出与静态进度。"
            )

            WoodSlideBoxEmblem(opening: 0.35)
                .frame(width: 148, height: 114)
                .padding(.top, 4)
        }
    }

    private var updatesGroup: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsSection(title: "软件更新") {
                VStack(spacing: 0) {
                    toggleRow("自动检查更新（每天一次）", value: $settings.automaticallyCheckForUpdates)

                    LinglongHairline(palette: palette)

                    HStack {
                        Text("当前版本")
                        Spacer()
                        Text("玲珑 \(updateController.currentVersionString)")
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(height: 42)

                    LinglongHairline(palette: palette)

                    HStack {
                        Text("上次检查时间")
                        Spacer()
                        Text(Self.formatLastCheck(settings.lastUpdateCheck))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(height: 42)

                    if let skipped = settings.skippedUpdateVersion, !skipped.isEmpty {
                        LinglongHairline(palette: palette)

                        HStack(spacing: 12) {
                            Text("已跳过 \(skipped)")
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            Button("取消跳过") {
                                updateController.clearSkippedVersion()
                            }
                            .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                        }
                        .frame(height: 46)
                    }

                    LinglongHairline(palette: palette)

                    HStack {
                        Text("手动检查最新正式版")
                        Spacer()
                        Button("立即检查") {
                            updateController.checkForUpdates(userInitiated: true)
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, primary: true, compact: true))
                        .disabled(updateController.isBusyChecking)
                    }
                    .frame(height: 48)
                }
                .padding(.horizontal, 16)
            }

            infoNote(
                title: "更新来源与完整性校验",
                body: "更新来自 GitHub Releases，下载后将校验 SHA-256 完整性与代码签名。"
            )
        }
    }

    private static func formatLastCheck(_ date: Date?) -> String {
        guard let date else { return "尚未检查" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func settingsSection<Content: View>(
        title: String,
        footnote: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(.leading, 4)

            content()
                .font(.system(size: 13))
                .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.7)
                )

            if let footnote {
                Text(footnote)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineSpacing(3)
                    .padding(.horizontal, 4)
            }
        }
    }

    private func toggleRow(_ title: String, value: Binding<Bool>, isEnabled: Bool = true) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .foregroundStyle(isEnabled ? palette.textPrimary : palette.textTertiary)
            Spacer(minLength: 12)
            LinglongToggleSwitch(isOn: value, palette: palette)
                .accessibilityLabel(title)
        }
        .frame(height: 42)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
    }

    private func infoNote(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(palette.textPrimary)
            Text(body)
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)
                .lineSpacing(4)
        }
        .padding(.horizontal, 4)
    }
}

private struct SettingsWindowObserver: NSViewRepresentable {
    let onWindowAvailable: (NSWindow) -> Void

    final class ObserverView: NSView {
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

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onWindowAvailable = onWindowAvailable
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onWindowAvailable = onWindowAvailable
        nsView.reportWindowIfNeeded()
    }
}
