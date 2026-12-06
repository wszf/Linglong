import SwiftUI
import UpdateKit

/// Scheme B · 细作 Software Update window view covering every `UpdateController.Phase`.
struct UpdateView: View {
    let controller: UpdateController

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var indeterminateStart = Date()

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    private var reduceMotion: Bool {
        controller.settings.preferReducedMotion || systemReduceMotion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch controller.phase {
            case .idle, .checking:
                checkingView
            case .upToDate:
                upToDateView
            case .available(let candidate):
                availableView(candidate)
            case .downloading(let candidate, let progress):
                downloadingView(candidate: candidate, progress: progress)
            case .verifying(let candidate):
                verifyingView(candidate: candidate)
            case .readyToInstall(let prepared):
                readyToInstallView(prepared)
            case .manualInstallRequired(let prepared, let reason):
                manualInstallView(prepared: prepared, reason: reason)
            case .installing:
                installingView
            case .failed(let error, let releasePageURL):
                failedView(error: error, releasePageURL: releasePageURL)
            }
        }
        .padding(22)
        .frame(width: 520, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.windowBackground)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
        .onAppear {
            indeterminateStart = Date()
        }
    }

    // MARK: - Header helper

    private func headerRow(
        title: String,
        subtitle: String? = nil,
        badgeKind: LinglongIconKind? = nil,
        badgeColor: Color? = nil
    ) -> some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                WoodSlideBoxEmblem(opening: 0.28)
                    .frame(width: 68, height: 54)

                if let badgeKind {
                    LinglongIconView(
                        kind: badgeKind,
                        size: 16,
                        color: badgeColor ?? palette.copper
                    )
                    .padding(4)
                    .background(palette.elevatedSurface, in: Circle())
                    .overlay(Circle().strokeBorder(palette.hairline, lineWidth: 0.7))
                    .offset(x: 4, y: 2)
                }
            }
            .frame(width: 72, height: 56)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - States

    private var checkingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "正在检查更新…",
                subtitle: "正在连接 GitHub Releases 获取最新版本信息"
            )

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(indeterminateStart))
                let phase = reduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.5) / 1.5)
                CopperProgressBar(
                    palette: palette,
                    progress: phase,
                    indeterminate: true,
                    reduceMotion: reduceMotion
                )
            }

            HStack {
                Spacer()
                Button("取消") {
                    controller.closeUpdateWindow()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var upToDateView: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "玲珑 \(controller.currentVersionString) 已是最新版本",
                subtitle: "当前已是 GitHub Releases 上的最新正式版本。",
                badgeKind: .success,
                badgeColor: palette.copper
            )

            HStack {
                Spacer()
                Button("好") {
                    controller.closeUpdateWindow()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func availableView(_ candidate: UpdateCandidate) -> some View {
        let subtitle: String = {
            if let publishedAt = candidate.publishedAt {
                return "当前版本 \(controller.currentVersionString) · 发布于 \(Self.formatDate(publishedAt))"
            }
            return "当前版本 \(controller.currentVersionString)"
        }()

        return VStack(alignment: .leading, spacing: 14) {
            headerRow(
                title: "玲珑 \(candidate.version.description) 可用",
                subtitle: subtitle,
                badgeKind: .update,
                badgeColor: palette.copper
            )

            ReleaseNotesScrollView(
                markdown: candidate.notes,
                palette: palette
            )
            .frame(height: 220)

            HStack(spacing: 10) {
                Button("跳过此版本") {
                    controller.skipThisVersion()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))

                Spacer(minLength: 8)

                Button("稍后提醒") {
                    controller.remindLater()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)

                Button("下载并安装") {
                    controller.downloadAndInstall()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }

            LinglongHairline(palette: palette)

            Text("下载后将校验 SHA-256 完整性与代码签名")
                .font(.system(size: 11))
                .foregroundStyle(palette.textTertiary)
        }
    }

    private func downloadingView(candidate: UpdateCandidate, progress: DownloadProgress) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "正在下载 玲珑 \(candidate.version.description)",
                subtitle: candidate.zipAsset.name
            )

            VStack(alignment: .leading, spacing: 7) {
                if let fraction = progress.fractionCompleted {
                    CopperProgressBar(
                        palette: palette,
                        progress: fraction,
                        indeterminate: false,
                        reduceMotion: reduceMotion
                    )
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                        let elapsed = max(0, context.date.timeIntervalSince(indeterminateStart))
                        let phase = reduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.5) / 1.5)
                        CopperProgressBar(
                            palette: palette,
                            progress: phase,
                            indeterminate: true,
                            reduceMotion: reduceMotion
                        )
                    }
                }

                HStack {
                    Text(Self.formatDownloadBytes(progress))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    if let fraction = progress.fractionCompleted {
                        Text("\(Int(AnimationCurves.clamp01(fraction) * 100))%")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                }
            }

            HStack {
                Spacer()
                Button("取消") {
                    controller.cancelDownload()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func verifyingView(candidate: UpdateCandidate) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "正在校验…",
                subtitle: "正在校验 玲珑 \(candidate.version.description) 的 SHA-256 完整性、应用包结构与代码签名"
            )

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(indeterminateStart))
                let phase = reduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.5) / 1.5)
                CopperProgressBar(
                    palette: palette,
                    progress: phase,
                    indeterminate: true,
                    reduceMotion: reduceMotion
                )
            }

            HStack {
                Spacer()
                Button("取消") {
                    controller.cancelDownload()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func readyToInstallView(_ prepared: PreparedUpdate) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow(
                title: "新版本已下载并通过校验",
                subtitle: "玲珑 \(prepared.candidate.version.description) 已准备就绪，重新启动后将自动替换并打开。",
                badgeKind: .success,
                badgeColor: palette.copper
            )

            Text("更新后首次读取已保存的密码时，系统可能会再次请求钥匙串授权")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.copperWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.copper.opacity(0.28), lineWidth: 0.65)
                )

            HStack(spacing: 10) {
                Spacer()
                Button("稍后安装") {
                    controller.closeUpdateWindow()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)

                Button("重新启动并安装") {
                    controller.relaunchToInstall()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func manualInstallView(prepared: PreparedUpdate, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow(
                title: "新版本已下载并通过校验",
                subtitle: "当前应用所在目录不可写入（\(reason)），无法自动替换。请在 Finder 中将已校验的新版本拖入「应用程序」文件夹手动覆盖。",
                badgeKind: .warning,
                badgeColor: palette.warningText
            )

            HStack(spacing: 10) {
                Spacer()
                Button("关闭") {
                    controller.closeUpdateWindow()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)

                Button("在 Finder 中显示下载的新版本") {
                    controller.revealPreparedInFinder(prepared)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var installingView: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "正在准备安装更新…",
                subtitle: "玲珑即将退出并自动替换为新版本。"
            )

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(indeterminateStart))
                let phase = reduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.5) / 1.5)
                CopperProgressBar(
                    palette: palette,
                    progress: phase,
                    indeterminate: true,
                    reduceMotion: reduceMotion
                )
            }
        }
    }

    private func failedView(error: UpdateError, releasePageURL: URL?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow(
                title: "检查或安装更新失败",
                subtitle: error.errorDescription ?? error.localizedDescription,
                badgeKind: .failure,
                badgeColor: palette.dangerText
            )

            HStack(spacing: 10) {
                Button("在浏览器中打开发布页") {
                    controller.openReleasePage(url: releasePageURL)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))

                Spacer(minLength: 8)

                Button("关闭") {
                    controller.closeUpdateWindow()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)

                Button("重试") {
                    controller.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: - Formatting helpers

    private static func formatDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func formatDownloadBytes(_ progress: DownloadProgress) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let written = formatter.string(fromByteCount: progress.bytesWritten)
        if let total = progress.totalBytes {
            let totalStr = formatter.string(fromByteCount: total)
            return "\(written) / \(totalStr)"
        }
        return "已下载 \(written)"
    }
}

private struct ReleaseNotesScrollView: View {
    let markdown: String
    let palette: LinglongPalette

    private var blocks: [ReleaseNotesBlock] {
        ReleaseNotesParser.parse(markdown)
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                if blocks.isEmpty {
                    Text("此版本未附带更新说明。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                } else {
                    ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                        blockView(block)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .background(palette.cardSurface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.7)
        )
    }

    @ViewBuilder
    private func blockView(_ block: ReleaseNotesBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            inlineMarkdownText(text)
                .font(.system(size: level <= 2 ? 13.5 : 12.5, weight: .semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(.top, level <= 2 ? 4 : 2)
        case .bullet(let text):
            HStack(alignment: .top, spacing: 7) {
                Circle()
                    .fill(palette.copper)
                    .frame(width: 4.5, height: 4.5)
                    .padding(.top, 6)
                inlineMarkdownText(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textPrimary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .codeBlock(_, let code):
            Text(code)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.windowBackgroundSecondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.6)
                )
        case .paragraph(let text):
            inlineMarkdownText(text)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.textSecondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        if let attributed = try? AttributedString(markdown: source, options: options) {
            return Text(attributed)
        }
        return Text(source)
    }
}
