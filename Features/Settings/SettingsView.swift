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

            Section("解压默认项") {
                Picker("默认目标位置", selection: $settings.defaultDestinationPreference) {
                    ForEach(ExtractDestinationPreference.allCases) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                Picker("创建根目录", selection: $settings.defaultRootFolderPolicy) {
                    ForEach(RootFolderPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                Toggle("解压完成后在 Finder 中显示产出项", isOn: $settings.revealInFinderWhenDone)
                Text("「仅当顶层不止一项时」会自动忽略 __MACOSX 与 .DS_Store，避免把单文件或已有根目录的压缩包再套一层文件夹。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }
}
