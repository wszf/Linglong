import SwiftUI
import AppKit
import Domain
import ArchiveKit

enum LinglongIconKind: String, CaseIterable, Identifiable, Sendable {
    // Toolbar / actions
    case open
    case extractAll
    case extractSelected
    case preview
    case verify
    case newArchive
    case settings
    case search
    case update

    // File types
    case folder
    case zip
    case sevenZ
    case rar
    case tarGz
    case genericFile
    case image
    case document
    case nestedArchive
    case splitArchive

    // Status
    case ready
    case inProgress
    case success
    case failure
    case encrypted
    case warning

    var id: String { rawValue }

    var chineseLabel: String {
        switch self {
        case .open: return "打开"
        case .extractAll: return "解压全部"
        case .extractSelected: return "解压选中"
        case .preview: return "预览"
        case .verify: return "测试完整性"
        case .newArchive: return "新建压缩包"
        case .settings: return "设置"
        case .search: return "搜索"
        case .update: return "软件更新"
        case .folder: return "文件夹"
        case .zip: return "ZIP"
        case .sevenZ: return "7Z"
        case .rar: return "RAR"
        case .tarGz: return "TAR / GZ"
        case .genericFile: return "通用文件"
        case .image: return "图片"
        case .document: return "文档"
        case .nestedArchive: return "嵌套压缩包"
        case .splitArchive: return "分卷包"
        case .ready: return "就绪"
        case .inProgress: return "进行中"
        case .success: return "成功"
        case .failure: return "失败"
        case .encrypted: return "加密 / 锁"
        case .warning: return "警告"
        }
    }

    static func forArchiveURL(_ url: URL) -> LinglongIconKind {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz")
            || lower.hasSuffix(".tar.bz2") || lower.hasSuffix(".tbz2")
            || lower.hasSuffix(".tar.xz") || lower.hasSuffix(".txz")
            || lower.hasSuffix(".tar") || lower.hasSuffix(".gz")
            || lower.hasSuffix(".bz2") || lower.hasSuffix(".xz") {
            return .tarGz
        }
        if lower.hasSuffix(".7z") || lower.contains(".7z.") {
            return .sevenZ
        }
        if lower.hasSuffix(".rar") || lower.contains(".part") && lower.hasSuffix(".rar") {
            return .rar
        }
        if lower.hasSuffix(".zip") || lower.hasSuffix(".zipx") || lower.hasSuffix(".jar") || lower.hasSuffix(".cbz") {
            return .zip
        }
        return .zip
    }

    static func forEntry(_ entry: ArchiveEntry) -> LinglongIconKind {
        if entry.isDirectory { return .folder }
        if NestedArchiveManager.isOpenableNestedArchive(entry: entry) {
            let lower = entry.name.lowercased()
            if lower.hasSuffix(".7z") { return .sevenZ }
            if lower.hasSuffix(".rar") { return .rar }
            if lower.hasSuffix(".tar.gz") || lower.hasSuffix(".tgz") || lower.hasSuffix(".tar") { return .tarGz }
            return .nestedArchive
        }
        let ext = (entry.name as NSString).pathExtension.lowercased()
        if ext.count == 3, ext.allSatisfy({ $0.isNumber }) {
            return .splitArchive
        }
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "svg", "ico", "psd":
            return .image
        case "pdf", "txt", "md", "markdown", "rtf", "doc", "docx", "pages", "xls", "xlsx", "numbers", "ppt", "pptx", "key", "csv", "json", "xml", "yaml", "yml":
            return .document
        default:
            return .genericFile
        }
    }
}

/// Crisp line icons on a 24 pt grid for Scheme B · 细作.
struct LinglongIconView: View {
    let kind: LinglongIconKind
    var size: CGFloat = 20
    var color: Color = .primary
    var accentColor: Color? = nil

