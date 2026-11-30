import Foundation
import CoreFoundation
import Domain

public struct FilenameEncodingDetectionResult: Sendable, Equatable {
    public let resolvedEncoding: FilenameEncoding
    public let usedFallback: Bool
    public let confidenceScore: Double

    public init(resolvedEncoding: FilenameEncoding, usedFallback: Bool, confidenceScore: Double) {
        self.resolvedEncoding = resolvedEncoding
        self.usedFallback = usedFallback
        self.confidenceScore = confidenceScore
    }
}

/// Whole-archive joint filename encoding detector for legacy non-UTF-8 ZIP archives (D3).
/// Relies strictly on macOS CoreFoundation / Foundation encodings (no Python/chardet, no `7zz -mcp`).
public struct FilenameEncodingDetector: Sendable {
    private static let confidenceThreshold: Double = 1.5

    public init() {}

    /// Jointly scores all non-UTF-8 raw byte filenames in a ZIP archive and picks the highest-confidence encoding,
    /// falling back to `fallbackEncoding` (default `.gb18030`) when below threshold.
    public func detectEncoding(
        for rawEntries: [ZipCentralDirectoryEntry],
        fallbackEncoding: FilenameEncoding = .gb18030
    ) -> FilenameEncodingDetectionResult {
        let nonUnicodeByteSlices = rawEntries
            .filter { !$0.hasDefinitiveUnicodeName }
            .map(\.rawFileNameBytes)

        // All entries are already ASCII / UTF-8 flagged / 0x7075 / valid UTF-8
        guard !nonUnicodeByteSlices.isEmpty else {
            return FilenameEncodingDetectionResult(
                resolvedEncoding: .utf8,
                usedFallback: false,
                confidenceScore: 100.0
            )
        }

        let effectiveFallback = (fallbackEncoding == .auto) ? .gb18030 : fallbackEncoding
        return detectEncoding(forByteSamples: nonUnicodeByteSlices, fallbackEncoding: effectiveFallback)
    }

    public func detectEncoding(
        forByteSamples samples: [Data],
        fallbackEncoding: FilenameEncoding = .gb18030
    ) -> FilenameEncodingDetectionResult {
        guard !samples.isEmpty else {
            return FilenameEncodingDetectionResult(resolvedEncoding: .utf8, usedFallback: false, confidenceScore: 100.0)
        }

        let effectiveFallback = (fallbackEncoding == .auto) ? .gb18030 : fallbackEncoding

        var bestEncoding: FilenameEncoding?
        var bestScore: Double = -Double.infinity
        var secondBestScore: Double = -Double.infinity

        for candidate in FilenameEncoding.legacyDetectionCandidates {
            guard let score = scoreJointly(samples: samples, encoding: candidate) else {
                continue
            }
            if score > bestScore {
                secondBestScore = bestScore
                bestScore = score
                bestEncoding = candidate
            } else if score > secondBestScore {
                secondBestScore = score
            }
        }

        guard let winner = bestEncoding, bestScore >= Self.confidenceThreshold else {
            return FilenameEncodingDetectionResult(
                resolvedEncoding: effectiveFallback,
                usedFallback: true,
                confidenceScore: bestScore.isFinite ? bestScore : 0
            )
        }

        // If winner and runner-up are essentially tied (e.g. a single ambiguous 2-byte name),
        // prefer fallback if it's one of the close contenders and flag fallback usage.
        if secondBestScore.isFinite && (bestScore - secondBestScore) < 0.35 {
            if let fbScore = scoreJointly(samples: samples, encoding: effectiveFallback),
               (bestScore - fbScore) < 0.5 {
                return FilenameEncodingDetectionResult(
                    resolvedEncoding: effectiveFallback,
                    usedFallback: true,
                    confidenceScore: fbScore
                )
            }
        }

        return FilenameEncodingDetectionResult(
            resolvedEncoding: winner,
            usedFallback: false,
            confidenceScore: bestScore
        )
    }

    /// Evaluates whether already-decoded archive entry names still look garbled (mojibake).
    public func looksGarbled(paths: [String], usedFallback: Bool) -> Bool {
        if usedFallback { return true }
        var suspiciousCount = 0
        var nonASCIICount = 0

        for path in paths {
            for scalar in path.unicodeScalars {
                let v = scalar.value
                if v >= 0x80 {
                    nonASCIICount += 1
                    if v == 0xFFFD || (v >= 0xE000 && v <= 0xF8FF) || (v >= 0x0080 && v <= 0x009F) || (v >= 0x2500 && v <= 0x257F) {
                        suspiciousCount += 1
                    }
                }
            }
        }
        guard nonASCIICount > 0 else { return false }
        return suspiciousCount > 0 && (Double(suspiciousCount) / Double(nonASCIICount) >= 0.15)
    }

