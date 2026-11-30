import Foundation

/// Deterministic easing & timing curves for Scheme B loading and extraction animations.
enum AnimationCurves {
    static func clamp01(_ x: Double) -> Double {
        min(max(x, 0.0), 1.0)
    }

    static func easeInOutCubic(_ t: Double) -> Double {
        let x = clamp01(t)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    static func easeOutCubic(_ t: Double) -> Double {
        let x = clamp01(t)
        return 1 - pow(1 - x, 3)
    }

    static func easeOutQuart(_ t: Double) -> Double {
        let x = clamp01(t)
        return 1 - pow(1 - x, 4)
    }

    static func easeInOutSine(_ t: Double) -> Double {
        let x = clamp01(t)
        return -(cos(.pi * x) - 1) / 2
    }

    /// Periodic drawer position with zero velocity at seam and full extension.
    static func loadingDrawerOpening(phase: Double, amplitude: Double = 0.68) -> Double {
        0.06 + (1 - cos(phase * 2 * .pi)) * 0.5 * clamp01(amplitude)
    }
}
