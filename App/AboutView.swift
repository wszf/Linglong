import SwiftUI
import AppKit
import OSLog

/// Presents the About window via AppKit so it is never a SwiftUI Scene that can capture
/// external open-document events or be auto-restored by macOS window restoration.
@MainActor
final class AboutWindowController {
    static let shared = AboutWindowController()

    private static let logger = Logger(subsystem: "com.wszf.Linglong", category: "window")
    private var window: NSWindow?

    var liveWindow: NSWindow? { window }

    private init() {}

    func show() {
        Self.logger.info("Showing About window by explicit user action")
        if let existing = window {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let hostingController = NSHostingController(rootView: AboutView())
        let panel = NSWindow(contentViewController: hostingController)
        panel.title = "关于玲珑"
        panel.styleMask = [.titled, .closable]
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.center()
        self.window = panel

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }
}

struct AboutView: View {
    let version: String
    let build: String
    private let licenseText: String

    init(
        version: String? = nil,
        build: String? = nil,
        licenseText: String? = nil,
        bundle: Bundle = .main
    ) {
        self.version = Self.normalizedValue(version)
            ?? Self.bundleInfoString(forKey: "CFBundleShortVersionString", in: bundle)
            ?? "未知"
        self.build = Self.normalizedValue(build)
            ?? Self.bundleInfoString(forKey: "CFBundleVersion", in: bundle)
            ?? "未知"

        if let licenseText {
            self.licenseText = licenseText
        } else if let url = bundle.url(forResource: "7zip-License", withExtension: "txt"),
                  let text = try? String(contentsOf: url, encoding: .utf8) {
            self.licenseText = text
        } else {
            self.licenseText = "未能在应用包中找到 7zip-License.txt。"
        }
    }

    var versionDisplayText: String {
        "版本 \(version)（build \(build)）"
    }

    private static func normalizedValue(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func bundleInfoString(forKey key: String, in bundle: Bundle) -> String? {
        normalizedValue(bundle.infoDictionary?[key] as? String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("玲珑")
                        .font(.title2.bold())
                    Text("Linglong")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(versionDisplayText)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    Text("原生 macOS 压缩包管理器（arm64）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("第三方组件与许可声明（Acknowledgments）")
                    .font(.headline)
                Text("本应用以独立可执行文件方式捆绑官方 7-Zip（7zz）引擎，遵循 GNU LGPL-2.1-or-later、BSD-3-Clause 及 unRAR 限制条款。用户可按 LGPL 条款替换应用包内 Contents/Helpers/7zz。本应用不实现也不提供 RAR 压缩功能。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                Text(licenseText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
        }
        .padding(20)
        .frame(width: 560, height: 420)
    }
}
