import SwiftUI

/// Crisp outline vector icons matching the Notability 16.15 floating pill toolbar (`Dock tool menu bar Reference.png`).
public enum ToolbarVectorIcon: View {
    case pen
    case pencil
    case highlighter
    case eraser
    case lasso
    case shapes
    case pageManager
    case textBox
    case insertMedia
    case ruler
    case pointer
    case tape
    case panHand
    case audioMic
    case settingsGear

    public var body: some View {
        switch self {
        case .pen:
            // Classic split-slit fountain nib silhouette
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                var nib = Path()
                nib.move(to: CGPoint(x: w * 0.50, y: h * 0.14))
                nib.addQuadCurve(
                    to: CGPoint(x: w * 0.24, y: h * 0.72),
                    control: CGPoint(x: w * 0.30, y: h * 0.36)
                )
                nib.addLine(to: CGPoint(x: w * 0.20, y: h * 0.88))
                nib.addLine(to: CGPoint(x: w * 0.80, y: h * 0.88))
                nib.addLine(to: CGPoint(x: w * 0.76, y: h * 0.72))
                nib.addQuadCurve(
                    to: CGPoint(x: w * 0.50, y: h * 0.14),
                    control: CGPoint(x: w * 0.70, y: h * 0.36)
                )
                nib.closeSubpath()
                ctx.stroke(nib, with: .foreground, style: StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round))

                var slit = Path()
                slit.move(to: CGPoint(x: w * 0.50, y: h * 0.15))
                slit.addLine(to: CGPoint(x: w * 0.50, y: h * 0.54))
                ctx.stroke(slit, with: .foreground, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                ctx.fill(Path(ellipseIn: CGRect(x: w * 0.50 - 1.6, y: h * 0.54 - 1.6, width: 3.2, height: 3.2)), with: .foreground)
            }
            .frame(width: 22, height: 22)

        case .pencil:
            Image(systemName: "pencil")
                .font(.system(size: 18, weight: .regular))

        case .highlighter:
            Image(systemName: "highlighter")
                .font(.system(size: 17.5, weight: .regular))

        case .eraser:
            // Angled eraser outline + crisp dashed swipe trace
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                ctx.drawLayer { layer in
                    layer.translateBy(x: w * 0.44, y: h * 0.46)
                    layer.rotate(by: .degrees(-42))
                    let body = CGRect(x: -7.5, y: -4.4, width: 15, height: 8.8)
                    let p = Path(roundedRect: body, cornerRadius: 2.0)
                    layer.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    var split = Path()
                    split.move(to: CGPoint(x: -0.5, y: -4.4))
                    split.addLine(to: CGPoint(x: -0.5, y: 4.4))
                    layer.stroke(split, with: .foreground, style: StrokeStyle(lineWidth: 1.4))
                }
                var dash = Path()
                dash.move(to: CGPoint(x: w * 0.42, y: h * 0.84))
                dash.addLine(to: CGPoint(x: w * 0.86, y: h * 0.84))
                ctx.stroke(dash, with: .foreground, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3.2, 2.5]))
            }
            .frame(width: 22, height: 22)

        case .lasso:
            Image(systemName: "lasso")
                .font(.system(size: 17.5, weight: .regular))

        case .shapes:
            // Clean overlapping circle + rounded square matching Notability Shapes icon
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let circle = Path(ellipseIn: CGRect(x: w * 0.14, y: h * 0.14, width: w * 0.46, height: w * 0.46))
                let square = Path(roundedRect: CGRect(x: w * 0.40, y: h * 0.40, width: w * 0.46, height: w * 0.46), cornerRadius: 2.2)
                ctx.drawLayer { layer in
                    layer.stroke(circle, with: .foreground, style: StrokeStyle(lineWidth: 1.55))
                    layer.blendMode = .clear
                    layer.fill(square, with: .color(.black))
                }
                ctx.stroke(square, with: .foreground, style: StrokeStyle(lineWidth: 1.55, lineJoin: .round))
            }
            .frame(width: 22, height: 22)

        case .pageManager:
            Image(systemName: "doc.text")
                .font(.system(size: 17, weight: .regular))

        case .textBox:
            Text("Tt")
                .font(.system(size: 17.5, weight: .semibold, design: .rounded))

        case .insertMedia:
            Image(systemName: "plus.circle")
                .font(.system(size: 18, weight: .regular))

        case .ruler:
            // Horizontal ruler outline with crisp tick marks
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let body = CGRect(x: w * 0.08, y: h * 0.30, width: w * 0.84, height: h * 0.40)
                ctx.stroke(Path(roundedRect: body, cornerRadius: 2.0), with: .foreground, style: StrokeStyle(lineWidth: 1.55))
                var ticks = Path()
                for i in 0..<4 {
                    let x = body.minX + body.width * (0.20 + CGFloat(i) * 0.20)
                    let tickH: CGFloat = (i % 2 == 0) ? 4.2 : 2.8
                    ticks.move(to: CGPoint(x: x, y: body.maxY))
                    ticks.addLine(to: CGPoint(x: x, y: body.maxY - tickH))
                }
                ctx.stroke(ticks, with: .foreground, style: StrokeStyle(lineWidth: 1.35, lineCap: .round))
            }
            .frame(width: 22, height: 22)

        case .pointer:
            // Clean 8-ray starburst laser icon (no wand stick)
            Canvas { ctx, size in
                let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.8, y: c.y - 1.8, width: 3.6, height: 3.6)), with: .foreground)
                var rays = Path()
                for i in 0..<8 {
                    let angle = CGFloat(i) * (.pi / 4.0)
                    let inner: CGFloat = 4.0
                    let outer: CGFloat = (i % 2 == 0) ? 8.8 : 7.0
                    rays.move(to: CGPoint(x: c.x + cos(angle) * inner, y: c.y + sin(angle) * inner))
                    rays.addLine(to: CGPoint(x: c.x + cos(angle) * outer, y: c.y + sin(angle) * outer))
                }
                ctx.stroke(rays, with: .foreground, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            .frame(width: 22, height: 22)

        case .tape:
            // Angled active-recall masking tape strip with diagonal stripe marks
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                ctx.drawLayer { layer in
                    layer.translateBy(x: w * 0.5, y: h * 0.5)
                    layer.rotate(by: .degrees(-32))
                    let strip = CGRect(x: -9.5, y: -4.2, width: 19, height: 8.4)
                    layer.stroke(Path(roundedRect: strip, cornerRadius: 2.0), with: .foreground, style: StrokeStyle(lineWidth: 1.5))
                    var hatches = Path()
                    for x in [-4.5, 0.0, 4.5] {
                        hatches.move(to: CGPoint(x: x - 1.5, y: 4.0))
                        hatches.addLine(to: CGPoint(x: x + 1.5, y: -4.0))
                    }
                    layer.stroke(hatches, with: .foreground, style: StrokeStyle(lineWidth: 1.35))
                }
            }
            .frame(width: 22, height: 22)

        case .panHand:
            Image(systemName: "hand.raised")
                .font(.system(size: 17, weight: .regular))

        case .audioMic:
            Image(systemName: "mic")
                .font(.system(size: 17, weight: .regular))

        case .settingsGear:
            Image(systemName: "gearshape")
                .font(.system(size: 17, weight: .regular))
        }
    }
}
