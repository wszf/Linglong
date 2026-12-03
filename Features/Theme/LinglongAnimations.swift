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
/// - On completion (~0.70s): maple lid lowers flush onto the box (`lidLift == 0`) as the drawer closes completely (`opening == 0`).
/// - Reduce Motion: static maple box with no cyclic motion; lid and drawer flush immediately on completion.
struct LinglongExtractionEmblem: View {
    /// Minimum duration the in-progress file-settling phase is shown before switching to completion (full motion).
    static let minimumActiveDuration: TimeInterval = 0.88
    /// Duration for the maple lid to lower flush onto the box and the drawer to close completely.
    static let closeDuration: TimeInterval = 0.70
    /// Resting hold after the lid is completely flush before the progress sheet auto-dismisses.
    static let completionRestDuration: TimeInterval = 0.60
    /// Total completion display time covering lid close and resting hold.
    static let completionDisplayDuration: TimeInterval = closeDuration + completionRestDuration
    /// Auto-dismiss delay when Reduce Motion is enabled.
    static let reducedMotionDismissDuration: TimeInterval = 0.65

    let progress: Double?
    let isComplete: Bool
    let isPaused: Bool
    let reduceMotion: Bool
    var completedAt: Date? = nil
    var detail: Bool = true

    @State private var startedAt = Date()
    @State private var fallbackCompletedAt: Date?

    init(
        progress: Double?,
        isComplete: Bool,
        isPaused: Bool,
        reduceMotion: Bool,
        completedAt: Date? = nil,
        detail: Bool = true
    ) {
        self.progress = progress
        self.isComplete = isComplete
        self.isPaused = isPaused
        self.reduceMotion = reduceMotion
        self.completedAt = completedAt
        self.detail = detail
        self._fallbackCompletedAt = State(initialValue: isComplete ? (completedAt ?? Date()) : nil)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || (isPaused && !isComplete))) { context in
            frameEmblem(at: context.date)
        }
        .onAppear {
            startedAt = Date()
            if isComplete {
                fallbackCompletedAt = completedAt ?? fallbackCompletedAt ?? Date()
            } else {
                fallbackCompletedAt = nil
            }
        }
        .onChange(of: isComplete, initial: true) { _, nowComplete in
            if nowComplete {
                fallbackCompletedAt = completedAt ?? fallbackCompletedAt ?? Date()
            } else {
                fallbackCompletedAt = nil
                startedAt = Date()
            }
        }
    }

    private func frameEmblem(at date: Date) -> WoodSlideBoxEmblem {
        let elapsed = max(0, date.timeIntervalSince(startedAt))
        let completionRatio: Double = {
            guard isComplete else { return 0 }
            if reduceMotion { return 1 }
            // Never stall with the lid lifted if no completion timestamp was captured yet.
            guard let resolvedCompletedAt = completedAt ?? fallbackCompletedAt else { return 1 }
            return AnimationCurves.clamp01(date.timeIntervalSince(resolvedCompletedAt) / Self.closeDuration)
        }()

        let clampedProgress = AnimationCurves.clamp01(progress ?? 0.40)

        let lidLift: Double
        let opening: Double
        let settlePhase: Double
        let showFiles: Bool

        if reduceMotion {
            lidLift = 0
            opening = isComplete ? 0 : 0.28
            settlePhase = 0
            showFiles = false
        } else if isComplete {
            let eased = AnimationCurves.easeOutCubic(completionRatio)
            lidLift = 0.80 * (1 - eased)
            opening = 0.44 * (1 - eased)
            settlePhase = 0.88
            showFiles = completionRatio < 0.22
        } else {
            let intro = AnimationCurves.easeOutCubic(min(1, elapsed / 0.24))
            let gentleBreath = isPaused ? 0 : sin(elapsed * 2.4) * 0.05
            lidLift = (0.78 + gentleBreath) * intro
            opening = (0.30 + clampedProgress * 0.16) * intro
            settlePhase = isPaused ? 0.45 : (elapsed.truncatingRemainder(dividingBy: 0.90) / 0.90)
            showFiles = intro > 0.20
        }

        return WoodSlideBoxEmblem(
            opening: opening,
            handleLight: isComplete ? (1 - completionRatio) * 0.35 : 0.35,
            lidLift: lidLift,
            fileSettlePhase: settlePhase,
            showSettlingFiles: showFiles,
            detail: detail
        )
    }
}
