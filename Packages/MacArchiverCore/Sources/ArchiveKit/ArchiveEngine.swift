import Foundation
import Domain
import EngineHost

public typealias ArchiveProgressHandler = @Sendable (ArchiveJobProgress) -> Void

public protocol ArchiveEngine: Sendable {
    var engineInfo: SevenZipEngineInfo { get }
}

public struct SevenZipEngine: ArchiveEngine, Sendable {
    public let engineInfo: SevenZipEngineInfo
    public let runner: ProcessRunner

    public init(engineInfo: SevenZipEngineInfo, runner: ProcessRunner = ProcessRunner()) {
        self.engineInfo = engineInfo
        self.runner = runner
    }

    public init(customExecutableURL: URL? = nil, bundle: Bundle = .main) throws {
        let info = try SevenZipLocator.locateAndVerify(
            customExecutableURL: customExecutableURL,
            bundle: bundle
        )
        self.init(engineInfo: info)
    }
}
