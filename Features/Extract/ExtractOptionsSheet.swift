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

    @Environment(\.colorScheme) private var colorScheme

    private var palette: LinglongPalette {
        LinglongPalette(colorScheme: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                WoodSlideBoxEmblem(opening: 0.62)
                    .frame(width: 66, height: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.extractSelectedOnly ? "解压选中项（\(selectedCount) 项）" : "解压全部文件")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("来源：\(archiveName)")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if showEncodingWarning {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 7) {
                        LinglongIconView(kind: .warning, size: 15, color: palette.warningText)
                        Text("部分文件名可能存在编码不确定或乱码（当前：\(resolvedEncoding.shortName)）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.warningText)
                    }
                    if !sampleEntryNames.isEmpty {
                        Text("预览：\(sampleEntryNames.joined(separator: "、"))")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                    }
                    HStack {
                        Text("切换文件名编码：")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textPrimary)
                        Menu(currentEncoding == .auto ? "自动 (\(resolvedEncoding.shortName))" : currentEncoding.displayName) {
                            ForEach(FilenameEncoding.allCases) { enc in
                                Button(enc.displayName) {
                                    onSelectEncoding?(enc)
                                }
                            }
                        }
                        .controlSize(.small)
                        .tint(palette.copper)
                        Spacer()
                        Text("可直接点「开始解压」按当前显示解压")
                            .font(.system(size: 10.5))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                .padding(11)
                .background(palette.warningWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(palette.copper.opacity(0.35), lineWidth: 0.65)
                )
            }

            LinglongHairline(palette: palette)

            VStack(alignment: .leading, spacing: 8) {
                Text("目标目录")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                HStack(spacing: 8) {
                    Text(viewModel.destinationURL.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.glassBorder, lineWidth: 0.7)
                        )
                    Button("选择…") {
                        viewModel.chooseDestinationDirectory()
                    }
                    .buttonStyle(LinglongButtonStyle(palette: palette, compact: true))
                }
                if let fallbackNotice = viewModel.destinationFallbackNotice {
                    Text(fallbackNotice)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.warningText)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("创建根目录（智能解压）")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                Picker("创建根目录", selection: $viewModel.rootFolderPolicy) {
                    ForEach(RootFolderPolicy.allCases) { policy in
                        Text(policy.displayName).tag(policy)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(palette.copper)

                if viewModel.extractSelectedOnly {
                    Text("选中条目将保留压缩包内的相对目录层级；仅在「总是创建根目录」模式下额外包一层主目录。")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }
            }

            VStack(alignment: .leading, spacing: 9) {
                Text("文件已存在时")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(OverwritePolicy.allCases) { policy in
                        LinglongRadioRow(
                            isSelected: viewModel.overwritePolicy == policy,
                            title: policy.displayName,
                            palette: palette
                        ) {
                            viewModel.overwritePolicy = policy
                        }
                    }
                }
            }

            LinglongHairline(palette: palette)

            VStack(alignment: .leading, spacing: 11) {
                Text("归档整理与后续动作")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)

                LinglongCheckbox(
                    isOn: $viewModel.revealInFinderWhenDone,
                    title: "解压完成后在 Finder 中显示产出项",
                    palette: palette
                )

                LinglongCheckbox(
                    isOn: Binding(
                        get: {
                            (viewModel.extractSelectedOnly || isNestedTemporaryArchive) ? false : viewModel.moveArchiveToTrashAfterExtract
                        },
                        set: { viewModel.moveArchiveToTrashAfterExtract = $0 }
                    ),
                    title: "全部解压成功后将原压缩包移到废纸篓",
                    subtitle: viewModel.extractSelectedOnly
                        ? "仅解压选中项时不可移入废纸篓。"
                        : (isNestedTemporaryArchive ? "嵌套压缩包不可移入废纸篓。" : nil),
                    palette: palette
                )
                .disabled(viewModel.extractSelectedOnly || isNestedTemporaryArchive)
            }

            LinglongHairline(palette: palette)

            HStack(spacing: 10) {
                LinglongIconView(kind: .verify, size: 16, color: palette.textSecondary)
                Text("自动防护路径穿越")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                Spacer(minLength: 8)
                Button("取消") {
                    viewModel.isPresentingOptions = false
                }
                .buttonStyle(LinglongButtonStyle(palette: palette))
                .keyboardShortcut(.cancelAction)

                Button("开始解压") {
                    onConfirm()
                }
                .buttonStyle(LinglongButtonStyle(palette: palette, primary: true))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 480)
        .background(palette.windowBackground)
        .foregroundStyle(palette.textPrimary)
        .tint(palette.copper)
    }
}
