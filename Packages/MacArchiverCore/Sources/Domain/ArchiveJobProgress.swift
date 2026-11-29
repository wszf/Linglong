import Foundation

public struct ArchiveJobProgress: Sendable, Equatable {
    /// 0.0...1.0 when deterministic progress is available; nil for indeterminate progress (e.g. compressed tar stream).
    public let fractionCompleted: Double?
    public let currentPath: String?
    public let processedBytes: UInt64?
    public let statusText: String?

    public var isIndeterminate: Bool {
        fractionCompleted == nil
    }

    public init(
        fractionCompleted: Double? = nil,
        currentPath: String? = nil,
        processedBytes: UInt64? = nil,
        statusText: String? = nil
    ) {
        if let f = fractionCompleted {
            self.fractionCompleted = min(max(f, 0.0), 1.0)
        } else {
            self.fractionCompleted = nil
        }
        self.currentPath = currentPath
        self.processedBytes = processedBytes
        self.statusText = statusText
    }

    public static func indeterminate(statusText: String? = nil, currentPath: String? = nil) -> ArchiveJobProgress {
        ArchiveJobProgress(fractionCompleted: nil, currentPath: currentPath, statusText: statusText)
    }
}
