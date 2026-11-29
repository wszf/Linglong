import Foundation
import Observation
import Domain
import ArchiveKit

@MainActor
@Observable
final class TestArchiveViewModel {
    var isPresented = false
    private(set) var isTesting = false
    private(set) var progress = ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: nil)
    private(set) var report: TestReport?
    private(set) var errorMessage: String?

    private var testTask: Task<Void, Never>?

    func startTest(
        engine: SevenZipEngine,
        archiveURL: URL,
        listing: ArchiveListing?,
        cachedPassword: String?,
        passwordProvider: @escaping PasswordProvider,
        onPasswordUpdated: (@MainActor (String?) -> Void)? = nil
    ) {
        testTask?.cancel()
        isPresented = true
        isTesting = true
        report = nil
        errorMessage = nil

        let isTarPipeline = listing?.usesCompressedTarPipeline ?? ArchiveFormat.detect(from: archiveURL).isCompressedTar
        progress = isTarPipeline
            ? .indeterminate(statusText: "正在测试压缩 TAR 内层完整性…")
            : ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在测试完整性…")

        testTask = Task { [weak self] in
            guard let self else { return }
            do {
                let (resultReport, usedPassword) = try await engine.testWithPasswordRetry(
                    url: archiveURL,
                    listing: listing,
                    initialPassword: cachedPassword,
                    progress: { [weak self] update in
                        Task { @MainActor [weak self] in
                            self?.progress = update
                        }
                    },
                    passwordProvider: passwordProvider
                )
                guard !Task.isCancelled else { return }
                self.isTesting = false
                self.report = resultReport
                if let usedPassword {
                    onPasswordUpdated?(usedPassword)
                }
            } catch is CancellationError {
                self.isTesting = false
                self.isPresented = false
            } catch ArchiveError.cancelled {
                self.isTesting = false
                self.isPresented = false
            } catch {
                self.isTesting = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        testTask?.cancel()
        testTask = nil
        isTesting = false
        isPresented = false
    }

    func dismiss() {
        cancel()
    }
}
