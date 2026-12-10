import SwiftUI

/// Crisp outline vector icons for the floating toolbars and Apple Pencil squeeze palette.
/// Pen, Pencil, and Highlighter render from custom template assets; all sibling icons match their ~1.3pt stroke weight and ~21pt visual height inside a uniform 24x24 frame.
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
    case compass
    case pointer
    case tape
    case panHand
    case audioMic
    case settingsGear

    public var body: some View {
        iconContent
            .frame(width: 24, height: 24, alignment: .center)
    }

    @ViewBuilder
    private var iconContent: some View {
        switch self {
        case .pen:
            Image("ToolPenIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 23, height: 23)

        case .pencil:
            Image("ToolPencilIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 23, height: 23)

        case .highlighter:
            Image("ToolHighlighterIcon")
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 24, height: 22)

        case .eraser:
            // Angled eraser outline + crisp dashed swipe trace matched to 1.32pt stroke and ~21pt height
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                ctx.drawLayer { layer in
                    layer.translateBy(x: w * 0.44, y: h * 0.44)
                    layer.rotate(by: .degrees(-42))
                    let body = CGRect(x: -9.2, y: -5.0, width: 18.4, height: 10.0)
                    let p = Path(roundedRect: body, cornerRadius: 2.2)
                    layer.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, lineJoin: .round))
                    var split = Path()
                    split.move(to: CGPoint(x: -0.6, y: -5.0))
                    split.addLine(to: CGPoint(x: -0.6, y: 5.0))
                    layer.stroke(split, with: .foreground, style: StrokeStyle(lineWidth: 1.25))
                }
                var dash = Path()
                dash.move(to: CGPoint(x: w * 0.42, y: h * 0.88))
                dash.addLine(to: CGPoint(x: w * 0.92, y: h * 0.88))
                ctx.stroke(dash, with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, dash: [3.2, 2.5]))
            }
            .frame(width: 24, height: 24)

        case .lasso:
            Image(systemName: "lasso")
                .font(.system(size: 19.5, weight: .light))

        case .shapes:
            // Overlapping circle + rounded square filling 20x20 inside 24x24 with clean knockout
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                let circle = Path(ellipseIn: CGRect(x: w * 0.09, y: h * 0.09, width: w * 0.50, height: h * 0.50))
                let square = Path(roundedRect: CGRect(x: w * 0.39, y: h * 0.39, width: w * 0.52, height: h * 0.52), cornerRadius: 2.4)
                ctx.drawLayer { layer in
                    layer.stroke(circle, with: .foreground, style: StrokeStyle(lineWidth: 1.32))
                    layer.blendMode = .clear
                    layer.fill(square, with: .color(.black))
                }
                ctx.stroke(square, with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineJoin: .round))
            }
            .frame(width: 24, height: 24)

        case .pageManager:
            Image(systemName: "doc.text")
                .font(.system(size: 19.5, weight: .light))

        case .textBox:
            Text("Tt")
                .font(.system(size: 21.5, weight: .light, design: .rounded))

        case .insertMedia:
            Image(systemName: "plus.circle")
                .font(.system(size: 20, weight: .light))

        case .ruler:
            // Angled ruler outline with tick marks matching 21pt height and 1.32pt stroke weight
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                ctx.drawLayer { layer in
                    layer.translateBy(x: w * 0.50, y: h * 0.50)
                    layer.rotate(by: .degrees(-45))
                    let body = CGRect(x: -10.5, y: -4.1, width: 21.0, height: 8.2)
                    layer.stroke(Path(roundedRect: body, cornerRadius: 1.8), with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, lineJoin: .round))
                    var ticks = Path()
                    for i in 0..<5 {
                        let x = body.minX + body.width * (0.18 + CGFloat(i) * 0.16)
                        let tickH: CGFloat = (i % 2 == 0) ? 3.8 : 2.5
                        ticks.move(to: CGPoint(x: x, y: body.maxY))
                        ticks.addLine(to: CGPoint(x: x, y: body.maxY - tickH))
                    }
                    layer.stroke(ticks, with: .foreground, style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                }
            }
            .frame(width: 24, height: 24)

        case .compass:
            // Drafting compass matching 24x24 / 1.32pt outline weight
            Canvas { ctx, size in
                let topX = size.width * 0.5
                var p = Path()
                // Top handle
                p.move(to: CGPoint(x: topX, y: 2.2))
                p.addLine(to: CGPoint(x: topX, y: 4.6))
                // Pivot ring
                p.addEllipse(in: CGRect(x: topX - 2.3, y: 4.6, width: 4.6, height: 4.6))
                // Left leg to needle tip
                p.move(to: CGPoint(x: topX - 1.5, y: 8.8))
                p.addLine(to: CGPoint(x: 6.0, y: 20.8))
                // Right leg to pencil tip
                p.move(to: CGPoint(x: topX + 1.5, y: 8.8))
                p.addLine(to: CGPoint(x: 18.0, y: 20.8))
                // Cross-brace arc
                p.move(to: CGPoint(x: 8.4, y: 14.8))
                p.addQuadCurve(to: CGPoint(x: 15.6, y: 14.8), control: CGPoint(x: topX, y: 16.4))
                ctx.stroke(p, with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, lineJoin: .round))
            }
            .frame(width: 24, height: 24)

        case .pointer:
            // Clean 8-ray starburst laser icon (~20.5pt diameter)
            Canvas { ctx, size in
                let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - 1.6, y: c.y - 1.6, width: 3.2, height: 3.2)), with: .foreground)
                var rays = Path()
                for i in 0..<8 {
                    let angle = CGFloat(i) * (.pi / 4.0)
                    let inner: CGFloat = 3.7
                    let outer: CGFloat = (i % 2 == 0) ? 10.2 : 8.0
                    rays.move(to: CGPoint(x: c.x + cos(angle) * inner, y: c.y + sin(angle) * inner))
                    rays.addLine(to: CGPoint(x: c.x + cos(angle) * outer, y: c.y + sin(angle) * outer))
                }
                ctx.stroke(rays, with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round))
            }
            .frame(width: 24, height: 24)

        case .tape:
            // Angled active-recall masking tape strip (~21pt height) with diagonal hatch marks
            Canvas { ctx, size in
                let w = size.width
                let h = size.height
                ctx.drawLayer { layer in
                    layer.translateBy(x: w * 0.5, y: h * 0.5)
                    layer.rotate(by: .degrees(-42))
                    let strip = CGRect(x: -10.5, y: -4.1, width: 21.0, height: 8.2)
                    layer.stroke(Path(roundedRect: strip, cornerRadius: 1.8), with: .foreground, style: StrokeStyle(lineWidth: 1.32, lineCap: .round, lineJoin: .round))
                    var hatches = Path()
                    for x in [-5.0, 0.0, 5.0] {
                        hatches.move(to: CGPoint(x: x - 1.6, y: 3.9))
                        hatches.addLine(to: CGPoint(x: x + 1.6, y: -3.9))
                    }
                    layer.stroke(hatches, with: .foreground, style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                }
            }
            .frame(width: 24, height: 24)

        case .panHand:
            Image(systemName: "hand.raised")
                .font(.system(size: 19.5, weight: .light))

        case .audioMic:
            Image(systemName: "mic")
                .font(.system(size: 19.5, weight: .light))

        case .settingsGear:
            Image(systemName: "gearshape")
                .font(.system(size: 19.5, weight: .light))
        }
    }
}
