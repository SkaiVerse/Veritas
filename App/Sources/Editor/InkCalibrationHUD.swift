import SwiftUI
import UIKit
import InkEngineMath

/// Floating draggable developer HUD inside the editor for live Split-View calibration against Notability.
public struct InkCalibrationHUD: View {
    @Binding public var preset: InkCalibrationPreset
    @Binding public var isPresented: Bool
    @State private var dragOffset: CGSize = .zero
    @State private var lastDragOffset: CGSize = .zero
    @State private var copiedBanner = false

    public init(preset: Binding<InkCalibrationPreset>, isPresented: Binding<Bool>) {
        self._preset = preset
        self._isPresented = isPresented
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.blue)
                Text("Ink Calibration HUD")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    preset = .notabilityDefault
                } label: {
                    Text("Reset")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button {
                    isPresented = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    sliderRow("Pressure Exponent", value: $preset.pressureExponent, range: 0.4...3.0, format: "%.2f")
                    sliderRow("Force Width Influence", value: $preset.forceWidthInfluence, range: 0.0...1.0, format: "%.2f")
                    sliderRow("Min Width Ratio", value: $preset.minWidthRatio, range: 0.15...0.95, format: "%.2f")
                    sliderRow("Max Width Ratio", value: $preset.maxWidthRatio, range: 1.00...2.00, format: "%.2f")
                    sliderRow("Large-Nib Min Ratio", value: $preset.largeNibMinWidthRatio, range: 0.30...1.00, format: "%.2f")
                    sliderRow("Large-Nib Max Ratio", value: $preset.largeNibMaxWidthRatio, range: 0.70...1.30, format: "%.2f")
                    sliderRow("Velocity Weight", value: $preset.velocityInfluenceWeight, range: 0.0...1.0, format: "%.2f")
                    sliderRow("Velocity Ceiling (pt/s)", value: $preset.velocityReferenceCeiling, range: 300...1200, format: "%.0f")
                    sliderRow("One-Euro minCutoff (Hz)", value: $preset.oneEuroMinCutoff, range: 0.5...10.0, format: "%.2f")
                    sliderRow("One-Euro beta", value: $preset.oneEuroBeta, range: 0.001...0.20, format: "%.3f")
                    sliderRow("Stabilization", value: $preset.stabilizationStrength, range: 0.0...1.0, format: "%.2f")
                    sliderRow("Start Taper (× width)", value: $preset.taperStartLength, range: 0.0...2.5, format: "%.2fx")
                    sliderRow("End Taper (× width)", value: $preset.taperEndLength, range: 0.0...3.0, format: "%.2fx")
                    Text(String(format: "Taper: start %.2fx (floor 0.85) · end %.2fx (floor 0.70)", preset.taperStartLength, preset.taperEndLength))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)

                    Toggle(isOn: $preset.enableWobbleSmoother) {
                        Text("Time-Window Wobble Smoother")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if preset.enableWobbleSmoother {
                        sliderRow("Wobble Window (ms)", value: Binding(
                            get: { preset.wobbleTimeoutSeconds * 1000.0 },
                            set: { preset.wobbleTimeoutSeconds = $0 / 1000.0 }
                        ), range: 10.0...100.0, format: "%.0f")
                        sliderRow("Wobble Speed Floor (pt/s)", value: $preset.wobbleSpeedFloor, range: 10.0...150.0, format: "%.0f")
                        sliderRow("Wobble Speed Ceiling (pt/s)", value: $preset.wobbleSpeedCeiling, range: 30.0...350.0, format: "%.0f")
                    }

                    Toggle(isOn: $preset.enablePredictedTouches) {
                        Text("Predicted Touches Overlay")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                }
            }
            .frame(maxHeight: 300)

            Button {
                UIPasteboard.general.string = preset.formattedPresetReport()
                copiedBanner = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    copiedBanner = false
                }
            } label: {
                HStack {
                    Image(systemName: copiedBanner ? "checkmark.circle.fill" : "doc.on.doc")
                    Text(copiedBanner ? "Preset Copied to Clipboard" : "Copy Preset")
                        .font(.system(size: 12, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .tint(copiedBanner ? .green : .blue)
        }
        .padding(14)
        .frame(width: 295)
        .background(.ultraThickMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 18, x: 0, y: 8)
        .offset(x: dragOffset.width + lastDragOffset.width, y: dragOffset.height + lastDragOffset.height)
        .gesture(
            DragGesture()
                .onChanged { value in dragOffset = value.translation }
                .onEnded { value in
                    lastDragOffset.width += value.translation.width
                    lastDragOffset.height += value.translation.height
                    dragOffset = .zero
                }
        )
    }

    @ViewBuilder
    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
            }
            Slider(value: value, in: range)
                .controlSize(.mini)
        }
    }
}
