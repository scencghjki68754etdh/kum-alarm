import MediaPlayer
import SwiftUI

/// The morning screen. There is no close button until he passes.
struct WakeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: WakeSession
    @FocusState private var mathFocused: Bool

    var body: some View {
        ZStack {
            NightSky(dawn: session.verified ? 0.5 : 0.28 + Double(session.level) * 0.25)
                .animation(.easeOut(duration: 0.3), value: session.level)
            VolumeHost().frame(width: 1, height: 1).opacity(0.01)

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: Theme.Space.m)
                Orb(level: session.verified ? 0.1 : session.level,
                    tone: session.verified ? Theme.success : Theme.accent,
                    calm: session.verified)
                    .frame(height: 280)
                Spacer(minLength: Theme.Space.m)
                if session.verified {
                    goodMorning
                } else {
                    conversation
                }
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.bottom, Theme.Space.l)
        }
        .persistentSystemOverlays(.hidden)
        .interactiveDismissDisabled()
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task {
            // Loud on purpose: raise the media volume on a real wake-up (not on a daytime test).
            guard session.kind != .test else { return }
            try? await Task.sleep(nanoseconds: 500_000_000)
            while !Task.isCancelled && !session.verified {
                VolumeBooster.raise()
                try? await Task.sleep(nanoseconds: 6_000_000_000)
            }
        }
    }

    // MARK: Top

    private var topBar: some View {
        HStack {
            StatusPill(text: statusText, color: statusColor, pulsing: session.status != .verified)
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(HebrewTime.clock(ctx.date))
                    .font(Theme.clockFont(22))
                    .foregroundStyle(Theme.text)
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(.top, Theme.Space.l)
    }

    private var statusText: String {
        switch session.status {
        case .connecting: return "מתחבר…"
        case .speaking: return "מדבר"
        case .listening: return session.micActive ? "מקשיב לך" : "מחכה לך"
        case .reconnecting: return "מתחבר מחדש…"
        case .offline: return "מצב גיבוי"
        case .verified: return "ער"
        }
    }

    private var statusColor: Color {
        switch session.status {
        case .connecting, .reconnecting: return Theme.textMuted
        case .speaking: return Theme.accent
        case .listening: return Theme.success
        case .offline: return Theme.warning
        case .verified: return Theme.success
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: Theme.Space.l) {
            Text(session.aiLine.isEmpty ? "\(model.settings.displayName)…" : session.aiLine)
                .font(.title2.weight(.semibold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
                .lineLimit(5)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity, minHeight: 100)
                .contentTransition(.opacity)
                .animation(Theme.ease, value: session.aiLine)

            if !session.userLine.isEmpty {
                Text("אתה: " + session.userLine)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }

            if session.isOffline {
                offlinePanel
            } else {
                progressPanel
            }

            if session.kind == .test {
                GhostButton(title: "סיים ניסיון", icon: "xmark") { model.closeSession() }
            }
        }
    }

    private var progressPanel: some View {
        VStack(spacing: Theme.Space.m) {
            HStack(spacing: 6) {
                ForEach(0..<session.requiredAnswers, id: \.self) { i in
                    Capsule()
                        .fill(i < session.answers ? Theme.accent : Theme.borderStrong)
                        .frame(width: 30, height: 6)
                        .animation(Theme.ease, value: session.answers)
                }
            }
            .accessibilityLabel("ענית \(min(session.answers, session.requiredAnswers)) מתוך \(session.requiredAnswers)")
            if !model.micGranted {
                Button {
                    Task { await model.requestMic() }
                } label: {
                    Label("אשר מיקרופון כדי לענות לו", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
            } else if !session.micActive {
                HelperText(text: "פתח את המסך כדי לענות לו בקול.")
            } else {
                HelperText(text: "תענה לו כמו מי שבאמת ער. רק ככה הוא ישתוק.")
                    .multilineTextAlignment(.center)
            }
        }
    }

    private var offlinePanel: some View {
        Card {
            if let notice = session.notice {
                HStack(alignment: .top, spacing: Theme.Space.s) {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(Theme.warning)
                    HelperText(text: notice)
                }
            }
            FieldLabel(text: "פתור \(WakeSession.mathNeeded - session.mathSolved) תרגילים כדי להוכיח שאתה ער")
            Text(session.math.question)
                .font(Theme.clockFont(40))
                .foregroundStyle(Theme.text)
                .environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity)
            HStack(spacing: Theme.Space.s) {
                TextField("התשובה", text: $session.mathInput)
                    .keyboardType(.numberPad)
                    .focused($mathFocused)
                    .font(.title3.monospacedDigit())
                    .multilineTextAlignment(.center)
                    .padding(Theme.Space.m)
                    .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous).strokeBorder(Theme.border))
                Button {
                    session.submitMath()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Theme.onAccent)
                        .frame(width: 56, height: 50)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
                }
                .accessibilityLabel("בדוק תשובה")
            }
        }
    }

    // MARK: Good morning

    private var goodMorning: some View {
        VStack(spacing: Theme.Space.m) {
            Image(systemName: "sun.max.fill")
                .font(.system(size: 34))
                .foregroundStyle(Theme.accent)
            Text(goodTitle)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text(goodSubtitle)
                .font(.body)
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            PrimaryButton(title: "יאללה, יום טוב", icon: "checkmark") { model.closeSession() }
                .padding(.top, Theme.Space.s)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    private var goodTitle: String {
        switch session.kind {
        case .wake: return "בוקר טוב, \(model.settings.displayName)"
        case .check: return "מעולה, אתה ער"
        case .test: return "הניסיון עבר"
        }
    }

    private var goodSubtitle: String {
        switch session.kind {
        case .wake:
            let when = "קמת ב-\(HebrewTime.clock(Date()))."
            return model.settings.surpriseCheck ? when + " אל תחזור למיטה, בדיקת פתע בדרך." : when
        case .check: return "עברת את בדיקת הפתע. יום מוצלח!"
        case .test: return "ככה זה יישמע בבוקר. נתראה מחר."
        }
    }
}

// MARK: - Volume

/// Raises the media volume, the way alarm apps do: through a hidden system volume view.
enum VolumeBooster {
    static weak var view: MPVolumeView?

    @MainActor
    static func raise(to target: Float = 1.0) {
        guard AudioIO.outputVolume < target - 0.02,
              let slider = view?.subviews.compactMap({ $0 as? UISlider }).first else { return }
        slider.setValue(target, animated: false)
        slider.sendActions(for: .valueChanged)
    }
}

struct VolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        VolumeBooster.view = v
        return v
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
