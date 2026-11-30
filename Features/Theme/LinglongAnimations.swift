import SwiftUI

/// Scheme B brushed copper linear progress bar (determinate or indeterminate), respecting Reduce Motion.
struct CopperProgressBar: View {
    let palette: LinglongPalette
    var progress: Double
    var indeterminate: Bool = false
    var reduceMotion: Bool = false

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(palette.hairline.opacity(0.85))
                if indeterminate {
                    Capsule()
                        .fill(palette.copper)
                        .frame(width: width * 0.30)
                        .offset(
                            x: reduceMotion
                                ? width * 0.35
                                : (width * 1.30 * AnimationCurves.clamp01(progress) - width * 0.30)
                        )
                } else {
                    Capsule()
                        .fill(palette.copper)
                        .frame(width: width * AnimationCurves.clamp01(progress))
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 5.5)
        .accessibilityLabel(indeterminate ? "正在读取" : "解压进度")
        .accessibilityValue(indeterminate ? "进行中" : "\(Int(AnimationCurves.clamp01(progress) * 100))%")
    }
}

/// Scheme B loading animation (~1.8s seamless loop): light maple slide box gently sliding open and closing
/// with a brushed copper indeterminate progress bar. Respects Reduce Motion.
struct LinglongLoadingView: View {
    let archiveName: String?
    var reduceMotion: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var startedAt = Date()

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let phase = reduceMotion ? 0.25 : (elapsed.truncatingRemainder(dividingBy: 1.8) / 1.8)
            let wave = (1 - cos(phase * 2 * .pi)) / 2

            VStack(spacing: 10) {
                WoodSlideBoxEmblem(
                    opening: reduceMotion ? 0.30 : AnimationCurves.loadingDrawerOpening(phase: phase, amplitude: 0.68),
                    handleLight: reduceMotion ? 0.2 : wave
                )
                .frame(width: 154, height: 122)

                Text("正在读取")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                if let archiveName, !archiveName.isEmpty {
                    Text(archiveName)
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 360)
                } else {
                    Text("正在读取压缩包…")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                }

                CopperProgressBar(
                    palette: palette,
                    progress: phase,
                    indeterminate: true,
                    reduceMotion: reduceMotion
                )
                .frame(width: 204)
                .padding(.top, 8)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.windowBackground)
        }
        .onAppear {
            startedAt = Date()
        }
    }
}

/// Scheme B Extraction Animation 2:
/// - In progress: maple lid lifts gently, restrained ivory file sheets rise & settle into place.
/// - On completion (~0.75s): maple lid lowers flush onto the box as the drawer closes quietly.
/// - Reduce Motion: static maple box with no cyclic motion.
struct LinglongExtractionEmblem: View {
    let progress: Double?
    let isComplete: Bool
    let isPaused: Bool
    let reduceMotion: Bool

    @State private var startedAt = Date()
    @State private var completedAt: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || (isPaused && !isComplete))) { context in
            frameEmblem(at: context.date)
        }
        .onAppear {
            startedAt = Date()
            if isComplete {
                completedAt = Date()
            }
        }
        .onChange(of: isComplete) { _, nowComplete in
            if nowComplete {
                completedAt = Date()
            } else {
                completedAt = nil
                startedAt = Date()
            }
        }
    }

    private func frameEmblem(at date: Date) -> WoodSlideBoxEmblem {
        let elapsed = max(0, date.timeIntervalSince(startedAt))
        let completionRatio: Double = {
            guard isComplete else { return 0 }
            if reduceMotion { return 1 }
            guard let completedAt else { return 0 }
            return AnimationCurves.clamp01(date.timeIntervalSince(completedAt) / 0.72)
        }()

        let clampedProgress = AnimationCurves.clamp01(progress ?? 0.40)

        let lidLift: Double
        let opening: Double
        let settlePhase: Double
        let showFiles: Bool

        if reduceMotion {
            lidLift = 0
            opening = isComplete ? 0.04 : 0.28
            settlePhase = 0
            showFiles = false
        } else if isComplete {
            let eased = AnimationCurves.easeOutCubic(completionRatio)
            lidLift = 0.80 * (1 - eased)
            opening = 0.48 * (1 - eased) + 0.03
            settlePhase = 0.85
            showFiles = completionRatio < 0.28
        } else {
            let intro = AnimationCurves.easeOutCubic(min(1, elapsed / 0.32))
            let gentleBreath = isPaused ? 0 : sin(elapsed * 2.4) * 0.06
            lidLift = (0.76 + gentleBreath) * intro
            opening = (0.30 + clampedProgress * 0.22) * intro
            settlePhase = isPaused ? 0.45 : (elapsed.truncatingRemainder(dividingBy: 1.45) / 1.45)
            showFiles = intro > 0.25
        }

        return WoodSlideBoxEmblem(
            opening: opening,
            handleLight: isComplete ? (1 - completionRatio) * 0.35 : 0.35,
            lidLift: lidLift,
            fileSettlePhase: settlePhase,
            showSettlingFiles: showFiles
        )
    }
}
