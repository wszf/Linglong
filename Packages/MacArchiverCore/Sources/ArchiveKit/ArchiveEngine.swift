import Foundation
import Domain
import EngineHost

public typealias ArchiveProgressHandler = @Sendable (ArchiveJobProgress) -> Void

public protocol ArchiveEngine: Sendable {
    var engineInfo: SevenZipEngineInfo { get }

    func list(url: URL, password: String?) async throws -> ArchiveListing
    func extract(
        request: ExtractRequest,
        conflictHandler: ConflictHandler?,
        progress: ArchiveProgressHandler?
    ) async throws -> ExtractResult
    func create(
        request: CreateArchiveRequest,
        progress: ArchiveProgressHandler?
    ) async throws -> URL
    func test(
        url: URL,
        listing: ArchiveListing?,
        password: String?,
        progress: ArchiveProgressHandler?
    ) async throws -> TestReport
}

public struct SevenZipEngine: ArchiveEngine, Sendable {
    public let engineInfo: SevenZipEngineInfo
    public let runner: ProcessRunner
    let listParser: TechnicalListParser
    let errorMapper: SevenZipErrorMapper

    public init(
        engineInfo: SevenZipEngineInfo,
        runner: ProcessRunner = ProcessRunner(),
        listParser: TechnicalListParser = TechnicalListParser(),
        errorMapper: SevenZipErrorMapper = SevenZipErrorMapper()
    ) {
        self.engineInfo = engineInfo
        self.runner = runner
        self.listParser = listParser
        self.errorMapper = errorMapper
    }

    public init(customExecutableURL: URL? = nil, bundle: Bundle = .main) throws {
        let info = try SevenZipLocator.locateAndVerify(
            customExecutableURL: customExecutableURL,
            bundle: bundle
        )
        self.init(engineInfo: info)
    }
}
