import Foundation
import Testing
@testable import Domain

@Suite("D7 In-Archive Search & Filtering Tests")
struct ArchiveSearchTests {
    private func makeSampleListing() -> ArchiveListing {
        let entries: [ArchiveEntry] = [
            ArchiveEntry(path: "hello.txt", isDirectory: false, uncompressedSize: 10),
            ArchiveEntry(path: "docs/README.md", isDirectory: false, uncompressedSize: 20),
            ArchiveEntry(path: "docs/sub/deep_notes.txt", isDirectory: false, uncompressedSize: 30),
            ArchiveEntry(path: "中文目录/年度报告.pdf", isDirectory: false, uncompressedSize: 40),
            ArchiveEntry(path: "中文目录/子目录/测试清单.txt", isDirectory: false, uncompressedSize: 50),
            ArchiveEntry(path: "images/logo.png", isDirectory: false, uncompressedSize: 60),
        ]
        return ArchiveListing(
            archiveURL: URL(fileURLWithPath: "/tmp/search_test.zip"),
            format: .zip,
            entries: entries
        )
    }

    @Test("Filters English and Chinese decoded display names case-insensitively and flattens deep subtree matches")
    func flatSubtreeSearchEnglishAndChinese() {
        let listing = makeSampleListing()

        // English case-insensitive deep match from root
        let readmeMatches = listing.filteredSubtreeEntries(underDirectory: "", query: "readme")
        #expect(readmeMatches.map(\.path) == ["docs/README.md"])

        // Deep nested match is visible flat without navigating into docs/sub
        let deepMatches = listing.filteredSubtreeEntries(underDirectory: "", query: "deep_notes")
        #expect(deepMatches.map(\.path) == ["docs/sub/deep_notes.txt"])

        // Subtree scoping: searching ".txt" under "docs" excludes "hello.txt" and "中文目录/子目录/测试清单.txt"
        let scopedTxt = listing.filteredSubtreeEntries(underDirectory: "docs", query: ".txt")
        #expect(scopedTxt.map(\.path) == ["docs/sub/deep_notes.txt"])

        // Chinese decoded filename filtering
        let cnMatches = listing.filteredSubtreeEntries(underDirectory: "", query: "测试清单")
        #expect(cnMatches.map(\.path) == ["中文目录/子目录/测试清单.txt"])
    }

    @Test("Tree filtering retains ancestor directories with matching descendants and hides unrelated directories")
    func treeFilteringRetainsMatchingAncestors() {
        let listing = makeSampleListing()
        let filteredTree = listing.filteredTreeNodes(query: "测试清单")
        #expect(filteredTree.count == 1)
        #expect(filteredTree[0].path == "中文目录")
        #expect(filteredTree[0].children.count == 1)
        #expect(filteredTree[0].children[0].path == "中文目录/子目录")
    }

    @Test("Selection pruning removes entries hidden by active search filter")
    func selectionPruningRemovesHiddenItems() {
        let listing = makeSampleListing()
        let oldSelection: Set<String> = ["hello.txt", "docs/sub/deep_notes.txt", "images/logo.png"]
        let visible = listing.filteredSubtreeEntries(underDirectory: "", query: "deep_notes")
        let pruned = ArchiveListing.prunedSelection(oldSelection, visibleEntries: visible)
        #expect(pruned == ["docs/sub/deep_notes.txt"])
    }
}
