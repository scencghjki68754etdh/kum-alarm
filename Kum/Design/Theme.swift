import SwiftUI

/// Design tokens: one place for every color, radius and spacing value.
enum Theme {
    // Night surfaces, lifted step by step (no shadows on static surfaces).
    static let bg = Color(hex: 0x0A0C13)
    static let surface = Color(hex: 0x131722)
    static let surfaceRaised = Color(hex: 0x1B2030)
    static let border = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.14)

    static let text = Color(hex: 0xF3F5F9)
    static let textMuted = Color(hex: 0x9AA3B6)

    // One accent: dawn amber. It carries every primary action.
    static let accent = Color(hex: 0xFFB24A)
    static let accentDeep = Color(hex: 0xFF7A2F)
    static let onAccent = Color(hex: 0x1C1306)

    static let success = Color(hex: 0x4ADE80)
    static let warning = Color(hex: 0xFB923C)
    static let danger = Color(hex: 0xF87171)
    static let night = Color(hex: 0x3B4A8C)

    // Two radii only.
    static let radiusControl: CGFloat = 14
    static let radiusCard: CGFloat = 22

    // 4-point spacing scale.
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        static let xxxl: CGFloat = 48
    }

    static let ease = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: 0.22)

    static func clockFont(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Atmosphere

/// Deep night with a faint dawn glow at the top and a few still stars.
struct NightSky: View {
    var dawn: Double = 0.18

    var body: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.accent.opacity(dawn), .clear],
                           center: .init(x: 0.5, y: -0.05), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [Theme.night.opacity(0.28), .clear],
                           center: .init(x: 0.1, y: 1.05), startRadius: 0, endRadius: 460)
            Canvas { ctx, size in
                var seed: UInt64 = 0x9E3779B97F4A7C15
                func next() -> Double {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    return Double(seed >> 11) / Double(1 << 53)
                }
                for _ in 0..<46 {
                    let x = next() * size.width
                    let y = next() * size.height * 0.55
                    let r = 0.6 + next() * 1.1
                    let a = 0.12 + next() * 0.35
                    ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: r, height: r)),
                             with: .color(.white.opacity(a)))
                }
            }
            .allowsHitTesting(false)
        }
        .ignoresSafeArea()
    }
}

// MARK: - Components

struct Card<Content: View>: View {
    var padding: CGFloat = 20
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Theme.surface.opacity(0.92), in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous).strokeBorder(Theme.border))
    }
}

struct FieldLabel: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.text)
    }
}

struct HelperText: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(Theme.textMuted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(Theme.ease, value: configuration.isPressed)
    }
}

struct PrimaryButton: View {
    let title: String
    var icon: String? = nil
    var isLoading = false
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s) {
                if isLoading {
                    ProgressView().tint(Theme.onAccent)
                } else if let icon {
                    Image(systemName: icon).font(.body.weight(.semibold))
                }
                Text(title).font(.body.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 56)
            .foregroundStyle(Theme.onAccent)
            .background(
                LinearGradient(colors: [Theme.accent, Theme.accentDeep], startPoint: .topTrailing, endPoint: .bottomLeading),
                in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(PressableStyle())
        .disabled(!isEnabled || isLoading)
    }
}

struct SecondaryButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Theme.text
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(tint)
            .background(Theme.surfaceRaised.opacity(0.6), in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous).strokeBorder(Theme.borderStrong))
        }
        .buttonStyle(PressableStyle())
    }
}

struct GhostButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Theme.textMuted
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon) }
                Text(title)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(tint)
            .padding(.vertical, Theme.Space.s)
            .padding(.horizontal, Theme.Space.m)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}

struct StatusPill: View {
    let text: String
    let color: Color
    var pulsing = false
    @State private var on = false

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .opacity(pulsing && on ? 0.35 : 1)
            Text(text).font(.caption.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.25)))
        .onAppear {
            guard pulsing, !QAMode.active else { return }
            withAnimation(.easeInOut(duration: 1).repeatForever(autoreverses: true)) { on = true }
        }
    }
}

struct Banner: View {
    let icon: String
    let text: String
    var tone: Color = Theme.warning
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(tone)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(text)
                    .font(.subheadline)
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tone)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.l)
        .background(tone.opacity(0.09), in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous).strokeBorder(tone.opacity(0.25)))
    }
}

struct ToastView: View {
    let toast: Toast

    var body: some View {
        let color: Color = {
            switch toast.tone {
            case .success: return Theme.success
            case .info: return Theme.textMuted
            case .error: return Theme.danger
            }
        }()
        let icon: String = {
            switch toast.tone {
            case .success: return "checkmark.circle.fill"
            case .info: return "info.circle.fill"
            case .error: return "exclamationmark.triangle.fill"
            }
        }()
        HStack(spacing: Theme.Space.m) {
            Image(systemName: icon).foregroundStyle(color)
            Text(toast.text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Theme.Space.l)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous).strokeBorder(Theme.borderStrong))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .padding(.horizontal, Theme.Space.l)
    }
}
