import SwiftUI
import Domain
import ArchiveKit

struct ExtractProgressSheet: View {
    @Bindable var viewModel: ExtractViewModel
    let archiveName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "arrow.down.doc")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("正在解压「\(archiveName)」")
                        .font(.headline)
                    Text("目标：\(viewModel.destinationURL.path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let fraction = viewModel.progress.fractionCompleted {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: fraction, total: 1.0)
                        .progressViewStyle(.linear)
                    HStack {
                        Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "处理中…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int(fraction * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                // Indeterminate progress bar for streaming compressed tar pipelines
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView()
                        .progressViewStyle(.linear)
                    Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "正在流式解压…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let pending = viewModel.pendingConflict {
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Label("目标位置已存在同名文件", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(.orange)
                    Text(pending.conflict.relativePath)
                        .font(.system(.callout, design: .monospaced))
                        .lineLimit(2)

                    Toggle("应用到后续全部冲突", isOn: $viewModel.applyConflictToAll)
                        .font(.callout)

                    HStack(spacing: 8) {
                        Button("跳过") {
                            viewModel.resolveConflict(action: .skip)
                        }
                        Button("自动改名") {
                            viewModel.resolveConflict(action: .autoRename)
                        }
                        Button("替换") {
                            viewModel.resolveConflict(action: .overwrite)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(10)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Spacer()
                Button("取消") {
                    viewModel.cancelExtraction()
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
