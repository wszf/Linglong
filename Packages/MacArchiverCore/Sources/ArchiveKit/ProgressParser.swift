import Foundation
import Domain

/// Incremental byte-stream parser for 7zz `-bsp1 -bb1` output.
/// Splits on both `\r` (0x0D) and `\n` (0x0A) and strips `\b` (0x08) so in-place progress updates work in real time.
public final class ProgressParser: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lastFraction: Double?
    private var lastPath: String?
    private let forceIndeterminate: Bool

    public init(forceIndeterminate: Bool = false) {
        self.forceIndeterminate = forceIndeterminate
    }

    public func feed(_ chunk: Data) -> [ArchiveJobProgress] {
        lock.lock()
        defer { lock.unlock() }

        buffer.append(chunk)
        var updates: [ArchiveJobProgress] = []

        // Split on \r (0x0D) or \n (0x0A)
        while let delimIdx = buffer.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
            let segmentData = buffer.subdata(in: 0..<delimIdx)
            buffer.removeSubrange(0...delimIdx)
            if let progress = parseSegment(segmentData) {
                updates.append(progress)
            }
        }

        return updates
    }

    public func flush() -> [ArchiveJobProgress] {
        lock.lock()
        defer { lock.unlock() }

        guard !buffer.isEmpty else { return [] }
        let segmentData = buffer
        buffer.removeAll()
        if let progress = parseSegment(segmentData) {
            return [progress]
        }
        return []
    }

    private func parseSegment(_ data: Data) -> ArchiveJobProgress? {
        guard !data.isEmpty else { return nil }
        // Remove backspace (0x08) characters that 7zz uses to erase in-place progress
        let cleanedBytes = data.filter { $0 != 0x08 }
        guard !cleanedBytes.isEmpty else { return nil }

        let text = String(decoding: cleanedBytes, as: UTF8.self)
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }

        // 1. Parse `-bb1` file action lines: "- path/to/file" or "+ path/to/file" or "T path/to/file"
        if text.hasPrefix("- ") || text.hasPrefix("+ ") || text.hasPrefix("T ") {
            let path = String(text.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            if !path.isEmpty {
                lastPath = path
                return ArchiveJobProgress(
                    fractionCompleted: forceIndeterminate ? nil : lastFraction,
                    currentPath: path,
                    statusText: nil
                )
            }
        }

        // 2. Parse `-bsp1` percentage lines: e.g. "42%", " 42% 3 - docs/readme.md", "100% 10"
        if let percentIdx = text.firstIndex(of: "%") {
            let prefix = text[..<percentIdx].trimmingCharacters(in: .whitespaces)
            // Extract trailing digits right before '%'
            let digits = prefix.reversed().prefix(while: { $0.isNumber }).reversed()
            if let pct = Int(String(digits)), (0...100).contains(pct) {
                let fraction = Double(pct) / 100.0
                let remainder = text[text.index(after: percentIdx)...].trimmingCharacters(in: .whitespaces)
                var currentPath = lastPath
                if let dashRange = remainder.range(of: " - ") {
                    let parsedPath = String(remainder[dashRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !parsedPath.isEmpty {
                        currentPath = parsedPath
                    }
                } else if let plusRange = remainder.range(of: " + ") {
                    let parsedPath = String(remainder[plusRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !parsedPath.isEmpty {
                        currentPath = parsedPath
                    }
                } else if let tRange = remainder.range(of: " T ") {
                    let parsedPath = String(remainder[tRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !parsedPath.isEmpty {
                        currentPath = parsedPath
                    }
                }

                lastFraction = fraction
                lastPath = currentPath
                return ArchiveJobProgress(
                    fractionCompleted: forceIndeterminate ? nil : fraction,
                    currentPath: currentPath,
                    statusText: forceIndeterminate ? "正在流式解压…" : nil
                )
            }
        }

        return nil
    }
}
