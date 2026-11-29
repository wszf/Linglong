import SwiftUI
import Domain

struct TestArchiveSheet: View {
    @Bindable var viewModel: TestArchiveViewModel
    let archiveName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.isTesting {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield")
                        .font(.title2)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在测试压缩包完整性")
                            .font(.headline)
                        Text(archiveName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let fraction = viewModel.progress.fractionCompleted {
                    ProgressView(value: fraction, total: 1.0)
                    HStack {
                        Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "测试中…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text("\(Int(fraction * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                    Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "正在流式校验内层 TAR…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack {
                    Spacer()
                    Button("取消") {
                        viewModel.cancel()
                    }
                    .keyboardShortcut(.cancelAction)
                }
            } else if let report = viewModel.report {
                HStack(spacing: 12) {
                    Image(systemName: report.passed ? "checkmark.seal.fill" : "xmark.octagon.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(report.passed ? .green : .red)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(report.passed ? "完整性测试通过" : "完整性测试发现错误")
                            .font(.title3.bold())
                        Text(archiveName)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }

                if report.testedInnerTar {
                    Label("已穿透外层压缩流并完成内层 TAR 校验", systemImage: "layers")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if !report.passed {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("失败条目数：\(report.failedEntries.count)")
                            .font(.callout.weight(.medium))

                        if let firstError = report.firstError {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("首条错误信息")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(firstError)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }

                        if !report.failedEntries.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("异常条目")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ScrollView {
                                    VStack(alignment: .leading, spacing: 3) {
                                        ForEach(report.failedEntries, id: \.self) { entry in
                                            Text(entry)
                                                .font(.system(.caption, design: .monospaced))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(6)
                                }
                                .frame(maxHeight: 110)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                } else if !report.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("非致命警告")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(report.warnings, id: \.self) { warn in
                            Text(warn)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Text("所有条目校验均正常，未发现损坏。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                HStack {
                    Spacer()
                    Button("关闭") {
                        viewModel.dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            } else if let errorMessage = viewModel.errorMessage {
                Label("测试未能完成", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("关闭") {
                        viewModel.dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
