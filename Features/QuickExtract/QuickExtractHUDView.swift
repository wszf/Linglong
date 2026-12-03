import SwiftUI
import Observation

/// Observable presentation model for the compact Quick Extract HUD panel.
@MainActor
@Observable
final class QuickExtractHUDModel {
    var currentArchiveName: String = ""
    var currentIndex: Int = 1
    var totalCount: Int = 1
    var fractionCompleted: Double? = 0
    var currentPath: String? = nil
    var statusText: String = "正在读取…"
    var fallbackNoticeText: String? = nil
    var isPausedForPassword: Bool = false
    var isShowingCompletion: Bool = false
    var completedAt: Date? = nil
    var completionSucceededCount: Int = 0
    var completionDidFallbackToDownloads: Bool = false

    func resetForActiveItem(
        archiveName: String,
        index: Int,
        total: Int
    ) {
        currentArchiveName = archiveName
        currentIndex = index
        totalCount = max(1, total)
        fractionCompleted = 0
        currentPath = nil
        statusText = "正在读取…"
        fallbackNoticeText = nil
        isPausedForPassword = false
        isShowingCompletion = false
        completedAt = nil
    }

    func enterCompletion(succeededCount: Int, didFallbackToDownloads: Bool) {
        fractionCompleted = 1.0
        isPausedForPassword = false
        completionSucceededCount = succeededCount
        completionDidFallbackToDownloads = didFallbackToDownloads
        completedAt = Date()
        isShowingCompletion = true
    }

    var completionTitle: String {
        if completionSucceededCount > 1 {
            return "已解压 \(completionSucceededCount) 个压缩包"
        }
        return "解压完成"
    }

    var isFallbackNoticeActive: Bool {
        if isShowingCompletion {
            return completionDidFallbackToDownloads
        }
        return fallbackNoticeText != nil
    }

    var subtitleText: String {
        if isShowingCompletion {
            if completionDidFallbackToDownloads {
                return "原目录不可写，已解压至「下载」"
            }
            if completionSucceededCount > 1 {
                return "已完成全部解压"
            }
            return currentArchiveName
        }

        if isPausedForPassword {
            if totalCount > 1 {
                return "第 \(currentIndex)/\(totalCount) 个 · 等待输入密码…"
            }
            return "等待输入密码…"
        }

        if let fallbackNoticeText {
            if totalCount > 1 {
                return "第 \(currentIndex)/\(totalCount) 个 · \(fallbackNoticeText)"
            }
            return fallbackNoticeText
        }

        let detail = (currentPath?.isEmpty == false ? currentPath : nil) ?? statusText
        if totalCount > 1 {
            if !detail.isEmpty {
                return "第 \(currentIndex)/\(totalCount) 个 · \(detail)"
            }
            return "第 \(currentIndex)/\(totalCount) 个"
        }
        return detail.isEmpty ? "正在解压…" : detail
    }
}

/// Compact Scheme B · 细作 HUD card hosted inside `QuickExtractHUDPanel` (no SwiftUI Window scene).
struct QuickExtractHUDView: View {
    @Bindable var model: QuickExtractHUDModel
    let settings: AppSettingsStore
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var streamStartedAt = Date()

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    private var effectiveReduceMotion: Bool {
        systemReduceMotion || settings.preferReducedMotion
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            LinglongExtractionEmblem(
                progress: model.fractionCompleted,
                isComplete: model.isShowingCompletion,
                isPaused: model.isPausedForPassword,
                reduceMotion: effectiveReduceMotion,
                completedAt: model.completedAt,
                detail: false
            )
            .frame(width: 58, height: 48)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 7) {
                headerRow
                progressRow
                footerRow
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 360, height: 110)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.cardSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(palette.glassBorder, lineWidth: 0.75)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(colorScheme == .dark ? 0.07 : 0.45), lineWidth: 0.6)
                .padding(0.6)
        )
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
        .animation(
            effectiveReduceMotion ? .easeInOut(duration: 0.16) : .easeOut(duration: 0.22),
            value: model.isShowingCompletion
        )
        .onAppear {
            streamStartedAt = Date()
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            if model.isShowingCompletion {
                HStack(spacing: 6) {
                    LinglongIconView(kind: .success, size: 15, color: palette.copper)
                    Text(model.completionTitle)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                }
            } else {
                Text(model.currentArchiveName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            if !model.isShowingCompletion {
                Button("取消") {
                    onCancel()
                }
                .buttonStyle(QuickExtractCancelButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("取消解压")
            }
        }
    }

    @ViewBuilder
    private var progressRow: some View {
        if model.isShowingCompletion {
            CopperProgressBar(
                palette: palette,
                progress: 1.0,
                indeterminate: false,
                reduceMotion: effectiveReduceMotion
            )
        } else if let fraction = model.fractionCompleted {
            CopperProgressBar(
                palette: palette,
                progress: fraction,
                indeterminate: false,
                reduceMotion: effectiveReduceMotion
            )
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: effectiveReduceMotion || model.isPausedForPassword)) { context in
                let elapsed = max(0, context.date.timeIntervalSince(streamStartedAt))
                let phase = effectiveReduceMotion ? 0.35 : (elapsed.truncatingRemainder(dividingBy: 1.6) / 1.6)
                CopperProgressBar(
                    palette: palette,
                    progress: phase,
                    indeterminate: true,
                    reduceMotion: effectiveReduceMotion
                )
            }
        }
    }

    private var footerRow: some View {
        HStack(alignment: .center, spacing: 6) {
            Text(model.subtitleText)
                .font(.system(size: 11.5))
                .foregroundStyle(model.isFallbackNoticeActive ? palette.warningText : palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            if !model.isShowingCompletion, let fraction = model.fractionCompleted {
                Text("\(Int(AnimationCurves.clamp01(fraction) * 100))%")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(palette.textTertiary)
            }
        }
    }
}

private struct QuickExtractCancelButtonStyle: ButtonStyle {
    let palette: LinglongPalette

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(palette.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(palette.elevatedSurface)
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.black.opacity(0.08))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(palette.glassBorder, lineWidth: 0.65)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
