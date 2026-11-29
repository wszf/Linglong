import Foundation
import Observation
import Domain
import EngineHost
import ArchiveKit

@MainActor
@Observable
final class AppState {
    enum EngineStatus: Equatable {
        case ready(SevenZipEngineInfo)
        case unavailable(String)
    }

    private(set) var engineStatus: EngineStatus
    private(set) var engine: SevenZipEngine?
    var receivedExternalURLs: [URL] = []

    init() {
        do {
            let verifiedEngine = try SevenZipEngine()
            self.engine = verifiedEngine
            self.engineStatus = .ready(verifiedEngine.engineInfo)
        } catch {
            self.engine = nil
            self.engineStatus = .unavailable(error.localizedDescription)
        }
    }

    func handleExternalOpen(urls: [URL]) {
        for url in urls where !receivedExternalURLs.contains(url) {
            receivedExternalURLs.append(url)
        }
    }
}
