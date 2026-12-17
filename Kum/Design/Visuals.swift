import SwiftUI

/// Screenshot mode: endless animations are paused so the UI tests do not wait for an idle app.
enum QAMode {
    static let active = ProcessInfo.processInfo.arguments.contains("-qaScreen")
}

// MARK: - Sunrise dial

/// The night as an arc: the sun travels from now (right) to the wake time (left).
struct SunriseDial: View {
    /// 0 = when the alarm was set, 1 = wake time.
    var progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let radius = min(w / 2 - 18, h - 22)
            let center = CGPoint(x: w / 2, y: h - 10)
            let p = min(1, max(0, progress))

            ZStack {
                // Horizon
                Rectangle()
                    .fill(LinearGradient(colors: [.clear, Theme.accent.opacity(0.35), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: w, height: 1)
                    .position(x: w / 2, y: center.y)

                // Track
                ArcPath(center: center, radius: radius, from: 0, to: 1)
                    .stroke(Color.white.opacity(0.09), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1.5, 7]))

                // Travelled part of the night
                ArcPath(center: center, radius: radius, from: 0, to: p)
                    .stroke(LinearGradient(colors: [Theme.night, Theme.accent],
                                           startPoint: .trailing, endPoint: .leading),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .shadow(color: Theme.accent.opacity(0.35), radius: 8)

                // Moon at the start, sun at the end
                Image(systemName: "moon.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textMuted)
                    .position(ArcPath.point(center: center, radius: radius, t: 0).offset(dy: 16))
                Image(systemName: "sun.max.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.accent.opacity(0.9))
                    .position(ArcPath.point(center: center, radius: radius, t: 1).offset(dy: 16))

                // The traveller
                TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion || QAMode.active)) { tl in
                    let pulse = reduceMotion ? 0 : (sin(tl.date.timeIntervalSinceReferenceDate * 2) + 1) / 2
                    let pos = ArcPath.point(center: center, radius: radius, t: p)
                    ZStack {
                        Circle()
                            .fill(RadialGradient(colors: [Theme.accent.opacity(0.55), .clear],
                                                 center: .center, startRadius: 2, endRadius: 30))
                            .frame(width: 60, height: 60)
                            .scaleEffect(0.9 + 0.15 * pulse)
                        Circle()
                            .fill(RadialGradient(colors: [.white, Theme.accent, Theme.accentDeep],
                                                 center: .init(x: 0.4, y: 0.35), startRadius: 1, endRadius: 12))
                            .frame(width: 18, height: 18)
                    }
                    .position(pos)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The upper half circle, from its right end (t = 0) over the top to its left end (t = 1).
/// Built from points, so it draws the same way in right-to-left layout.
struct ArcPath: Shape {
    var center: CGPoint
    var radius: CGFloat
    var from: Double
    var to: Double

    static func point(center: CGPoint, radius: CGFloat, t: Double) -> CGPoint {
        let angle = Double.pi * t
        return CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y - radius * CGFloat(sin(angle)))
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard to > from else { return path }
        let steps = max(2, Int((to - from) * 90))
        for i in 0...steps {
            let t = from + (to - from) * Double(i) / Double(steps)
            let pt = ArcPath.point(center: center, radius: radius, t: t)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }
}

extension CGPoint {
    func offset(dx: CGFloat = 0, dy: CGFloat = 0) -> CGPoint { CGPoint(x: x + dx, y: y + dy) }
}

// MARK: - Dawn sky

/// The wake screen's sky: deep night that warms into dawn as he proves he is awake.
struct DawnSky: View {
    /// 0 = still asleep, 1 = fully up.
    var progress: Double
    var level: Double = 0

    var body: some View {
        let p = min(1, max(0, progress))
        ZStack {
            LinearGradient(colors: [Color(hex: 0x07080F), blend(0x10142A, 0x2A2350, p), blend(0x1B1630, 0x8A3B2E, p)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Theme.accentDeep.opacity(0.25 + 0.45 * p + 0.2 * level), .clear],
                           center: .init(x: 0.5, y: 1.08), startRadius: 10, endRadius: 520)
            RadialGradient(colors: [Theme.accent.opacity(0.10 + 0.25 * p), .clear],
                           center: .init(x: 0.5, y: 0.42), startRadius: 0, endRadius: 300)
            NightStars(opacity: 1 - p)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 1.2), value: p)
    }

    private func blend(_ a: UInt32, _ b: UInt32, _ t: Double) -> Color {
        func c(_ v: UInt32, _ s: UInt32) -> Double { Double((v >> s) & 0xFF) / 255 }
        return Color(.sRGB,
                     red: c(a, 16) + (c(b, 16) - c(a, 16)) * t,
                     green: c(a, 8) + (c(b, 8) - c(a, 8)) * t,
                     blue: c(a, 0) + (c(b, 0) - c(a, 0)) * t,
                     opacity: 1)
    }
}

struct NightStars: View {
    var opacity: Double = 1
    var body: some View {
        Canvas { ctx, size in
            var seed: UInt64 = 0x2545F4914F6CDD1D
            func next() -> Double {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                return Double(seed >> 11) / Double(1 << 53)
            }
            for _ in 0..<60 {
                let x = next() * size.width
                let y = next() * size.height * 0.6
                let r = 0.6 + next() * 1.2
                let a = (0.1 + next() * 0.4) * opacity
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)), with: .color(.white.opacity(a)))
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Progress ring

/// Segments around the orb: one per clear answer he still owes.
struct ProgressRing: View {
    var segments: Int
    var filled: Int
    var tint: Color = Theme.accent

    var body: some View {
        let count = max(1, segments)
        let gap = 0.035
        ZStack {
            ForEach(0..<count, id: \.self) { i in
                let start = Double(i) / Double(count) + gap / 2
                let end = Double(i + 1) / Double(count) - gap / 2
                Circle()
                    .trim(from: start, to: end)
                    .stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                Circle()
                    .trim(from: start, to: i < filled ? end : start)
                    .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .shadow(color: tint.opacity(0.6), radius: 6)
                    .animation(.spring(response: 0.5, dampingFraction: 0.8), value: filled)
            }
        }
        .rotationEffect(.degrees(-90))
        .accessibilityElement()
        .accessibilityLabel("ענית \(min(filled, count)) מתוך \(count)")
    }
}

// MARK: - Choice tiles and chips

struct ChoiceTile: View {
    let icon: String
    let title: String
    var subtitle: String? = nil
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: Theme.Space.s) {
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(selected ? Theme.accent : Theme.textMuted)
                    .frame(height: 24)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? Theme.text : Theme.textMuted)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(Theme.textMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Space.l)
            .padding(.horizontal, Theme.Space.s)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .fill(selected ? Theme.accent.opacity(0.12) : Theme.surfaceRaised.opacity(0.7))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .strokeBorder(selected ? Theme.accent.opacity(0.8) : Theme.border, lineWidth: selected ? 1.5 : 1)
            )
            .shadow(color: selected ? Theme.accent.opacity(0.25) : .clear, radius: 12)
            .animation(Theme.ease, value: selected)
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PresetChip: View {
    let text: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .environment(\.layoutDirection, .leftToRight)
                .foregroundStyle(selected ? Theme.onAccent : Theme.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.surfaceRaised), in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.border))
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct InfoChip: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text(text)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Theme.surfaceRaised.opacity(0.8), in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.border))
    }
}

/// A card with a faint warm edge on top: the premium surface for the hero.
struct GlowCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Theme.Space.xl)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.surfaceRaised, Theme.surface],
                                             startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .fill(RadialGradient(colors: [Theme.accent.opacity(0.12), .clear],
                                             center: .init(x: 0.5, y: 0), startRadius: 0, endRadius: 260))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [Theme.accent.opacity(0.35), Theme.border, Theme.border],
                                                 startPoint: .top, endPoint: .bottom), lineWidth: 1)
            )
    }
}
