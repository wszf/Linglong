import AppKit
import UniformTypeIdentifiers
import Domain

@MainActor
enum ArchiveOpenPanel {
    static let allowedContentTypes: [UTType] = {
        var types: [UTType] = [
            .zip,
            .gzip,
            .bz2,
            .archive,
        ]
        for ext in ArchiveFormat.openPanelAndDropExtensions {
            if let t = UTType(filenameExtension: ext), !types.contains(t) {
                types.append(t)
            }
        }
        return types
    }()

    static func selectArchives() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = "打开压缩包"
        panel.prompt = "打开"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = allowedContentTypes

        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }
}
