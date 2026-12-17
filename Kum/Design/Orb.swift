import SwiftUI

/// The talking sun: breathes when quiet, swells with the voice and with his answers.
struct Orb: View {
    var level: Float
    var tone: Color = Theme.accent
    var toneDeep: Color = Theme.accentDeep
    var calm = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || QAMode.active)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let breathe = reduceMotion ? 0 : (sin(t * (calm ? 0.8 : 1.6)) + 1) / 2
            let lvl = CGFloat(min(1, max(0, level)))
            let scale = 0.9 + 0.05 * breathe + 0.22 * lvl

            ZStack {
                // Outer glow
                Circle()
                    .fill(RadialGradient(colors: [tone.opacity(0.55), tone.opacity(0)],
                                         center: .center, startRadius: 40, endRadius: 170))
                    .scaleEffect(1 + 0.25 * lvl + 0.05 * breathe)
                    .blur(radius: 12)

                // Rings that drift outward while it talks
                ForEach(0..<3, id: \.self) { i in
                    let phase = reduceMotion ? 0.4 : (t * 0.35 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                    Circle()
                        .strokeBorder(tone.opacity((1 - phase) * 0.35 * Double(0.4 + lvl)), lineWidth: 1.5)
                        .scaleEffect(0.75 + phase * 0.65)
                }

                // Core
                Circle()
                    .fill(RadialGradient(colors: [Color.white.opacity(0.95), tone, toneDeep],
                                         center: .init(x: 0.42, y: 0.38), startRadius: 2, endRadius: 110))
                    .frame(width: 168, height: 168)
                    .overlay(
                        Circle()
                            .fill(AngularGradient(colors: [.white.opacity(0.0), .white.opacity(0.22), .white.opacity(0.0)],
                                                  center: .center, angle: .degrees(reduceMotion ? 0 : t * 25)))
                            .blendMode(.plusLighter)
                    )
                    .scaleEffect(scale)
            }
            .frame(width: 300, height: 300)
        }
        .accessibilityHidden(true)
    }
}