    // MARK: - Joint Scoring Heuristics

    private func scoreJointly(samples: [Data], encoding: FilenameEncoding) -> Double? {
        var totalScore: Double = 0
        var nonASCIIScalars = 0

        for sample in samples {
            guard let decoded = encoding.decode(sample) else {
                // Hard failure: encoding cannot decode all entries losslessly
                return nil
            }
            let (entryScore, nonASCII) = scoreDecodedString(decoded, rawBytes: sample, encoding: encoding)
            totalScore += entryScore
            nonASCIIScalars += nonASCII
        }

        guard nonASCIIScalars > 0 else { return 0 }
        return totalScore / Double(nonASCIIScalars)
    }

    private func scoreDecodedString(_ text: String, rawBytes: Data, encoding: FilenameEncoding) -> (Double, Int) {
        var score: Double = 0
        var nonASCII = 0

        // Byte-level structural bonus for CJK codepages
        switch encoding {
        case .gb18030:
            score += gb2312ByteBonus(rawBytes)
        case .shiftJIS:
            score += shiftJISByteBonus(rawBytes)
        case .big5:
            score += big5ByteBonus(rawBytes)
        case .eucKR:
            score += eucKRByteBonus(rawBytes)
        default:
            break
        }

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v < 0x80 {
                // Control characters in filenames are a very strong negative signal
                if v < 0x20 || v == 0x7F {
                    score -= 10.0
                }
                continue
            }

            nonASCII += 1

            // C1 controls / PUA / replacement char -> garbage
            if (v >= 0x0080 && v <= 0x009F) || (v >= 0xE000 && v <= 0xF8FF) || v == 0xFFFD {
                score -= 8.0
                continue
            }

            // Box-drawing & block elements (classic CP437 misdecoding of CJK bytes)
            if v >= 0x2500 && v <= 0x259F {
                score -= 5.0
                continue
            }

            switch encoding {
            case .gb18030:
                if v >= 0x4E00 && v <= 0x9FFF {
                    score += 2.6
                } else if (v >= 0x3000 && v <= 0x303F) || (v >= 0xFF01 && v <= 0xFF5E) {
                    score += 1.5
                } else if v >= 0x3400 && v <= 0x4DBF {
                    score += 0.2
                } else {
                    score -= 1.0
                }

            case .big5:
                if v >= 0x4E00 && v <= 0x9FFF {
                    score += 2.2
                } else if (v >= 0x3000 && v <= 0x303F) || (v >= 0xFF01 && v <= 0xFF5E) {
                    score += 1.2
                } else {
                    score -= 1.2
                }

            case .shiftJIS:
                // Hiragana & Katakana are uniquely strong Shift-JIS signals
                if (v >= 0x3040 && v <= 0x309F) || (v >= 0x30A0 && v <= 0x30FF) {
                    score += 4.5
                } else if v >= 0x4E00 && v <= 0x9FFF {
                    score += 2.1
                } else if v >= 0xFF61 && v <= 0xFF9F {
                    // Half-width katakana often appears when GBK/UTF-8 is misread as Shift-JIS
                    score -= 1.5
                } else if (v >= 0x3000 && v <= 0x303F) || (v >= 0xFF01 && v <= 0xFF5E) {
                    score += 1.2
                } else {
                    score -= 1.0
                }

            case .eucKR:
                // Hangul syllables are uniquely strong EUC-KR signals
                if v >= 0xAC00 && v <= 0xD7AF {
                    score += 4.5
                } else if v >= 0x4E00 && v <= 0x9FFF {
                    score += 1.2
                } else {
                    score -= 1.5
                }

            case .cp866:
                if v >= 0x0400 && v <= 0x04FF {
                    score += 2.8
                } else {
                    score -= 2.5
                }

            case .windows1252:
                // Single-byte Latin-1 decodes almost anything; keep modest weight so it wins for genuine European accents
                // without beating valid multi-byte CJK/Cyrillic.
                if (v >= 0x00C0 && v <= 0x00FF) && v != 0x00D7 && v != 0x00F7 {
                    score += 1.1
                } else {
                    score -= 1.8
                }

            case .cp437:
                if v >= 0x00C0 && v <= 0x00FF {
                    score += 0.6
                } else {
                    score -= 2.2
                }

            case .auto, .utf8:
                break
            }
        }

