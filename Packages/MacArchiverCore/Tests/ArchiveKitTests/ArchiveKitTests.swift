import Foundation
import Testing
@testable import ArchiveKit
@testable import EngineHost
@testable import Domain

@Suite("ArchiveKit Smoke Tests")
struct ArchiveKitTests {
    static func officialSevenZipURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Helpers/7zz")
    }

    @Test("SevenZipEngine initializes with official Helpers/7zz")
    func engineInitialization() throws {
        let engine = try SevenZipEngine(customExecutableURL: Self.officialSevenZipURL())
        #expect(engine.engineInfo.hasFullRarDecoders)
    }
}
