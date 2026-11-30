import SwiftUI
import Domain
import ArchiveKit

/// Lightweight native macOS Settings window (introduced in D3; extended in D4/D5/D9).
struct SettingsView: View {
    @Bindable var settings: AppSettingsStore
    let passwordStore: any PasswordStore
    @State private var didClearPasswords = false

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
                Toggle("全部解压成功后将原压缩包移到废纸篓", isOn: $settings.moveArchiveToTrashAfterExtract)
                Text("「仅当顶层不止一项时」会自动忽略 __MACOSX 与 .DS_Store；仅全量无警告无跳过成功时才移入废纸篓（选中解压与嵌套压缩包始终禁用，且绝不永久删除）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("密码管理") {
                HStack {
                    Button("清除已保存的压缩包密码", role: .destructive) {
                        passwordStore.clearAllPasswords()
                        didClearPasswords = true
                    }
                    if didClearPasswords {
                        Text("已清除")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("仅清除由 MacArchiver 存入钥匙串的压缩包密码记录（按文件指纹索引）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .padding(.vertical, 8)
    }
}
