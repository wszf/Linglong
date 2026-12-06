import Foundation

/// Errors raised across update discovery, download, verification, and installation.
public enum UpdateError: Error, LocalizedError, Sendable, Equatable {
    case network(String)
    case offline
    case rateLimited
    case notFound
    case badResponse(Int)
    case invalidRelease
    case missingAsset(String)
    case checksumMissing
    case checksumMismatch
    case invalidBundle(String)
    case signatureInvalid
    case installLocationNotWritable(String)
    case runningFromReadOnlyLocation
    case untrustedURL(String)
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)

    public var errorDescription: String? {
        switch self {
        case .network(let detail):
            return detail.isEmpty ? "网络请求失败，请稍后重试。" : "网络请求失败：\(detail)"
        case .offline:
            return "无法连接到网络，请检查网络连接后重试。"
        case .rateLimited:
            return "GitHub API 请求过于频繁，请稍后再试。"
        case .notFound:
            return "无法访问更新源（仓库不可访问或无 Release）。"
        case .badResponse(let code):
            return "更新服务返回了异常状态码（HTTP \(code)）。"
        case .invalidRelease:
            return "无法解析发布版本信息，请稍后重试或前往发布页查看。"
        case .missingAsset(let name):
            return "当前发布缺少必需的安装文件（\(name)）。"
        case .checksumMissing:
            return "校验清单中未包含安装包对应的 SHA-256 条目，已取消安装。"
        case .checksumMismatch:
            return "安装包 SHA-256 校验未通过，文件可能已损坏，已取消安装。"
        case .invalidBundle(let reason):
            return "安装包结构校验失败：\(reason)"
        case .signatureInvalid:
            return "新版本代码签名完整性校验未通过，已取消安装。"
        case .installLocationNotWritable(let path):
            return "当前应用所在位置不可写入（\(path)），请在 Finder 中手动替换。"
        case .runningFromReadOnlyLocation:
            return "当前正在只读位置或临时隔离路径中运行，请先将「玲珑」拖入「应用程序」文件夹后再更新。"
        case .untrustedURL(let urlString):
            return "更新地址不在受信任的 GitHub 域名白名单内（\(urlString)）。"
        case .insufficientDiskSpace(let requiredBytes, let availableBytes):
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            let need = formatter.string(fromByteCount: requiredBytes)
            let avail = formatter.string(fromByteCount: availableBytes)
            return "磁盘可用空间不足（需要至少 \(need)，当前仅剩 \(avail)）。"
        }
    }
}
