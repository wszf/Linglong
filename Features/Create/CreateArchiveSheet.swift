import SwiftUI
import UniformTypeIdentifiers
import Domain
import ArchiveKit

struct CreateArchiveSheet: View {
    @State private var viewModel = CreateArchiveViewModel()
    let engine: SevenZipEngine
    let onDismiss: () -> Void
    let onCreated: (URL, Bool) -> Void
    @State private var isDropTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("创建新压缩包")
                .font(.title3.bold())

            // Source list
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("要压缩的文件和文件夹")
                        .font(.headline)
                    Spacer()
                    Button {
                        viewModel.addSourcesWithPanel()
                    } label: {
                        Label("添加…", systemImage: "plus")
                    }
                    .disabled(viewModel.isCreating)
                }

                Group {
                    if viewModel.sourceURLs.isEmpty {
                        VStack(spacing: 6) {
                            Image(systemName: "doc.badge.plus")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("点击「添加…」或把文件/文件夹拖放到此处")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 110)
                    } else {
                        List {
                            ForEach(viewModel.sourceURLs, id: \.self) { url in
                                HStack {
                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                        .resizable()
                                        .frame(width: 16, height: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(url.lastPathComponent)
                                            .lineLimit(1)
                                        Text(url.deletingLastPathComponent().path)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                    Spacer()
                                    Button {
                                        viewModel.removeSource(url)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(viewModel.isCreating)
                                }
                            }
                        }
                        .frame(height: 120)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: isDropTargeted ? 2 : 1)
                )
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDrop(providers)
                }
            }

            // Format & Compression Level
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("压缩格式")
                        .font(.callout.weight(.medium))
                    Picker("压缩格式", selection: $viewModel.format) {
                        ForEach(CreateArchiveFormat.allCases) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(viewModel.isCreating)
                }

                GridRow {
                    Text("压缩级别")
                        .font(.callout.weight(.medium))
                    Picker("压缩级别", selection: $viewModel.level) {
                        ForEach(CompressionLevel.allCases) { lvl in
                            Text(lvl.displayName).tag(lvl)
                        }
                    }
                    .labelsHidden()
                    .disabled(viewModel.isCreating)
                }
            }

            // Password & Encryption options
            VStack(alignment: .leading, spacing: 8) {
                Toggle("使用密码加密", isOn: $viewModel.usePassword)
                    .disabled(viewModel.isCreating)

                if viewModel.usePassword {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField("输入密码", text: $viewModel.password)
                            .textFieldStyle(.roundedBorder)
                            .disabled(viewModel.isCreating)
                        SecureField("确认密码", text: $viewModel.confirmPassword)
                            .textFieldStyle(.roundedBorder)
                            .disabled(viewModel.isCreating)

                        if viewModel.format == .sevenZ {
                            Toggle("加密文件名（-mhe=on，无密码无法列出目录）", isOn: $viewModel.encryptHeaders)
                                .font(.callout)
                                .disabled(viewModel.isCreating)
                        } else {
                            Text("ZIP 加密将使用 AES-256（-mem=AES256）。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.leading, 18)
                }

                Toggle("将符号链接存为链接（-snl）", isOn: $viewModel.storeSymbolicLinks)
                    .disabled(viewModel.isCreating)

                Toggle("创建完成后打开新压缩包", isOn: $viewModel.openAfterCreate)
                    .disabled(viewModel.isCreating)
            }

            if viewModel.isCreating {
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = viewModel.progress.fractionCompleted {
                        ProgressView(value: fraction, total: 1.0)
                    } else {
                        ProgressView()
                    }
                    Text(viewModel.progress.currentPath ?? viewModel.progress.statusText ?? "正在压缩…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let errorMessage = viewModel.errorMessage {
                Text(errorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    viewModel.cancel()
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("选择保存位置并创建…") {
                    viewModel.chooseDestinationAndCreate(engine: engine) { createdURL in
                        onCreated(createdURL, viewModel.openAfterCreate)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canStart)
            }
        }
        .padding(20)
        .frame(width: 520)
        .interactiveDismissDisabled(viewModel.isCreating)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !viewModel.isCreating else { return false }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let url, url.isFileURL else { return }
                Task { @MainActor in
                    viewModel.appendSources([url])
                }
            }
        }
        return true
    }
}
