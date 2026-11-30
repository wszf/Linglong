import Foundation
import CoreFoundation

/// Supported archive filename encodings (D3).
/// Used exclusively by pure-Swift ZIP Central Directory decoding (never passed as `7zz -mcp=`).
public enum FilenameEncoding: String, CaseIterable, Sendable, Codable, Identifiable, Hashable {
    case auto
    case utf8
    case gb18030
    case big5
    case shiftJIS
    case eucKR
    case cp866
    case windows1252
    case cp437

    public var id: String { rawValue }

    /// Concrete (non-auto) encodings suitable as fallback or explicit selection.
    public static let concreteEncodings: [FilenameEncoding] = [
        .utf8, .gb18030, .big5, .shiftJIS, .eucKR, .cp866, .windows1252, .cp437
    ]

    /// Legacy codepages scored by auto-detection when raw bytes are not valid UTF-8.
    public static let legacyDetectionCandidates: [FilenameEncoding] = [
        .gb18030, .shiftJIS, .big5, .eucKR, .cp866, .windows1252, .cp437
    ]

    public var displayName: String {
        switch self {
        case .auto: return "自动检测"
        case .utf8: return "UTF-8"
        case .gb18030: return "简体中文 (GB18030 / GBK)"
        case .big5: return "繁体中文 (Big5)"
        case .shiftJIS: return "日文 (Shift-JIS)"
        case .eucKR: return "韩文 (EUC-KR)"
        case .cp866: return "西里尔文 (CP866)"
        case .windows1252: return "西欧 (Windows-1252)"
        case .cp437: return "DOS (CP437)"
        }
    }

    public var shortName: String {
        switch self {
        case .auto: return "自动"
        case .utf8: return "UTF-8"
        case .gb18030: return "GB18030"
        case .big5: return "Big5"
        case .shiftJIS: return "Shift-JIS"
        case .eucKR: return "EUC-KR"
        case .cp866: return "CP866"
        case .windows1252: return "Win-1252"
        case .cp437: return "CP437"
        }
    }

    /// System `String.Encoding` resolved via `CFStringConvertEncodingToNSStringEncoding`.
    public var stringEncoding: String.Encoding {
        switch self {
        case .auto, .utf8:
            return .utf8
        case .gb18030:
            let cf = CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .big5:
            let cf = CFStringEncoding(CFStringEncodings.dosChineseTrad.rawValue)
            let ns = CFStringConvertEncodingToNSStringEncoding(cf)
            if ns != UInt(kCFStringEncodingInvalidId) {
                return String.Encoding(rawValue: ns)
            }
            let fallback = CFStringEncoding(CFStringEncodings.big5.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(fallback))
        case .shiftJIS:
            let cf = CFStringEncoding(CFStringEncodings.dosJapanese.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .eucKR:
            let cf = CFStringEncoding(CFStringEncodings.dosKorean.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .cp866:
            let cf = CFStringEncoding(CFStringEncodings.dosRussian.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .windows1252:
            let cf = CFStringEncoding(CFStringBuiltInEncodings.windowsLatin1.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        case .cp437:
            let cf = CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        }
    }

    /// Decodes raw bytes strictly using this concrete encoding. Returns `nil` if bytes are invalid for this encoding.
    public func decode(_ data: Data) -> String? {
        if data.isEmpty { return "" }
        if self == .utf8 || self == .auto {
            return String(data: data, encoding: .utf8)
        }
        guard let decoded = String(data: data, encoding: stringEncoding) else {
            return nil
        }
        // Reject lossy decoding that introduces Unicode replacement characters
        if decoded.contains("\u{FFFD}") {
            return nil
        }
        return decoded
    }

    /// Encodes a string into bytes using this concrete encoding (helpful for unit tests).
    public func encode(_ string: String) -> Data? {
        string.data(using: stringEncoding, allowLossyConversion: false)
    }
}
