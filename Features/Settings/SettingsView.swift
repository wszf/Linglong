import SwiftUI
import AppKit
import Domain
import ArchiveKit

/// Scheme B · 细作 Settings window preserving every persistent Linglong setting.
struct SettingsView: View {
    private enum SectionTab: String, CaseIterable, Identifiable {
        case extraction = "解压策略"
        case encoding = "编码识别"
        case keychain = "钥匙串安全"
        case motion = "动态效果"
        case updates = "软件更新"

        var id: String { rawValue }

        var icon: LinglongIconKind {
            switch self {
            case .extraction: return .newArchive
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
    var onWindowAvailable: ((NSWindow) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var selectedSection: SectionTab = .extraction
    @State private var didClearPasswords = false

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            LinglongHairline(palette: palette, vertical: true)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    switch selectedSection {
                    case .extraction:
                        openActionGroup
                        extractionGroup
                        encodingGroup
                        passwordGroup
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.windowBackground)
        }
        .frame(width: 720, height: 520)
        .background(palette.windowBackground)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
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

    private var openActionGroup: some View {
        settingsSection(
            title: "打开压缩包",
            footnote: "在 Finder 中双击或用「打开方式」打开压缩包时生效。按住 ⌥ 打开会临时切换为另一种方式（建议按住 ⌥ 点击「打开方式 → 玲珑」或在打开时保持按住 ⌥；Finder 中 ⌥ + 双击会同时关闭所在 Finder 窗口）。从玲珑菜单「打开压缩包…」或拖入窗口始终进入浏览。"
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
