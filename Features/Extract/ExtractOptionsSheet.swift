import SwiftUI
import Domain

struct ExtractOptionsSheet: View {
    @Bindable var viewModel: ExtractViewModel
    let archiveName: String
    let selectedCount: Int
    var showEncodingWarning: Bool = false
    var currentEncoding: FilenameEncoding = .auto
    var resolvedEncoding: FilenameEncoding = .utf8
    var sampleEntryNames: [String] = []
    var isNestedTemporaryArchive: Bool = false
    var onSelectEncoding: ((FilenameEncoding) -> Void)? = nil
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(viewModel.extractSelectedOnly ? "解压选中项（\(selectedCount) 项）" : "解压全部文件")
                .font(.title3.bold())

            Text("来源：\(archiveName)")
                .font(.callout)
                .foregroundStyle(.secondary)

            if showEncodingWarning {
                VStack(alignment: .leading, spacing: 8) {
                    Label("部分文件名可能存在编码不确定或乱码（当前：\(resolvedEncoding.shortName)）", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.orange)
                    if !sampleEntryNames.isEmpty {
                        Text("预览：\(sampleEntryNames.joined(separator: "、"))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack {
                        Text("切换文件名编码：")
                            .font(.caption)
                        Menu(currentEncoding == .auto ? "自动 (\(resolvedEncoding.shortName))" : currentEncoding.displayName) {
                            ForEach(FilenameEncoding.allCases) { enc in
                                Button(enc.displayName) {
                                    onSelectEncoding?(enc)
                                }
                            }
                        }
                        .controlSize(.small)
                        Spacer()
                        Text("可直接点「开始解压」按当前显示解压")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("目标目录")
                    .font(.headline)
                HStack {
                    Text(viewModel.destinationURL.path)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    Button("选择…") {
                        viewModel.chooseDestinationDirectory()
                    }
                }
                if let fallbackNotice = viewModel.destinationFallbackNotice {
                    Text(fallbackNotice)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("创建根目录（智能解压）")
                    .font(.headline)
                Picker("创建根目录", selection: $viewModel.rootFolderPolicy) {
                    ForEach(RootFolderPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            if viewModel.extractSelectedOnly {
                Text("选中条目将保留压缩包内的相对目录层级；仅在「总是创建根目录」模式下额外包一层主目录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("文件已存在时")
                    .font(.headline)
                Picker("覆盖策略", selection: $viewModel.overwritePolicy) {
                    ForEach(OverwritePolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.radioGroup)
            }

            Toggle("解压完成后在 Finder 中显示产出项", isOn: $viewModel.revealInFinderWhenDone)

            VStack(alignment: .leading, spacing: 4) {
                Toggle("全部解压成功后将原压缩包移到废纸篓", isOn: Binding(
                    get: {
                        (viewModel.extractSelectedOnly || isNestedTemporaryArchive) ? false : viewModel.moveArchiveToTrashAfterExtract
                    },
                    set: { viewModel.moveArchiveToTrashAfterExtract = $0 }
                ))
                .disabled(viewModel.extractSelectedOnly || isNestedTemporaryArchive)
                if viewModel.extractSelectedOnly {
                    Text("仅解压选中项时不可移入废纸篓。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if isNestedTemporaryArchive {
                    Text("嵌套压缩包不可移入废纸篓。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    viewModel.isPresentingOptions = false
                }
                .keyboardShortcut(.cancelAction)

                Button("开始解压") {
                    onConfirm()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}
