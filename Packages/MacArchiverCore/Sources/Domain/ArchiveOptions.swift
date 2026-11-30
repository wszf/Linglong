import Foundation

public enum OverwritePolicy: String, CaseIterable, Sendable, Codable, Identifiable {
    case ask
    case skip
    case overwriteAll
    case autoRename

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ask: return "询问"
        case .skip: return "跳过已有文件"
        case .overwriteAll: return "全部替换"
        case .autoRename: return "自动改名"
        }
    }
}

public enum CreateArchiveFormat: String, CaseIterable, Sendable, Codable, Identifiable {
    case zip
    case sevenZ

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .zip: return "zip"
        case .sevenZ: return "7z"
        }
    }

    public var sevenZipTypeFlag: String {
        switch self {
        case .zip: return "-tzip"
        case .sevenZ: return "-t7z"
        }
    }

    public var displayName: String {
        switch self {
        case .zip: return "ZIP (.zip)"
        case .sevenZ: return "7-Zip (.7z)"
        }
    }
}

public enum CompressionLevel: Int, CaseIterable, Sendable, Codable, Identifiable {
    case fastest = 1
    case fast = 3
    case normal = 5
    case maximum = 7
    case ultra = 9

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .fastest: return "最快 (-mx1)"
        case .fast: return "快 (-mx3)"
        case .normal: return "标准 (-mx5)"
        case .maximum: return "最大 (-mx7)"
        case .ultra: return "极限 (-mx9)"
        }
    }
}

public struct CreateArchiveOptions: Sendable, Equatable {
    public let format: CreateArchiveFormat
    public let level: CompressionLevel
    public let password: String?
    /// For 7z with password, encrypt archive headers (`-mhe=on`). Defaults to true.
    public let encryptHeaders: Bool
    /// Store symbolic links as links (`-snl`). Defaults to true.
    public let storeSymbolicLinks: Bool

    public init(
        format: CreateArchiveFormat = .zip,
        level: CompressionLevel = .normal,
        password: String? = nil,
        encryptHeaders: Bool = true,
        storeSymbolicLinks: Bool = true
    ) {
        self.format = format
        self.level = level
        self.password = password?.isEmpty == true ? nil : password
        self.encryptHeaders = encryptHeaders
        self.storeSymbolicLinks = storeSymbolicLinks
    }
}

public struct ExtractResult: Sendable, Equatable {
    public let destinationURL: URL
    public let extractedItemCount: Int
    public let skippedItemCount: Int
    public let extractedRootURLs: [URL]
    public let warnings: [String]

    public init(
        destinationURL: URL,
        extractedItemCount: Int,
        skippedItemCount: Int = 0,
        extractedRootURLs: [URL] = [],
        warnings: [String] = []
    ) {
        self.destinationURL = destinationURL
        self.extractedItemCount = extractedItemCount
        self.skippedItemCount = skippedItemCount
        self.extractedRootURLs = extractedRootURLs
        self.warnings = warnings
    }
}

public struct TestReport: Sendable, Equatable {
    public let archiveURL: URL
    public let passed: Bool
    public let failedEntries: [String]
    public let firstError: String?
    public let warnings: [String]
    public let testedInnerTar: Bool

    public init(
        archiveURL: URL,
        passed: Bool,
        failedEntries: [String] = [],
        firstError: String? = nil,
        warnings: [String] = [],
        testedInnerTar: Bool = false
    ) {
        self.archiveURL = archiveURL
        self.passed = passed
        self.failedEntries = failedEntries
        self.firstError = firstError
        self.warnings = warnings
        self.testedInnerTar = testedInnerTar
    }
}
