import Foundation
import Darwin

/// Tracks active child process PIDs so they can be cleanly reaped on cancellation or app quit.
public final class ProcessRegistry: @unchecked Sendable {
    public static let shared = ProcessRegistry()

    private let lock = NSLock()
    private var activePIDs: Set<pid_t> = []

    private init() {}

    public func register(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.lock()
        activePIDs.insert(pid)
        lock.unlock()
    }

    public func unregister(_ pid: pid_t) {
        guard pid > 0 else { return }
        lock.lock()
        activePIDs.remove(pid)
        lock.unlock()
    }

    public var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return activePIDs.count
    }

    /// Terminate a specific PID using SIGTERM, then SIGKILL after a short grace period.
    /// Per PLAN.md §2.4, sends signals directly to `pid` (never `kill(-pid)`).
    public static func terminatePID(_ pid: pid_t, graceNanoseconds: UInt64 = 400_000_000) {
        guard pid > 0 else { return }
        _ = Darwin.kill(pid, SIGTERM)

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .nanoseconds(Int(graceNanoseconds))) {
            // Check if process still exists (kill(pid, 0) == 0)
            if Darwin.kill(pid, 0) == 0 {
                _ = Darwin.kill(pid, SIGKILL)
            }
        }
    }

    /// Synchronously reap all tracked child processes (used on `applicationWillTerminate`).
    public func terminateAllAndWait(timeoutSeconds: Double = 1.0) {
        lock.lock()
        let pids = Array(activePIDs)
        lock.unlock()

        guard !pids.isEmpty else { return }

        for pid in pids {
            _ = Darwin.kill(pid, SIGTERM)
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            let remaining = pids.filter { Darwin.kill($0, 0) == 0 }
            if remaining.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.05)
        }

        for pid in pids where Darwin.kill(pid, 0) == 0 {
            _ = Darwin.kill(pid, SIGKILL)
        }

        lock.lock()
        for pid in pids {
            activePIDs.remove(pid)
        }
        lock.unlock()
    }
}
