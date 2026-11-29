import Foundation
import Testing
@testable import ArchiveKit
@testable import Domain

@Suite("ProgressParser Unit Tests")
struct ProgressParserTests {
    @Test("Parses carriage-return and backspace in-place progress updates split across chunks")
    func parsesCarriageReturnChunks() {
        let parser = ProgressParser(forceIndeterminate: false)

        let chunk1 = Data(" 12% 1 - docs/read".utf8)
        let chunk2 = Data("me.md\r\u{08}\u{08} 55% 2 - docs/sub/notes.txt\r100%\n".utf8)

        let updates1 = parser.feed(chunk1)
        #expect(updates1.isEmpty)

        let updates2 = parser.feed(chunk2) + parser.flush()
        #expect(updates2.count == 3)
        #expect(updates2[0].fractionCompleted == 0.12)
        #expect(updates2[0].currentPath == "docs/readme.md")
        #expect(updates2[1].fractionCompleted == 0.55)
        #expect(updates2[1].currentPath == "docs/sub/notes.txt")
        #expect(updates2[2].fractionCompleted == 1.0)
    }

    @Test("Force-indeterminate mode keeps fractionCompleted nil for compressed tar pipelines")
    func indeterminatePipelineProgress() {
        let parser = ProgressParser(forceIndeterminate: true)
        let updates = parser.feed(Data("- docs/readme.md\n  0%\r".utf8)) + parser.flush()
        #expect(!updates.isEmpty)
        for update in updates {
            #expect(update.isIndeterminate)
            #expect(update.fractionCompleted == nil)
        }
        #expect(updates.first?.currentPath == "docs/readme.md")
    }
}
