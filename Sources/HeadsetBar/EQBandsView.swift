import HS80Kit
import SwiftUI

/// Ten vertical band sliders, -12...+12 dB, with the 0 dB line marked.
/// Used in the menu bar panel and the Manage Presets window.
struct EQBands: View {
    let gains: [Double]
    var height: CGFloat = 116
    let onChange: (Int, Double) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(gains.indices, id: \.self) { i in
                VStack(spacing: 5) {
                    Text(Self.format(gains[i]))
                        .foregroundStyle(gains[i] == 0 ? PopoverColor.tertiary : PopoverColor.secondary)
                    BandSlider(value: gains[i], height: height) { onChange(i, $0) }
                    Text(EQSettings.label(forBand: i))
                        .foregroundStyle(PopoverColor.secondary)
                }
                .font(.system(size: 9, weight: .medium))
                .monospacedDigit()
                .frame(maxWidth: .infinity)
            }
        }
    }

    private static func format(_ v: Double) -> String {
        v == 0 ? "0" : String(format: "%+g", v)
    }
}

private struct BandSlider: View {
    let value: Double
    let height: CGFloat
    let onChange: (Double) -> Void

    private let knob: CGFloat = 14
    private var travel: CGFloat { height / 2 - knob / 2 }

    var body: some View {
        let offset = CGFloat(value / EQSettings.maxGain) * travel
        // Same look as FaderSlider, standing up and filled from the 0 dB line.
        ZStack {
            Capsule(style: .continuous).fill(Color.primary.opacity(0.12)).frame(width: knob)
            Rectangle().fill(Color.primary.opacity(0.3)).frame(width: knob, height: 1)
            Capsule(style: .continuous).fill(Color.white)
                .frame(width: knob, height: abs(offset) + knob)
                .offset(y: -offset / 2)
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 0.5)
                .frame(width: knob, height: knob)
                .offset(y: -offset)
        }
        .compositingGroup()
        .frame(width: 24, height: height)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            onChange(Double((height / 2 - g.location.y) / travel) * EQSettings.maxGain)
        })
        .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(0) })
    }
}
