import Foundation
import Testing
@testable import Domain

@Suite("Archive Window External Open Routing Tests")
struct ArchiveWindowRouterTests {
    @Test("Cold start with no existing windows opens a new archive window")
    func coldStartOpensNewArchiveWindow() {
        let url = URL(fileURLWithPath: "/tmp/sample.tar.gz")
        let decision = ArchiveWindowRouter.decideOpen(url: url, sessions: [])
        #expect(decision == .openNewArchiveWindow(archiveURL: url.standardizedFileURL))
    }

    @Test("Warm start with an empty browser window reuses that window")
    func warmStartReusesEmptyWindow() {
        let emptyID = UUID()
        let url = URL(fileURLWithPath: "/tmp/sample.tar.gz")
        let sessions = [
            ArchiveWindowSessionSnapshot(id: emptyID, archiveURL: nil, isLoading: false)
        ]
        let decision = ArchiveWindowRouter.decideOpen(url: url, sessions: sessions)
        #expect(decision == .reuseEmptySession(sessionID: emptyID, archiveURL: url.standardizedFileURL))
    }

    @Test("Opening an already-open archive brings existing window to front without duplicating")
    func duplicateOpenBringsExistingToFront() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macarchiver-router-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let realFile = tempDir.appendingPathComponent("archive.tar.gz")
        try Data("x".utf8).write(to: realFile)
        let symlinkFile = tempDir.appendingPathComponent("alias.tar.gz")
        try FileManager.default.createSymbolicLink(at: symlinkFile, withDestinationURL: realFile)

        let existingID = UUID()
        let sessions = [
            ArchiveWindowSessionSnapshot(id: existingID, archiveURL: realFile, isLoading: false)
        ]

        // Same path
        let sameDecision = ArchiveWindowRouter.decideOpen(url: realFile, sessions: sessions)
        #expect(sameDecision == .bringExistingToFront(sessionID: existingID))

        // Symlink resolving to same canonical file
        let aliasDecision = ArchiveWindowRouter.decideOpen(url: symlinkFile, sessions: sessions)
        #expect(aliasDecision == .bringExistingToFront(sessionID: existingID))
    }

    @Test("Opening multiple distinct files sequentially reuses one empty window then opens new windows")
    func multipleFilesReuseEmptyThenOpenNew() {
        let emptyID = UUID()
        var sessions = [
            ArchiveWindowSessionSnapshot(id: emptyID, archiveURL: nil, isLoading: false)
        ]

        let file1 = URL(fileURLWithPath: "/tmp/one.tar.gz")
        let file2 = URL(fileURLWithPath: "/tmp/two.tar.gz")

        let d1 = ArchiveWindowRouter.decideOpen(url: file1, sessions: sessions)
        #expect(d1 == .reuseEmptySession(sessionID: emptyID, archiveURL: file1.standardizedFileURL))

        // Simulate session 1 now loading file1
        sessions[0] = ArchiveWindowSessionSnapshot(id: emptyID, archiveURL: file1.standardizedFileURL, isLoading: true)

        let d2 = ArchiveWindowRouter.decideOpen(url: file2, sessions: sessions)
        #expect(d2 == .openNewArchiveWindow(archiveURL: file2.standardizedFileURL))

        // Duplicate file1 while still loading must still bring existing to front
        let d1Again = ArchiveWindowRouter.decideOpen(url: file1, sessions: sessions)
        #expect(d1Again == .bringExistingToFront(sessionID: emptyID))
    }

    @Test("Preferred non-empty session does not overwrite it and opens a new archive window")
    func preferredNonEmptyOpensNewWindow() {
        let busyID = UUID()
        let file1 = URL(fileURLWithPath: "/tmp/one.zip")
        let file2 = URL(fileURLWithPath: "/tmp/two.zip")
        let sessions = [
            ArchiveWindowSessionSnapshot(id: busyID, archiveURL: file1, isLoading: false)
        ]

        let decision = ArchiveWindowRouter.decideOpen(url: file2, preferredSessionID: busyID, sessions: sessions)
        #expect(decision == .openNewArchiveWindow(archiveURL: file2.standardizedFileURL))
    }

    @Test("External open never reuses a phantom windowless session and prefers a live empty window")
    func externalOpenSkipsPhantomWindowlessSession() {
        let phantomID = UUID()
        let liveEmptyID = UUID()
        let url = URL(fileURLWithPath: "/tmp/sample.tar.gz")

        // When only a phantom windowless session exists, must open a new real archive window.
        let onlyPhantom = [
            ArchiveWindowSessionSnapshot(id: phantomID, archiveURL: nil, isLoading: false, hasLiveWindow: false)
        ]
        #expect(ArchiveWindowRouter.decideOpen(url: url, sessions: onlyPhantom) == .openNewArchiveWindow(archiveURL: url.standardizedFileURL))

        // When both a phantom session and a live empty window exist, must reuse the live empty window.
        let mixed = [
            ArchiveWindowSessionSnapshot(id: phantomID, archiveURL: nil, isLoading: false, hasLiveWindow: false),
            ArchiveWindowSessionSnapshot(id: liveEmptyID, archiveURL: nil, isLoading: false, hasLiveWindow: true),
        ]
        #expect(ArchiveWindowRouter.decideOpen(url: url, sessions: mixed) == .reuseEmptySession(sessionID: liveEmptyID, archiveURL: url.standardizedFileURL))
    }

    @Test("ExternalURLQueue buffers cold-start URLs before handler is installed and dispatches warm-start URLs immediately")
    @MainActor
    func externalURLQueueBuffersAndDispatches() {
        let queue = ExternalURLQueue()
        let file1 = URL(fileURLWithPath: "/tmp/cold1.tar.gz")
        let file2 = URL(fileURLWithPath: "/tmp/cold2.tar.gz")
        let file3 = URL(fileURLWithPath: "/tmp/warm3.tar.gz")

        queue.enqueue([file1])
        queue.enqueue([file2])
        #expect(queue.hasPendingURLs)

        var received: [[URL]] = []
        let pending = queue.installHandler { urls in
            received.append(urls)
        }
        #expect(pending == [file1, file2])
        #expect(!queue.hasPendingURLs)
        #expect(received.isEmpty)

        // Re-installing handler is idempotent and does not redeliver drained URLs
        let pendingAgain = queue.installHandler { urls in
            received.append(urls)
        }
        #expect(pendingAgain.isEmpty)

        // Subsequent warm-start open dispatches immediately
        queue.enqueue([file3])
        #expect(received == [[file3]])
    }
}