    var body: some View {
        Canvas { context, canvas in
            let scale = min(canvas.width, canvas.height) / 24
            context.scaleBy(x: scale, y: scale)
            let weight: CGFloat = size <= 17 ? 1.8 : 1.65
            let stroke = StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round)

            func line(_ points: [(CGFloat, CGFloat)], closed: Bool = false) -> Path {
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: CGPoint(x: first.0, y: first.1))
                    for pt in points.dropFirst() { p.addLine(to: CGPoint(x: pt.0, y: pt.1)) }
                    if closed { p.closeSubpath() }
                }
            }
            func draw(_ path: Path, accent: Bool = false) {
                context.stroke(path, with: .color(accent ? (accentColor ?? color) : color), style: stroke)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, radius: CGFloat = 1.8) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius)
            }
            func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
            }
            func document() {
                var p = Path()
                p.move(to: CGPoint(x: 6, y: 2.5)); p.addLine(to: CGPoint(x: 14.5, y: 2.5))
                p.addLine(to: CGPoint(x: 20, y: 8)); p.addLine(to: CGPoint(x: 20, y: 20))
                p.addQuadCurve(to: CGPoint(x: 18.5, y: 21.5), control: CGPoint(x: 20, y: 21.5))
                p.addLine(to: CGPoint(x: 6, y: 21.5)); p.addQuadCurve(to: CGPoint(x: 4.5, y: 20), control: CGPoint(x: 4.5, y: 21.5))
                p.addLine(to: CGPoint(x: 4.5, y: 4)); p.addQuadCurve(to: CGPoint(x: 6, y: 2.5), control: CGPoint(x: 4.5, y: 2.5))
                p.closeSubpath(); draw(p)
                draw(line([(14.5, 3), (14.5, 8), (19.5, 8)]))
            }
            func folder(divided: Bool = false) {
                var p = Path()
                p.move(to: CGPoint(x: 4.5, y: 4)); p.addLine(to: CGPoint(x: 9.5, y: 4)); p.addLine(to: CGPoint(x: 12, y: 6.4))
                p.addLine(to: CGPoint(x: 20, y: 6.4)); p.addQuadCurve(to: CGPoint(x: 21.5, y: 8), control: CGPoint(x: 21.5, y: 6.4))
                p.addLine(to: CGPoint(x: 21.5, y: 19)); p.addQuadCurve(to: CGPoint(x: 20, y: 20.5), control: CGPoint(x: 21.5, y: 20.5))
                p.addLine(to: CGPoint(x: 4.5, y: 20.5)); p.addQuadCurve(to: CGPoint(x: 3, y: 19), control: CGPoint(x: 3, y: 20.5))
                p.addLine(to: CGPoint(x: 3, y: 5.5)); p.addQuadCurve(to: CGPoint(x: 4.5, y: 4), control: CGPoint(x: 3, y: 4)); p.closeSubpath()
                draw(p)
                if divided { draw(line([(3.3, 9), (21.2, 9)])) }
            }
            func layers(_ cx: CGFloat, _ cy: CGFloat, width: CGFloat = 6) {
                draw(line([(cx - width, cy), (cx, cy - 3), (cx + width, cy), (cx, cy + 3)], closed: true))
                draw(line([(cx - width, cy + 3.5), (cx, cy + 6.5), (cx + width, cy + 3.5)]))
            }
            func label(_ text: String, at y: CGFloat = 16.5, font: CGFloat = 6.3) {
                context.draw(Text(text).font(.system(size: font, weight: .semibold)).foregroundColor(color), at: CGPoint(x: 12, y: y))
            }

            switch kind {
            case .open: folder(divided: true)
            case .folder: folder()
            case .extractAll, .extractSelected:
                let tray = line([(3.5, 13.5), (3.5, 20.5), (20.5, 20.5), (20.5, 13.5)])
                if kind == .extractSelected {
                    context.stroke(tray, with: .color(color), style: StrokeStyle(lineWidth: weight, lineCap: .round, lineJoin: .round, dash: [2.5, 2.8]))
                } else { draw(tray) }
                draw(line([(12, 2.5), (12, 15), (7.5, 10.5)]))
                draw(line([(12, 15), (16.5, 10.5)]))
            case .preview:
                var eye = Path()
                eye.move(to: CGPoint(x: 1.8, y: 12))
                eye.addQuadCurve(to: CGPoint(x: 12, y: 5.2), control: CGPoint(x: 6, y: 5.2))
                eye.addQuadCurve(to: CGPoint(x: 22.2, y: 12), control: CGPoint(x: 18, y: 5.2))
                eye.addQuadCurve(to: CGPoint(x: 12, y: 18.8), control: CGPoint(x: 18, y: 18.8))
                eye.addQuadCurve(to: CGPoint(x: 1.8, y: 12), control: CGPoint(x: 6, y: 18.8)); eye.closeSubpath()
                draw(eye); draw(circle(12, 12, 3.2))
            case .verify:
                var shield = line([(12, 2), (20, 5), (20, 12)])
                shield.addQuadCurve(to: CGPoint(x: 12, y: 22), control: CGPoint(x: 20, y: 18))
                shield.addQuadCurve(to: CGPoint(x: 4, y: 12), control: CGPoint(x: 4, y: 18))
                shield.addLine(to: CGPoint(x: 4, y: 5)); shield.closeSubpath()
                draw(shield); draw(line([(8, 11.5), (11, 14.5), (16, 9.5)]))
            case .newArchive:
                draw(line([(3, 7), (6, 2.8), (18, 2.8), (21, 7), (21, 20.5), (3, 20.5)], closed: true))
                draw(line([(3, 7), (21, 7)])); draw(line([(12, 10.5), (12, 17.5)])); draw(line([(8.5, 14), (15.5, 14)]))
            case .settings:
                var gear = Path()
                for i in 0..<64 {
                    let angle = CGFloat(i) * .pi / 32 - .pi / 2
                    let sector = i % 8
                    let radius: CGFloat = sector == 0 || sector == 7 ? 10 : (sector == 1 || sector == 6 ? 9.2 : 7.8)
                    let pt = CGPoint(x: 12 + cos(angle) * radius, y: 12 + sin(angle) * radius)
                    if i == 0 { gear.move(to: pt) } else { gear.addLine(to: pt) }
                }
                gear.closeSubpath(); draw(gear); draw(circle(12, 12, 3.3))
            case .search:
                draw(circle(10.1, 10.1, 7.3)); draw(line([(15.5, 15.5), (21.5, 21.5)]))
            case .update:
                var topArc = Path()
                topArc.addArc(center: CGPoint(x: 12, y: 12), radius: 8.4, startAngle: .degrees(-150), endAngle: .degrees(-25), clockwise: false)
                draw(topArc)
                draw(line([(19.6, 4.4), (19.6, 8.4), (15.6, 8.1)]))
                var bottomArc = Path()
                bottomArc.addArc(center: CGPoint(x: 12, y: 12), radius: 8.4, startAngle: .degrees(30), endAngle: .degrees(155), clockwise: false)
                draw(bottomArc)
                draw(line([(4.4, 19.6), (4.4, 15.6), (8.4, 15.9)]))
            case .zip:
                document()
                draw(line([(10.7, 3.2), (10.7, 13)]), accent: true)
                for y in stride(from: CGFloat(5), through: 12, by: 2.6) { draw(line([(10, y), (12.5, y)]), accent: true) }
                draw(box(10, 14, 3, 3.6, radius: 1), accent: true)
            case .sevenZ: document(); label("7Z")
            case .rar: document(); label("RAR", font: 5.5)
            case .tarGz: document(); layers(12, 13, width: 5)
            case .genericFile: document()
            case .image:
                draw(box(2.5, 3.5, 19, 17, radius: 1.8))
                draw(circle(8, 8.4, 1.5)); draw(line([(3, 18), (8.5, 12), (12, 15.5), (16, 10.5), (21, 17)]))
            case .document:
                document(); draw(line([(8, 11.5), (16, 11.5)])); draw(line([(8, 15), (16, 15)])); draw(line([(8, 18.5), (13, 18.5)]))
            case .nestedArchive:
                document()
                draw(box(8, 10.5, 8.5, 7.8, radius: 1))
                draw(line([(8.3, 13), (16.2, 13)]))
                draw(line([(11, 15.6), (13.5, 15.6)]))
            case .splitArchive:
                draw(line([(8, 2.5), (20, 2.5), (21.5, 4), (21.5, 17.5)]))
                draw(line([(5.2, 5.4), (17.2, 5.4), (18.7, 6.9), (18.7, 20)]))
                draw(box(2.5, 8.3, 13.5, 13.2, radius: 1.6))
            case .ready: draw(circle(12, 12, 9))
            case .inProgress:
                context.stroke(circle(12, 12, 9), with: .color(color.opacity(0.25)), style: stroke)
                var arc = Path(); arc.addArc(center: CGPoint(x: 12, y: 12), radius: 9, startAngle: .degrees(-85), endAngle: .degrees(70), clockwise: false); draw(arc)
            case .success:
                draw(circle(12, 12, 9)); draw(line([(7.5, 12), (10.7, 15.2), (16.5, 8.8)]))
            case .failure:
                draw(circle(12, 12, 9)); draw(line([(8.5, 8.5), (15.5, 15.5)])); draw(line([(15.5, 8.5), (8.5, 15.5)]))
            case .encrypted:
                var shackle = Path(); shackle.move(to: CGPoint(x: 7, y: 10)); shackle.addLine(to: CGPoint(x: 7, y: 7))
                shackle.addArc(center: CGPoint(x: 12, y: 7), radius: 5, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                shackle.addLine(to: CGPoint(x: 17, y: 10)); draw(shackle)
                draw(box(3.5, 10, 17, 11, radius: 1.8)); draw(line([(12, 14), (12, 17)]))
            case .warning:
                draw(line([(12, 2.6), (22, 20.5), (2, 20.5)], closed: true))
                draw(line([(12, 8.5), (12, 13.5)])); draw(circle(12, 17, 0.2))
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(kind.chineseLabel)
    }
}

/// Renders `LinglongIconView` into cached template `NSImage` instances for AppKit views
/// (`DirectoryOutlineView`, `EntryTableView`), so `contentTintColor` dynamically tracks Light/Dark copper & slate.
@MainActor
enum LinglongNSIconRenderer {
    private static var cache: [String: NSImage] = [:]

    static func templateImage(for kind: LinglongIconKind, size: CGFloat = 18) -> NSImage {
        let key = "\(kind.rawValue)-\(Int(size))"
        if let cached = cache[key] {
            return cached
        }
        let renderer = ImageRenderer(
            content: LinglongIconView(kind: kind, size: size, color: .black)
        )
        renderer.scale = 2.0
        let image: NSImage
        if let cgImage = renderer.cgImage {
            image = NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
            image.isTemplate = true
        } else {
            image = NSImage(systemSymbolName: "doc", accessibilityDescription: kind.chineseLabel) ?? NSImage()
            image.isTemplate = true
        }
        cache[key] = image
        return image
    }
}
