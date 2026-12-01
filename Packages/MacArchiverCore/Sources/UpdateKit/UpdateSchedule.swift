import Foundation

/// Pure scheduling rules for periodic automatic update checks.
public enum UpdateSchedule {
    public static let defaultInterval: TimeInterval = 86_400

    /// Returns `true` when no check has occurred yet, when the clock moved backwards (`now < lastCheck`),
    /// or when at least `interval` seconds have elapsed since `lastCheck`.
    public static func isCheckDue(
        lastCheck: Date?,
        now: Date,
        interval: TimeInterval = defaultInterval
    ) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        if elapsed < 0 {
            return true
        }
        return elapsed >= interval
    }
}
