import SwiftUI

struct PasswordSheet: View {
    @Bindable var controller: PasswordPromptController
    var footnote: String = "默认仅在当前窗口会话中缓存在内存；勾选后仅在验证成功时加密保存至钥匙串，若钥匙串不可用将静默回退。"
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        if let request = controller.currentRequest {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: request.isRetry ? "exclamationmark.lock.fill" : "lock.fill")
                        .font(.title2)
                        .foregroundStyle(request.isRetry ? .red : .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("输入密码")
                            .font(.headline)
                        Text(request.archiveName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Text(request.message)
                    .font(.callout)
                    .foregroundStyle(request.isRetry ? .red : .primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let entryPath = request.entryPath, !entryPath.isEmpty {
                    Text("条目：\(entryPath)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }

                SecureField("请输入压缩包密码", text: $controller.passwordInput)
                    .textFieldStyle(.roundedBorder)
                    .focused($isFieldFocused)
                    .onSubmit {
                        if !controller.passwordInput.isEmpty {
                            controller.submit()
                        }
                    }

                Toggle("记住此压缩包的密码（存入钥匙串）", isOn: $controller.rememberInKeychain)
                    .font(.callout)

                Text(footnote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    Button("取消") {
                        controller.cancel()
                    }
                    .keyboardShortcut(.cancelAction)

                    Button("确定") {
                        controller.submit()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.passwordInput.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 420)
            .onAppear {
                isFieldFocused = true
            }
        }
    }
}
