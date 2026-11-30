import SwiftUI

/// Code-native light maple slide-box emblem (Scheme B · 细作).
/// Supports:
/// - `opening`: diagonal sliding drawer extension (`0...1`) for static display & loading cycle
/// - `lidLift`: gentle upward lift of the maple top cap (`0...1`) for Extraction Animation 2
/// - `fileSettlePhase`: restrained settling motion of ivory file sheets (`0...1`) while lid is lifted
struct WoodSlideBoxEmblem: View {
    var opening: Double = 0.45
    var handleLight: Double = 0
    var lidLift: Double = 0
    var fileSettlePhase: Double = 0
    var showSettlingFiles: Bool = false
    var detail: Bool = true

    var body: some View {
        Canvas { context, size in
            // Extra vertical headroom when lid lifts so the raised cap never clips
            let virtualWidth: CGFloat = 265
            let virtualHeight: CGFloat = 212
            let scale = min(size.width / virtualWidth, size.height / virtualHeight)
            let origin = CGPoint(
                x: (size.width - virtualWidth * scale) / 2,
                y: (size.height - virtualHeight * scale) / 2 + 16 * scale
            )
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: scale, y: scale)

            let amount = CGFloat(AnimationCurves.clamp01(opening))
            let lift = CGFloat(AnimationCurves.clamp01(lidLift))
            let liftY = -lift * 24
            let dx = amount * 27
            let dy = amount * 17

            let border = Color(hex: 0xBA8C59)
            let mapleTop = [Color(hex: 0xFFF0D8), Color(hex: 0xF2D3AA)]
            let mapleSide = [Color(hex: 0xE5BC8D), Color(hex: 0xD8A875)]
            let mapleFront = [Color(hex: 0xF5D8B2), Color(hex: 0xE8BD8D)]

            func polygon(_ pts: [CGPoint]) -> Path {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    for pt in pts.dropFirst() { p.addLine(to: pt) }
                    p.closeSubpath()
                }
            }
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            func plane(_ pts: [CGPoint], _ colors: [Color], from: CGPoint, to: CGPoint, rim: Bool = true) {
                let path = polygon(pts)
                context.fill(path, with: .linearGradient(Gradient(colors: colors), startPoint: from, endPoint: to))
                if rim {
                    context.stroke(path, with: .color(border.opacity(0.42)), style: StrokeStyle(lineWidth: 0.65, lineJoin: .round))
                }
            }
            func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, width: CGFloat = 0.65) {
                var path = Path()
                path.move(to: a)
                path.addLine(to: b)
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
            }

            // Contact shadow only — no glow or particles.
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: 6))
            shadowContext.fill(
                polygon([point(20, 122), point(97, 165 + dy), point(247 + dx, 123 + dy), point(157, 82)]),
                with: .color(Color(hex: 0x654424).opacity(0.15))
            )

            // When the lid lifts, reveal the warm interior cavity of the maple carcass.
            if lift > 0.01 {
                let cavity = [point(24, 54), point(151, 18), point(217, 57), point(89, 93)]
                plane(
                    cavity,
                    [Color(hex: 0xD3B795), Color(hex: 0xB89166)],
                    from: point(120, 20),
                    to: point(120, 93),
                    rim: true
                )
            }

            // Left side of the carcass; the front is a dark, shallow drawer opening.
            plane(
                [point(20, 56), point(88, 97), point(88, 155), point(20, 114)],
                mapleSide,
                from: point(32, 58),
                to: point(72, 154)
            )
            plane(
                [point(88, 97), point(221, 59), point(221, 119), point(88, 155)],
                [Color(hex: 0x8C6239), Color(hex: 0xB88B5C)],
                from: point(95, 99),
                to: point(175, 150)
            )

            // Ivory drawer interior, exposed as the drawer slides diagonally forward.
            let backLeft = point(91, 108)
            let backRight = point(217, 72)
            let frontLeft = point(91 + dx, 108 + dy)
            let frontRight = point(217 + dx, 72 + dy)
            plane(
                [backLeft, backRight, frontRight, frontLeft],
                [Color(hex: 0xD9CBB4), Color(hex: 0xFFF9EB)],
                from: backLeft,
                to: frontRight
            )

            // Slender maple rails frame the paper liner.
            plane(
                [point(88, 102), point(94, 105), point(94 + dx, 105 + dy), point(88 + dx, 102 + dy)],
                mapleTop,
                from: point(88, 102),
                to: frontLeft
            )
            plane(
                [point(215, 66), point(221, 69), point(221 + dx, 69 + dy), point(215 + dx, 66 + dy)],
                mapleTop,
                from: backRight,
                to: frontRight
            )

            // Drawer front panel.
            let panelTopLeft = point(88 + dx, 106 + dy)
            let panelTopRight = point(221 + dx, 68 + dy)
            let panelBottomRight = point(221 + dx, 115 + dy)
            let panelBottomLeft = point(88 + dx, 153 + dy)
            plane(
                [panelTopLeft, panelTopRight, panelBottomRight, panelBottomLeft],
                mapleFront,
                from: point(151 + dx, 87 + dy),
                to: point(165 + dx, 145 + dy)
            )
            line(panelTopLeft, panelTopRight, .white.opacity(0.65), width: 1.3)
            line(point(91 + dx, 148 + dy), point(219 + dx, 112 + dy), border.opacity(0.22))

            // Restrained settling file sheets between the open cavity and raised lid (Extraction Animation 2).
            if showSettlingFiles && lift > 0.05 {
                let sheetOpacity = Double(min(1, lift * 1.4))
                for index in 0..<3 {
                    let phaseOffset = (fileSettlePhase + Double(index) * 0.33).truncatingRemainder(dividingBy: 1.0)
                    let eased = AnimationCurves.easeOutCubic(phaseOffset)
                    // Each ivory sheet rises cleanly out of the box and settles gently into place
                    let sheetRise = CGFloat(eased) * (10 + lift * 10)
                    let sheetAlpha = sheetOpacity * (phaseOffset < 0.15 ? (phaseOffset / 0.15) : (phaseOffset > 0.82 ? (1 - phaseOffset) / 0.18 : 1.0))
                    let ox = CGFloat(index - 1) * 14
                    let oy = CGFloat(index) * 2.5 - sheetRise
                    let sheetPts = [
                        point(74 + ox, 54 + oy),
                        point(144 + ox, 34 + oy),
                        point(178 + ox, 54 + oy),
                        point(108 + ox, 74 + oy),
                    ]
                    var sheetCtx = context
                    sheetCtx.opacity = max(0, min(1, sheetAlpha))
                    let sheetPath = polygon(sheetPts)
                    sheetCtx.fill(
                        sheetPath,
                        with: .linearGradient(
                            Gradient(colors: [Color(hex: 0xFFFDF7), Color(hex: 0xF5E7CE)]),
                            startPoint: sheetPts[0],
                            endPoint: sheetPts[2]
                        )
                    )
                    sheetCtx.stroke(
                        sheetPath,
                        with: .color(Color(hex: 0xB08345).opacity(0.55)),
                        style: StrokeStyle(lineWidth: 0.75, lineJoin: .round)
                    )
                    // Subtle copper rule line on the file sheet
                    var rule = Path()
                    rule.move(to: point(92 + ox, 55 + oy))
                    rule.addLine(to: point(142 + ox, 41 + oy))
                    sheetCtx.stroke(rule, with: .color(Color(hex: 0xC4893A).opacity(0.45)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
                }
            }

            // Cap / sliding-box lid (lifts smoothly along Y when `lidLift > 0`).
            let lid = [
                point(20, 52 + liftY),
                point(152, 15 + liftY),
                point(221, 56 + liftY),
                point(88, 94 + liftY),
            ]
            if lift > 0.02 {
                // Soft underside shadow cast onto carcass when lid is lifted
                var lidShadow = context
                lidShadow.addFilter(.blur(radius: 3.5))
                lidShadow.fill(
                    polygon([point(24, 54), point(150, 19), point(216, 58), point(89, 94)]),
                    with: .color(Color(hex: 0x5C3D1E).opacity(0.14 * Double(1 - lift * 0.45)))
                )
            }
            plane(lid, mapleTop, from: point(110, 26 + liftY), to: point(115, 94 + liftY))
            plane(
                [point(20, 52 + liftY), point(88, 94 + liftY), point(88, 102 + liftY), point(20, 61 + liftY)],
                [Color(hex: 0xF3D0A4), Color(hex: 0xE8BD8D)],
                from: point(20, 52 + liftY),
                to: point(88, 102 + liftY)
            )
            plane(
                [point(88, 94 + liftY), point(221, 56 + liftY), point(221, 63 + liftY), point(88, 102 + liftY)],
                [Color(hex: 0xF6DBB7), Color(hex: 0xD7AA77)],
                from: point(152, 66 + liftY),
                to: point(151, 102 + liftY)
            )
            line(point(22, 52 + liftY), point(153, 16 + liftY), .white.opacity(0.8), width: 1)
            line(point(89, 94 + liftY), point(220, 57 + liftY), .white.opacity(0.8), width: 0.9)

            if detail {
                var grainContext = context
                grainContext.clip(to: polygon(lid))
                for i in 0..<25 {
                    let v = CGFloat(i) * 3.4
                    var grain = Path()
                    grain.move(to: point(8, 53 + liftY + v))
                    grain.addCurve(
                        to: point(244, -8 + liftY + v),
                        control1: point(90, 28 + liftY + v + sin(Double(i)) * 2),
                        control2: point(135, 26 + liftY + v)
                    )
                    grainContext.stroke(
                        grain,
                        with: .color(Color(hex: i % 3 == 0 ? 0xBE8C55 : 0xFFFFFF).opacity(i % 3 == 0 ? 0.13 : 0.22)),
                        lineWidth: 0.55
                    )
                }

                var frontContext = context
                frontContext.clip(to: polygon([panelTopLeft, panelTopRight, panelBottomRight, panelBottomLeft]))
                for i in 0..<13 {
                    let v = CGFloat(i) * 3.9
                    var grain = Path()
                    grain.move(to: point(85 + dx, 111 + dy + v))
                    grain.addQuadCurve(
                        to: point(227 + dx, 72 + dy + v),
                        control: point(154 + dx, 90 + dy + v)
                    )
                    frontContext.stroke(
                        grain,
                        with: .color(border.opacity(i % 2 == 0 ? 0.13 : 0.06)),
                        lineWidth: 0.5
                    )
                }
                for i in 0..<8 {
                    let y = CGFloat(i) * 5.8
                    line(point(22, 68 + y), point(84, 105 + y), border.opacity(0.13), width: 0.55)
                }
            }

            // Finger joints: small alternating end-grain blocks.
            for i in 0..<3 {
                let y = CGFloat(i) * 17
                plane(
                    [point(20, 65 + y), point(26, 69 + y), point(26, 77 + y), point(20, 73 + y)],
                    [Color(hex: 0xC79764), Color(hex: 0xD5AA7C)],
                    from: point(20, 65 + y),
                    to: point(26, 77 + y),
                    rim: false
                )
                plane(
                    [point(80, 102 + y), point(88, 107 + y), point(88, 115 + y), point(80, 110 + y)],
                    [Color(hex: 0xC79764), Color(hex: 0xDEB88C)],
                    from: point(80, 102 + y),
                    to: point(88, 115 + y),
                    rim: false
                )
            }

            // Brushed copper pull aligned with the front panel.
            let hx = 145 + dx
            let hy = 111 + dy
            let pull = polygon([
                point(hx, hy),
                point(hx + 28, hy - 8),
                point(hx + 30, hy + 2),
                point(hx + 27, hy + 7),
                point(hx + 5, hy + 13),
                point(hx + 1, hy + 10),
            ])
            var pullShadow = context
            pullShadow.addFilter(.shadow(color: .black.opacity(0.18), radius: 1.5, x: 1, y: 2))
            pullShadow.fill(
                pull,
                with: .linearGradient(
                    Gradient(colors: [Color(hex: 0xE6BC78), Color(hex: 0xC4893A), Color(hex: 0xA96E2E), Color(hex: 0xD9AA63)]),
                    startPoint: point(hx, hy),
                    endPoint: point(hx + 5, hy + 14)
                )
            )
            context.stroke(pull, with: .color(Color(hex: 0x98612A).opacity(0.6)), lineWidth: 0.65)
            line(point(hx + 2, hy + 1), point(hx + 27, hy - 6), Color(hex: 0xFFF0C7).opacity(0.60 + handleLight * 0.25), width: 1.1)
        }
        .accessibilityLabel("浅枫木榫卯滑匣，象牙内衬与铜拉手")
    }
}
