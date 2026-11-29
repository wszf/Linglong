import Foundation
import AppKit
import Observation
import UniformTypeIdentifiers
import Domain
import ArchiveKit

@MainActor
@Observable
final class CreateArchiveViewModel {
    var sourceURLs: [URL] = []
    var format: CreateArchiveFormat = .zip
    var level: CompressionLevel = .normal
    var usePassword = false
    var password = ""
    var confirmPassword = ""
    var encryptHeaders = true
    var storeSymbolicLinks = true
    var openAfterCreate = true

    private(set) var isCreating = false
    private(set) var progress = ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: nil)
    var errorMessage: String?

    private var createTask: Task<Void, Never>?

    var validationError: String? {
        if sourceURLs.isEmpty {
            return "请至少添加一个文件或文件夹。"
        }
        if usePassword {
            if password.isEmpty {
                return "请输入加密密码，或取消勾选密码保护。"
            }
            if password != confirmPassword {
                return "两次输入的密码不一致。"
            }
        }
        return nil
    }

    var canStart: Bool {
        validationError == nil && !isCreating
    }

    func addSourcesWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "选择要添加到压缩包的文件或文件夹"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }
        appendSources(panel.urls)
    }

    func appendSources(_ urls: [URL]) {
        for url in urls {
            let std = url.standardizedFileURL
            if !sourceURLs.contains(std) {
                sourceURLs.append(std)
            }
        }
        errorMessage = nil
    }

    func removeSource(_ url: URL) {
        sourceURLs.removeAll { $0 == url }
    }

    func chooseDestinationAndCreate(
        engine: SevenZipEngine,
        onCreated: @escaping @MainActor (URL) -> Void
    ) {
        guard validationError == nil else {
            errorMessage = validationError
            return
        }

        // Run cross-directory duplicate name check before even showing Save panel
        do {
            _ = try CreateInputValidator().preparePlan(for: sourceURLs)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let panel = NSSavePanel()
        panel.title = "保存压缩包"
        panel.prompt = "创建"
        panel.canCreateDirectories = true
        let defaultStem: String = {
            if sourceURLs.count == 1 {
                return sourceURLs[0].deletingPathExtension().lastPathComponent
            }
            return "Archive"
        }()
        panel.nameFieldStringValue = "\(defaultStem).\(format.fileExtension)"
        if let ut = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [ut]
        }

        guard panel.runModal() == .OK, var destinationURL = panel.url else {
            return
        }

        // Ensure chosen extension matches selected format
        if destinationURL.pathExtension.lowercased() != format.fileExtension {
            destinationURL = destinationURL.appendingPathExtension(format.fileExtension)
        }

        startCreate(engine: engine, destinationURL: destinationURL, onCreated: onCreated)
    }

    private func startCreate(
        engine: SevenZipEngine,
        destinationURL: URL,
        onCreated: @escaping @MainActor (URL) -> Void
    ) {
        isCreating = true
        errorMessage = nil
        progress = ArchiveJobProgress(fractionCompleted: 0, currentPath: nil, statusText: "正在创建压缩包…")

        let options = CreateArchiveOptions(
            format: format,
            level: level,
            password: usePassword ? password : nil,
            encryptHeaders: encryptHeaders,
            storeSymbolicLinks: storeSymbolicLinks
        )
        let request = CreateArchiveRequest(
            sourceURLs: sourceURLs,
            destinationURL: destinationURL,
            options: options
        )

        createTask = Task { [weak self] in
            guard let self else { return }
            do {
                let createdURL = try await engine.create(
                    request: request,
                    progress: { [weak self] update in
                        Task { @MainActor [weak self] in
                            self?.progress = update
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self.isCreating = false
                // Clear sensitive password fields in memory immediately
                self.password = ""
                self.confirmPassword = ""
                onCreated(createdURL)
            } catch is CancellationError {
                self.isCreating = false
            } catch ArchiveError.cancelled {
                self.isCreating = false
            } catch {
                self.isCreating = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        createTask?.cancel()
        createTask = nil
        password = ""
        confirmPassword = ""
    }
}
