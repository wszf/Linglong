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
    /// Default unchecked.
    var rememberInKeychain: Bool = false
    private(set) var lastSubmittedRememberChoice: Bool = false
    @ObservationIgnored var onPresentationChanged: ((Bool) -> Void)?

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
        rememberInKeychain = false
        return await withCheckedContinuation { continuation in
            self.currentRequest = Request(
                archiveName: archiveName,
                entryPath: entryPath,
                isRetry: isRetry,
                message: message,
                continuation: continuation
            )
            self.onPresentationChanged?(true)
        }
    }

    func submit() {
        guard let req = currentRequest else { return }
        let entered = passwordInput
        let remember = rememberInKeychain
        // Clear input immediately; never write password to logs or UserDefaults
        passwordInput = ""
        rememberInKeychain = false
        lastSubmittedRememberChoice = remember
        currentRequest = nil
        onPresentationChanged?(false)
        req.continuation.resume(returning: entered)
    }

    func cancel() {
        guard let req = currentRequest else { return }
        passwordInput = ""
        rememberInKeychain = false
        lastSubmittedRememberChoice = false
        currentRequest = nil
        onPresentationChanged?(false)
        req.continuation.resume(returning: nil)
    }

    /// Consumes and resets whether the user opted to remember the last submitted password.
    func consumeRememberChoice() -> Bool {
        let choice = lastSubmittedRememberChoice
        lastSubmittedRememberChoice = false
        return choice
    }
}
