import SwiftUI

public enum RulerUnit: String, CaseIterable {
    case mm
    case cm
    case inch
    case pt

    /// Points per selected unit at standard 72 pt/in.
    public var pointsPerUnit: Double {
        switch self {
        case .pt: return 1.0
        case .inch: return 72.0
        case .cm: return 72.0 / 2.54
        case .mm: return 72.0 / 25.4
        }
    }
}

/// Interactive draggable & rotatable on-canvas ruler for straight-edge alignment, length measurement, custom scales & area calc.
public struct RulerOverlayView: View {
    @Binding public var isPresented: Bool
    @State private var center: CGPoint = CGPoint(x: 420, y: 360)
    @State private var angleDegrees: Double = 0
    @State private var dragStartCenter: CGPoint?
    @State private var unit: RulerUnit = .cm
    @State private var customScaleFactor: Double = 1.0
    @State private var measuredStartPt: Double = 0.0
    @State private var measuredEndPt: Double = 216.0
    @State private var widthForAreaUnits: Double = 4.0

    public init(isPresented: Binding<Bool>) {
        self._isPresented = isPresented
    }

    private var lengthUnits: Double {
        (abs(measuredEndPt - measuredStartPt) / unit.pointsPerUnit) * customScaleFactor
    }

    private var areaUnitsSquared: Double {
        lengthUnits * widthForAreaUnits
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top measurement bar
            HStack(spacing: 10) {
                Text(String(format: "%.0f°", angleDegrees))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.blue)

                Divider().frame(height: 16)

                Text(String(format: "L: %.2f %@", lengthUnits, unit.rawValue))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))

                Text(String(format: "Area: %.1f %@²", areaUnitsSquared, unit.rawValue))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)

                Spacer()

                Picker("", selection: $unit) {
                    ForEach(RulerUnit.allCases, id: \.self) { u in
                        Text(u.rawValue).tag(u)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
                .controlSize(.mini)

                Button {
                    angleDegrees = (angleDegrees + 15).truncatingRemainder(dividingBy: 360)
                } label: {
                    Image(systemName: "rotate.right")
                        .font(.system(size: 12))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .padding(.horizontal, 12)
            .frame(height: 36)

            // Tick marks ruler edge
            Canvas { ctx, size in
                let minorStep = CGFloat(unit.pointsPerUnit / (unit == .mm ? 1.0 : 5.0))
                var x: CGFloat = 12
                var idx = 0
                var ticks = Path()
                while x < size.width - 12 {
                    let isMajor = (idx % 5 == 0)
                    let tickH: CGFloat = isMajor ? 16 : 9
                    ticks.move(to: CGPoint(x: x, y: 0))
                    ticks.addLine(to: CGPoint(x: x, y: tickH))
                    ticks.move(to: CGPoint(x: x, y: size.height))
                    ticks.addLine(to: CGPoint(x: x, y: size.height - tickH))
                    x += max(minorStep, 4)
                    idx += 1
                }
                ctx.stroke(ticks, with: .color(.primary.opacity(0.65)), lineWidth: 1)
            }
            .frame(height: 44)
        }
        .frame(width: 560, height: 80)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        .rotationEffect(.degrees(angleDegrees))
        .position(center)
        .gesture(
            DragGesture()
                .onChanged { value in
                    if dragStartCenter == nil { dragStartCenter = center }
                    if let start = dragStartCenter {
                        center = CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height)
                    }
                }
                .onEnded { _ in dragStartCenter = nil }
        )
        .simultaneousGesture(
            RotationGesture()
                .onChanged { angle in
                    angleDegrees = angle.degrees
                }
        )
    }
}
