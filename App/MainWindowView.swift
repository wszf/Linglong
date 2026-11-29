import SwiftUI

struct MainWindowView: View {
    let appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            Image(systemName: "archivebox")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)

            Text("MacArchiver")
                .font(.title.bold())

            Text("原生 macOS 压缩包管理器")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            engineStatusBadge

            Spacer()

            HStack {
                Spacer()
                Button("关于与 7-Zip 许可") {
                    openWindow(id: "about")
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .frame(minWidth: 680, minHeight: 440)
    }

    @ViewBuilder
    private var engineStatusBadge: some View {
        switch appState.engineStatus {
        case .ready(let info):
            VStack(spacing: 4) {
                Label("官方 7zz 引擎就绪（含 RAR5 解码器）", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                    .font(.callout.weight(.medium))
                Text(info.versionBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        case .unavailable(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
