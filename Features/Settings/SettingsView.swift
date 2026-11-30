import SwiftUI
import Domain

/// Lightweight native macOS Settings window (introduced in D3; extended in D4/D5/D9).
struct SettingsView: View {
    @Bindable var settings: AppSettingsStore

    var body: some View {
        Form {
            Section("文件名编码") {
                Picker("默认回退编码", selection: $settings.defaultFallbackEncoding) {
                    ForEach(FilenameEncoding.concreteEncodings) { encoding in
                        Text(encoding.displayName).tag(encoding)
                    }
                }
                Text("当自动检测无法确定旧式非 UTF-8 ZIP 压缩包的文件名编码时，将回退使用此编码，并在窗口顶部提示可随时手动切换。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }
}