        // Check if strict GB2312 (Level-1/2 Simplified Chinese) decodes the raw bytes cleanly
        if encoding == .gb18030 {
            let cfGB2312 = CFStringEncoding(CFStringEncodings.GB_2312_80.rawValue)
            let gb2312Enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfGB2312))
            if let strict = String(data: rawBytes, encoding: gb2312Enc), !strict.contains("\u{FFFD}") {
                score += Double(nonASCII) * 0.9
            }
        }

        return (score, nonASCII)
    }

    /// Rewards bytes falling in GB2312 Level-1 common Simplified Chinese Hanzi (`0xB0..0xD7`, `0xA1..0xFE`).
    private func gb2312ByteBonus(_ data: Data) -> Double {
        var bonus: Double = 0
        var i = 0
        let bytes = Array(data)
        while i < bytes.count {
            let b1 = bytes[i]
            if b1 < 0x80 {
                i += 1
                continue
            }
            if i + 1 < bytes.count {
                let b2 = bytes[i + 1]
                if (0xB0...0xD7).contains(b1) && (0xA1...0xFE).contains(b2) {
                    bonus += 1.2
                } else if (0x81...0xFE).contains(b1) && (0x40...0xFE).contains(b2) && b2 != 0x7F {
                    bonus += 0.3
                }
                i += 2
            } else {
                bonus -= 4.0
                i += 1
            }
        }
        return bonus
    }

    /// Rewards Shift-JIS Kana (`0x829F..0x8396`) and JIS Level-1 Kanji (`0x889F..0x9872`), penalizes stray half-width kana.
    private func shiftJISByteBonus(_ data: Data) -> Double {
        var bonus: Double = 0
        var i = 0
        let bytes = Array(data)
        while i < bytes.count {
            let b1 = bytes[i]
            if b1 < 0x80 {
                i += 1
                continue
            }
            if (0xA1...0xDF).contains(b1) {
                // Single-byte half-width kana; suspicious unless mixed with full-width kana
                bonus -= 0.8
                i += 1
            } else if ((0x81...0x9F).contains(b1) || (0xE0...0xFC).contains(b1)) && i + 1 < bytes.count {
                let b2 = bytes[i + 1]
                if (b1 == 0x82 && (0x9F...0xF1).contains(b2)) || (b1 == 0x83 && (0x40...0x96).contains(b2)) {
                    bonus += 1.6
                } else if (0x88...0x98).contains(b1) && ((0x40...0x7E).contains(b2) || (0x80...0xFC).contains(b2)) {
                    bonus += 0.9
                }
                i += 2
            } else {
                bonus -= 4.0
                i += 1
            }
        }
        return bonus
    }

    /// Rewards Big5 Level-1 Traditional Chinese Hanzi (`0xA4..0xC6`, `0x40..0x7E` or `0xA1..0xFE`).
    private func big5ByteBonus(_ data: Data) -> Double {
        var bonus: Double = 0
        var i = 0
        let bytes = Array(data)
        while i < bytes.count {
            let b1 = bytes[i]
            if b1 < 0x80 {
                i += 1
                continue
            }
            if i + 1 < bytes.count {
                let b2 = bytes[i + 1]
                if (0xA4...0xC6).contains(b1) && ((0x40...0x7E).contains(b2) || (0xA1...0xFE).contains(b2)) {
                    bonus += 0.8
                }
                i += 2
            } else {
                bonus -= 4.0
                i += 1
            }
        }
        return bonus
    }

    /// Rewards EUC-KR Hangul syllables (`0xB0..0xC8`, `0xA1..0xFE`).
    private func eucKRByteBonus(_ data: Data) -> Double {
        var bonus: Double = 0
        var i = 0
        let bytes = Array(data)
        while i < bytes.count {
            let b1 = bytes[i]
            if b1 < 0x80 {
                i += 1
                continue
            }
            if i + 1 < bytes.count {
                let b2 = bytes[i + 1]
                if (0xB0...0xC8).contains(b1) && (0xA1...0xFE).contains(b2) {
                    bonus += 1.0
                }
                i += 2
            } else {
                bonus -= 4.0
                i += 1
            }
        }
        return bonus
    }
}
