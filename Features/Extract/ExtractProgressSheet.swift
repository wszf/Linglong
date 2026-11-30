import SwiftUI
import Domain
import ArchiveKit

struct ExtractProgressSheet: View {
    @Bindable var viewModel: ExtractViewModel
    let archiveName: String
    var completedResult: ExtractResult? = nil
    var completedAt: Date? = nil
    var reduceMotion: Bool = false
    var onRevealInFinder: (() -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var streamStartedAt = Date()

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    private var isComplete: Bool {
        completedResult != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                LinglongExtractionEmblem(
                    progress: viewModel.progress.fractionCompleted,
                    isComplete: isComplete,
                    isPaused: viewModel.pendingConflict != nil,
                    reduceMotion: reduceMotion,
                    completedAt: completedAt
                )
                .frame(width: 118, height: 100)

                VStack(alignment: .leading, spacing: 6) {
                    if let result = completedResult {
                        HStack(spacing: 8) {
                            LinglongIconView(kind: .success, size: 22, color: palette.copper)
                            Text("解压完成")
                                .font(.system(size: 16.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                        }
                        .transition(.opacity)

                        Text(completionSubtitle(for: result))
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                    } else {
                        Text("正在解压：\(archiveName)")
                            .font(.system(size: 15.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "准备解压…")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text("目标：\(viewModel.destinationURL.path)")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !isComplete {
                if let fraction = viewModel.progress.fractionCompleted {
                    VStack(alignment: .leading, spacing: 7) {
                        CopperProgressBar(
                            palette: palette,
                            progress: fraction,
                            indeterminate: false,
                            reduceMotion: reduceMotion
                        )
                        HStack {
                            Text("\(Int(AnimationCurves.clamp01(fraction) * 100))%")
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                            Spacer()
                            if let status = viewModel.progress.statusText, !status.isEmpty {
                                Text(status)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                } else {
                    // Indeterminate copper progress bar for streaming compressed tar pipelines
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || viewModel.pendingConflict != nil)) { context in
                        let elapsed = max(0, context.date.timeIntervalSince(streamStartedAt))
                        let phase = reduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.6) / 1.6)
                        VStack(alignment: .leading, spacing: 7) {
                            CopperProgressBar(
                                palette: palette,
                                progress: phase,
                                indeterminate: true,
                                reduceMotion: reduceMotion
                            )
                            Text(viewModel.progress.statusText ?? "正在流式解压…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                if let pending = viewModel.pendingConflict {
                    LinglongHairline(palette: palette)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 7) {
                            LinglongIconView(kind: .warning, size: 15, color: palette.warningText)
                            Text("目标位置已存在同名文件")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.warningText)
                        }

                        Text(pending.conflict.relativePath)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(2)

                        LinglongCheckbox(
                            isOn: $viewModel.applyConflictToAll,
                            title: "应用到后续全部冲突",
                            palette: palette
                        )

                        HStack(spacing: 8) {
                            Button("跳过") {
                                viewModel.resolveConflict(action: .skip)
                            }
                            .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))

                            Button("自动改名") {
                                viewModel.resolveConflict(action: .autoRename)
                            }
                            .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))

                            Button("替换") {
                                viewModel.resolveConflict(action: .overwrite)
                            }
                            .buttonStyle(LinglongButtonStyle(palette: palette, primary: true, compact: true))
                        }
                    }
                    .padding(12)
                    .background(palette.warningWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(palette.copper.opacity(0.35), lineWidth: 0.65)
                    )
                }

                HStack {
                    Spacer()
                    Button("取消") {
                        if viewModel.isExtracting {
                            viewModel.cancelExtraction()
                        } else {
                            onClose?()
                        }
                    }
                    .buttonStyle(LinglongButtonStyle(palette: palette))
                    .keyboardShortcut(.cancelAction)
                }
            } else {
                HStack(spacing: 10) {
                    Spacer()
                    if let onRevealInFinder {
                        Button("在 Finder 中显示") {
                            onRevealInFinder()
                            onClose?()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, primary: true, compact: true))
                    }
                    if let onClose {
                        Button("完成") {
                            onClose()
                        }
                        .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(palette.windowBackground)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
        .animation(reduceMotion ? .easeInOut(duration: 0.18) : .easeOut(duration: 0.25), value: isComplete)
        .onAppear {
            streamStartedAt = Date()
        }
    }

    private func completionSubtitle(for result: ExtractResult) -> String {
        if result.skippedItemCount > 0 {
            return "已解压 \(result.extractedItemCount) 个项目，跳过 \(result.skippedItemCount) 个"
        }
        return "已解压 \(result.extractedItemCount) 个项目"
    }
}
