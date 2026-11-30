import SwiftUI
import AppKit

/// Scheme B · 细作 (Precise) design palette — warm maple, ivory paper (or warm dark slate), and brushed copper.
struct LinglongPalette: Sendable {
    let isDark: Bool

    init(colorScheme: ColorScheme) {
        self.isDark = (colorScheme == .dark)
    }

    init(isDark: Bool) {
        self.isDark = isDark
    }

    var windowBackground: Color { Color(hex: isDark ? 0x1C1A18 : 0xFFFAF6) }
    var windowBackgroundSecondary: Color { Color(hex: isDark ? 0x242322 : 0xF7F1E8) }
    var sidebarBackground: Color { Color(hex: isDark ? 0x242322 : 0xF9F4ED) }
    var cardSurface: Color { Color(hex: isDark ? 0x282625 : 0xFFFDF9) }
    var elevatedSurface: Color { Color(hex: isDark ? 0x333130 : 0xFFFCF8) }
    var hairline: Color { Color(hex: isDark ? 0x4D4945 : 0xDDD6CD).opacity(isDark ? 0.72 : 0.90) }
    var glassBorder: Color { Color(hex: isDark ? 0x57514B : 0xD9D0C5) }
    var rowAlternate: Color { Color(hex: isDark ? 0xFFFFFF : 0x75634D).opacity(0.025) }
    var rowSelected: Color { Color(hex: isDark ? 0x5B422B : 0xF0DDC7) }
    var rowSelectedInactive: Color { Color(hex: isDark ? 0x3E332A : 0xF3E7D8) }
    var copper: Color { Color(hex: isDark ? 0xC99A5A : 0xB08345) }
    var copperDeep: Color { Color(hex: isDark ? 0xB08750 : 0x9C6F35) }
    var copperLight: Color { Color(hex: isDark ? 0xDBB37B : 0xC4893A) }
    var copperWash: Color { copper.opacity(isDark ? 0.16 : 0.10) }
    var ivory: Color { Color(hex: 0xFFF8E9) }
    var textPrimary: Color { Color(hex: isDark ? 0xF5F1EC : 0x24211E) }
    var textSecondary: Color { Color(hex: isDark ? 0xB9B3AC : 0x77716B) }
    var textTertiary: Color { Color(hex: isDark ? 0x8E8983 : 0x9B938B) }
    var warningWash: Color { Color(hex: isDark ? 0xC99A5A : 0xC4893A).opacity(isDark ? 0.16 : 0.12) }
    var warningText: Color { Color(hex: isDark ? 0xE2B26B : 0x9A6321) }
    var dangerText: Color { Color(hex: isDark ? 0xE57368 : 0xB83B2E) }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 255) / 255,
            green: Double((hex >> 8) & 255) / 255,
            blue: Double(hex & 255) / 255,
            opacity: alpha
        )
    }
}

/// Dynamic AppKit colors matching Scheme B · 细作 for `NSOutlineView` and `NSTableView`.
enum LinglongNSColors {
    private static func dynamic(lightHex: UInt32, lightAlpha: CGFloat = 1, darkHex: UInt32, darkAlpha: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? darkHex : lightHex
            let alpha = isDark ? darkAlpha : lightAlpha
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255,
                alpha: alpha
            )
        }
    }

    static let windowBackground = dynamic(lightHex: 0xFFFAF6, darkHex: 0x1C1A18)
    static let windowBackgroundSecondary = dynamic(lightHex: 0xF7F1E8, darkHex: 0x242322)
    static let sidebarBackground = dynamic(lightHex: 0xF9F4ED, darkHex: 0x242322)
    static let hairline = dynamic(lightHex: 0xDDD6CD, lightAlpha: 0.90, darkHex: 0x4D4945, darkAlpha: 0.72)
    static let rowSelected = dynamic(lightHex: 0xF0DDC7, darkHex: 0x5B422B)
    static let rowSelectedInactive = dynamic(lightHex: 0xF3E7D8, darkHex: 0x3E332A)
    static let copper = dynamic(lightHex: 0xB08345, darkHex: 0xC99A5A)
    static let copperDeep = dynamic(lightHex: 0x9C6F35, darkHex: 0xB08750)
    static let copperWash = dynamic(lightHex: 0xB08345, lightAlpha: 0.12, darkHex: 0xC99A5A, darkAlpha: 0.20)
    static let copperBorder = dynamic(lightHex: 0xB08345, lightAlpha: 0.35, darkHex: 0xC99A5A, darkAlpha: 0.42)
    static let textPrimary = dynamic(lightHex: 0x24211E, darkHex: 0xF5F1EC)
    static let textSecondary = dynamic(lightHex: 0x77716B, darkHex: 0xB9B3AC)
    static let textTertiary = dynamic(lightHex: 0x9B938B, darkHex: 0x8E8983)
}

