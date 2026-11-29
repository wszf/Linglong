import Foundation
import Observation
import ArchiveKit

@MainActor
@Observable
final class PasswordPromptController {
    struct Request: Identifiable {
        let id = UUID()
        let archiveName: String
        let entryPath: String?
        let isRetry: Bool
        let message: String
        let continuation: CheckedContinuation<String?, Never>
    }

    private(set) var currentRequest: Request?
    var passwordInput: String = ""

    var isPresenting: Bool {
        currentRequest != nil
    }

    func requestPassword(context: PasswordPromptContext) async -> String? {
        await requestPassword(
            archiveName: context.archiveURL.lastPathComponent,
            entryPath: context.entryPath,
            isRetry: context.isRetry,
            message: context.message
        )
    }

    func requestPassword(
        archiveName: String,
        entryPath: String? = nil,
        isRetry: Bool = false,
        message: String
    ) async -> String? {
        // Cancel any stale request before presenting a new one
        if let stale = currentRequest {
            currentRequest = nil
            stale.continuation.resume(returning: nil)
        }

        passwordInput = ""
        return await withCheckedContinuation { continuation in
            self.currentRequest = Request(
                archiveName: archiveName,
                entryPath: entryPath,
                isRetry: isRetry,
                message: message,
                continuation: continuation
            )
        }
    }

    func submit() {
        guard let req = currentRequest else { return }
        let entered = passwordInput
        // Clear input immediately; never write password to disk
        passwordInput = ""
        currentRequest = nil
        req.continuation.resume(returning: entered)
    }

    func cancel() {
        guard let req = currentRequest else { return }
        passwordInput = ""
        currentRequest = nil
        req.continuation.resume(returning: nil)
    }
}
