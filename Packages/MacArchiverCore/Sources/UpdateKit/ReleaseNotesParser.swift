import Foundation

/// Lightweight block-level Markdown parser for GitHub Release Notes so headings, bullets,
/// and fenced code blocks render cleanly instead of showing raw `##` / `-` / ```` ``` ```` tokens.
public enum ReleaseNotesBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case bullet(text: String)
    case codeBlock(language: String?, code: String)
    case paragraph(text: String)
}

public enum ReleaseNotesParser {
    public static func parse(_ markdown: String) -> [ReleaseNotesBlock] {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var blocks: [ReleaseNotesBlock] = []
        var paragraphBuffer: [String] = []
        var inCodeFence = false
        var codeFenceLanguage: String?
        var codeBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.paragraph(text: joined))
            }
            paragraphBuffer.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if inCodeFence {
                if trimmed.hasPrefix("```") {
                    let code = codeBuffer.joined(separator: "\n")
                    blocks.append(.codeBlock(language: codeFenceLanguage, code: code))
                    inCodeFence = false
                    codeFenceLanguage = nil
                    codeBuffer.removeAll(keepingCapacity: true)
                } else {
                    codeBuffer.append(line)
                }
                continue
            }

            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                inCodeFence = true
                codeFenceLanguage = lang.isEmpty ? nil : lang
                codeBuffer.removeAll(keepingCapacity: true)
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if let (level, headingText) = parseHeading(trimmed) {
                flushParagraph()
                blocks.append(.heading(level: level, text: headingText))
                continue
            }

            if let bulletText = parseBullet(trimmed) {
                flushParagraph()
                blocks.append(.bullet(text: bulletText))
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        if inCodeFence {
            let code = codeBuffer.joined(separator: "\n")
            blocks.append(.codeBlock(language: codeFenceLanguage, code: code))
        }
        flushParagraph()

        return blocks
    }

    private static func parseHeading(_ line: String) -> (Int, String)? {
        var hashes = 0
        for ch in line {
            if ch == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard (1...6).contains(hashes) else { return nil }
        let afterHashes = line.dropFirst(hashes)
        guard afterHashes.first == " " else { return nil }
        let text = afterHashes.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private static func parseBullet(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }
        return nil
    }
}
