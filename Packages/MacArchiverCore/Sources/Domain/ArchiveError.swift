import Foundation

public enum ArchiveError: Error, LocalizedError, Sendable, Equatable {
    case helperNotFound(String)
    case helperInvalid(String)
    case passwordRequired(entryPath: String?)
    case wrongPassword(entryPath: String?)
    case corruptedArchive(String)
    case missingVolume(String)
    case unsupportedMethod(String)
    case unsafePath(path: String, reason: String)
    case insufficientDiskSpace(requiredBytes: UInt64, availableBytes: UInt64)
    case duplicateEntryName(name: String, paths: [String])
    case cancelled
    case outOfMemory
    case commandLineError(String)
    case ioError(String)
    case warning(message: String)
    case processFailed(exitCode: Int32, message: String)

    public var errorDescription: String? {
        switch self {
        case .helperNotFound(let detail):
            return "未找到内置的官方 7zz 引擎：\(detail)"
        case .helperInvalid(let detail):
            return "7zz 引擎校验失败：\(detail)"
        case .passwordRequired(let entry):
            if let entry {
                return "需要密码才能访问：\(entry)"
            }
            return "该压缩包受密码保护，请输入密码。"
        case .wrongPassword(let entry):
            if let entry {
                return "密码错误（条目：\(entry)）。"
            }
            return "密码错误，请重试。"
        case .corruptedArchive(let detail):
            return "压缩包损坏或格式无效：\(detail)"
        case .missingVolume(let detail):
            return "分卷压缩包不完整（缺少分卷）：\(detail)"
        case .unsupportedMethod(let detail):
            return "不支持的压缩算法：\(detail)"
        case .unsafePath(let path, let reason):
            return "检测到不安全路径「\(path)」：\(reason)"
        case .insufficientDiskSpace(let required, let available):
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            return "磁盘可用空间不足：需要约 \(fmt.string(fromByteCount: Int64(min(required, UInt64(Int64.max)))))，当前仅剩 \(fmt.string(fromByteCount: Int64(min(available, UInt64(Int64.max)))))。"
        case .duplicateEntryName(let name, let paths):
            return "跨目录添加存在重名条目「\(name)」：\(paths.joined(separator: "、"))"
        case .cancelled:
            return "操作已取消。"
        case .outOfMemory:
            return "内存不足，无法完成操作。"
        case .commandLineError(let detail):
            return "内部命令参数错误：\(detail)"
        case .ioError(let detail):
            return "文件读写失败：\(detail)"
        case .warning(let message):
            return "操作完成但存在警告：\(message)"
        case .processFailed(let code, let message):
            return "7zz 执行失败（退出码 \(code)）：\(message)"
        }
    }
}