/// Custom `NSTableRowView` drawing Scheme B's soft copper rounded selection highlight
/// without inverting text color to white.
final class LinglongTableRowView: NSTableRowView {
    var horizontalInset: CGFloat = 6
    var verticalInset: CGFloat = 1.5
    var cornerRadius: CGFloat = 7
    var showsBottomHairline: Bool = false
    var hairlineInset: CGFloat = 10

    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        .normal
    }

    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let selectionRect = bounds.insetBy(dx: horizontalInset, dy: verticalInset)
        let path = NSBezierPath(roundedRect: selectionRect, xRadius: cornerRadius, yRadius: cornerRadius)
        let color = isEmphasized ? LinglongNSColors.rowSelected : LinglongNSColors.rowSelectedInactive
        color.setFill()
        path.fill()
    }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard showsBottomHairline && !isSelected else { return }
        LinglongNSColors.hairline.setFill()
        let lineRect = NSRect(
            x: hairlineInset,
            y: bounds.maxY - 0.65,
            width: max(0, bounds.width - hairlineInset * 2),
            height: 0.65
        )
        lineRect.fill()
    }
}

struct LinglongHairline: View {
    let palette: LinglongPalette
    var vertical: Bool = false

    var body: some View {
        if vertical {
            Rectangle()
                .fill(palette.hairline)
                .frame(width: 0.65)
        } else {
            Rectangle()
                .fill(palette.hairline)
                .frame(height: 0.65)
        }
    }
}

struct LinglongButtonStyle: ButtonStyle {
    let palette: LinglongPalette
    var primary: Bool = false
    var compact: Bool = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .medium))
            .foregroundStyle(primary ? Color.white : palette.textPrimary)
            .padding(.horizontal, compact ? 11 : 15)
            .frame(height: compact ? 28 : 34)
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(primary ? palette.copper : palette.elevatedSurface)
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.black.opacity(0.08))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(primary ? palette.copperDeep.opacity(0.7) : palette.glassBorder, lineWidth: 0.65)
            )
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(primary ? 0.14 : 0.08), lineWidth: 0.7)
            }
            .opacity(enabled ? 1 : 0.42)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct LinglongCheckbox: View {
    @Binding var isOn: Bool
    let title: String
    var subtitle: String? = nil
    let palette: LinglongPalette
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Toggle("", isOn: $isOn)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .tint(palette.copper)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(isEnabled ? palette.textPrimary : palette.textTertiary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

struct LinglongRadioRow: View {
    let isSelected: Bool
    let title: String
    var subtitle: String? = nil
    let palette: LinglongPalette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Circle()
                    .fill(isSelected ? palette.copper : palette.elevatedSurface)
                    .frame(width: 14, height: 14)
                    .overlay(
                        Circle()
                            .strokeBorder(isSelected ? palette.copperDeep : palette.textTertiary, lineWidth: 0.8)
                    )
                    .overlay {
                        if isSelected {
                            Circle()
                                .fill(.white)
                                .frame(width: 5, height: 5)
                        }
                    }
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct LinglongToggleSwitch: View {
    @Binding var isOn: Bool
    let palette: LinglongPalette

    var body: some View {
        Toggle("", isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(palette.copper)
            .accessibilityValue(isOn ? "开启" : "关闭")
    }
}

struct CheckmarkShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.midY))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.38, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}

struct ChevronShape: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}
