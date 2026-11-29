import SwiftUI

struct AboutView: View {
    private let licenseText: String

    init() {
        if let url = Bundle.main.url(forResource: "7zip-License", withExtension: "txt"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            self.licenseText = text
        } else {
            self.licenseText = "未能在应用包中找到 7zip-License.txt。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "archivebox.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacArchiver")
                        .font(.title2.bold())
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
