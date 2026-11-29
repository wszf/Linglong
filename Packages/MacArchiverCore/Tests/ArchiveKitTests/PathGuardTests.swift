import Foundation
import Testing
@testable import ArchiveKit
@testable import Domain

@Suite("PathGuard Security Tests")
struct PathGuardTests {
    let guarder = PathGuard()

    @Test("Allows normal relative paths and safe intra-archive relative symlinks")
    func allowsSafeArchive() throws {
        let entries = [
            ArchiveEntry(path: "docs", isDirectory: true),
            ArchiveEntry(path: "docs/readme.md", isDirectory: false, uncompressedSize: 10),
            ArchiveEntry(path: "docs/link.md", isDirectory: false, symbolicLinkTarget: "readme.md"),
            ArchiveEntry(path: "docs/hard.md", isDirectory: false, hardLinkTarget: "docs/readme.md"),
        ]
        try guarder.validate(entries: entries)
    }

    @Test("Rejects zip-slip .. traversal, absolute paths, and Windows drive letters")
    func rejectsPathTraversalAndAbsolute() {
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [ArchiveEntry(path: "../../evil.txt", rawPath: "../../evil.txt", isDirectory: false)])
        }
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [ArchiveEntry(path: "/etc/passwd", rawPath: "/etc/passwd", isDirectory: false)])
        }
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [ArchiveEntry(path: "C:/Windows/System32/evil.dll", rawPath: "C:\\Windows\\System32\\evil.dll", isDirectory: false)])
        }
    }

    @Test("Rejects escaping symlinks and hardlinks")
    func rejectsEscapingLinks() {
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [
                ArchiveEntry(path: "a/link", isDirectory: false, symbolicLinkTarget: "../../outside")
            ])
        }
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [
                ArchiveEntry(path: "link", isDirectory: false, symbolicLinkTarget: "/etc/hosts")
            ])
        }
        #expect(throws: ArchiveError.self) {
            try guarder.validate(entries: [
                ArchiveEntry(path: "hl", isDirectory: false, hardLinkTarget: "../outside.txt")
            ])
        }
    }

    @Test("Rejects two-stage symlink traversal including APFS case-insensitive Sub/sub collision")
    func rejectsTwoStageCaseInsensitiveSymlinkTraversal() {
        let entries = [
            ArchiveEntry(path: "Sub", isDirectory: false, symbolicLinkTarget: "inner"),
            ArchiveEntry(path: "sub/authorized_keys", isDirectory: false, uncompressedSize: 32),
        ]
        do {
            try guarder.validate(entries: entries)
            Issue.record("Expected unsafePath error for case-insensitive two-stage symlink traversal")
        } catch let error as ArchiveError {
            if case .unsafePath = error {
                // Expected
            } else {
                Issue.record("Unexpected ArchiveError: \(error)")
            }
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Direct fallback mode (allowLinks: false) rejects even safe symlinks and hardlinks")
    func directFallbackRejectsAllLinks() {
        #expect(throws: ArchiveError.self) {
            try guarder.validate(
                entries: [ArchiveEntry(path: "link", isDirectory: false, symbolicLinkTarget: "target.txt")],
                allowLinks: false
            )
        }
        #expect(throws: ArchiveError.self) {
            try guarder.validate(
                entries: [ArchiveEntry(path: "hl", isDirectory: false, hardLinkTarget: "target.txt")],
                allowLinks: false
            )
        }
    }
}
