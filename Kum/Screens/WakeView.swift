import MediaPlayer
import SwiftUI

/// The morning screen. There is no close button until he passes.
struct WakeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: WakeSession
    @FocusState private var mathFocused: Bool
    @State private var closeIn = 0

    init(session: WakeSession) {
        self.session = session
    }

    private var dawn: Double {
        if session.verified { return 1 }
        let need = max(1, session.requiredAnswers)
        return 0.7 * Double(min(session.answers, need)) / Double(need)
    }

    var body: some View {
        ZStack {
            DawnSky(progress: dawn, level: Double(session.level))
            VolumeHost().frame(width: 1, height: 1).opacity(0.01)

            VStack(spacing: 0) {
                topBar
                headline
                    .padding(.top, Theme.Space.xl)
                Spacer(minLength: Theme.Space.s)
                ZStack {
                    ProgressRing(segments: session.requiredAnswers,
                                 filled: session.verified ? session.requiredAnswers : session.answers,
                                 tint: session.verified ? Theme.success : Theme.accent)
                        .frame(width: 262, height: 262)
                    Orb(level: session.verified ? 0.1 : session.level,
                        tone: session.verified ? Theme.success : Theme.accent,
                        calm: session.verified)
                        .scaleEffect(0.74)
                }
                .frame(height: 280)
                Spacer(minLength: Theme.Space.s)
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
        .sensoryFeedback(.success, trigger: session.verified)
        .sensoryFeedback(.impact(weight: .medium), trigger: session.answers)
        .task {
            // Loud on purpose: raise the media volume on a real wake-up (not on a daytime test).
            guard session.kind != .test, !model.isQA else { return }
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
                    .font(Theme.clockFont(20))
                    .foregroundStyle(Theme.text.opacity(0.85))
                    .environment(\.layoutDirection, .leftToRight)
            }
        }
        .padding(.top, Theme.Space.m)
    }

    private var headline: some View {
        VStack(spacing: 6) {
            Text(headlineText)
                .font(.system(size: 38, weight: .heavy, design: .rounded))
                .foregroundStyle(LinearGradient(colors: [.white, Theme.accent.opacity(0.95)], startPoint: .top, endPoint: .bottom))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text(subline)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private var headlineText: String {
        let name = model.settings.displayName
        switch session.kind {
        case .wake: return session.verified ? "בוקר טוב, \(name)" : "\(name), קום!"
        case .check: return session.verified ? "מעולה, \(name)" : "בדיקת פתע!"
        case .test: return session.verified ? "הניסיון עבר" : "\(name), קום!"
        }
    }

    private var subline: String {
        if session.verified { return "אתה ער. עכשיו לא חוזרים למיטה." }
        let left = max(0, session.requiredAnswers - session.answers)
        return left > 0 ? "עוד \(left) תשובות ברורות כדי שאשתוק" : "עוד רגע… תוכיח שאתה עומד"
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
        VStack(spacing: Theme.Space.m) {
            VStack(spacing: Theme.Space.s) {
                Text(session.aiLine.isEmpty ? "\(model.settings.displayName)…" : session.aiLine)
                    .font(.system(.title3, design: .rounded).weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .contentTransition(.opacity)
                    .animation(Theme.ease, value: session.aiLine)
                if !session.userLine.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "person.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(Theme.success)
                        Text(session.userLine)
                            .font(.subheadline)
                            .foregroundStyle(Theme.textMuted)
                            .lineLimit(2)
                    }
                }
            }
            .padding(Theme.Space.l)
            .frame(maxWidth: .infinity)
            .background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous).strokeBorder(Color.white.opacity(0.08)))

            if session.mathAvailable {
                offlinePanel
            } else {
                if let analysis = session.lastAnalysis {
                    AnalysisRow(analysis: analysis)
                        .transition(.opacity)
                }
                micHint
            }

            if session.kind == .test {
                GhostButton(title: "סיים ניסיון", icon: "xmark") { model.closeSession() }
            }
        }
    }

    @ViewBuilder private var micHint: some View {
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
            HStack(spacing: 6) {
                Image(systemName: "mic.fill")
                    .font(.caption)
                    .foregroundStyle(session.status == .listening ? Theme.success : Theme.textMuted)
                Text("תענה לו בקול, כמו מי שבאמת ער")
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private var offlinePanel: some View {
        Card {
            if !session.isOffline && !model.micGranted {
                Button {
                    Task { await model.requestMic() }
                } label: {
                    Label("אשר מיקרופון כדי לענות לו בקול", systemImage: "mic.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.accent)
                }
            }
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
            Text(goodSubtitle)
                .font(.body)
                .foregroundStyle(Theme.text.opacity(0.85))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let plan = model.plan, !plan.planText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, session.kind == .wake {
                Card {
                    Label("היום שלך", systemImage: "list.bullet.clipboard.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .labelStyle(TintedIconLabel())
                    Text(plan.planText)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(3)
                }
            }
            PrimaryButton(title: closeIn > 0 ? "יאללה, יום טוב (\(closeIn))" : "יאללה, יום טוב", icon: "checkmark") {
                model.closeSession()
            }
            .padding(.top, Theme.Space.xs)
        }
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .task {
            // The screen closes by itself: no nagging after he passed.
            guard !model.isQA else { return }
            closeIn = 15
            while closeIn > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                closeIn -= 1
            }
            model.closeSession()
        }
    }

    private var goodSubtitle: String {
        switch session.kind {
        case .wake:
            let when = "קמת ב-\(HebrewTime.clock(session.verifiedAt ?? Date()))."
            return model.settings.surpriseCheck ? when + " אל תחזור למיטה, בדיקת פתע בדרך." : when
        case .check: return "עברת את בדיקת הפתע. יום מוצלח!"
        case .test: return "ככה זה יישמע בבוקר. נתראה מחר."
        }
    }
}

// MARK: - Voice analysis

/// What the app measured in his last answer, so he sees why it did or did not count.
struct AnalysisRow: View {
    let analysis: VoiceAnalysis

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            item(ok: analysis.quick, icon: "timer",
                 text: analysis.latency.map { String(format: "תגובה %.1f ש׳", $0) } ?? "תגובה")
            item(ok: analysis.loudness != .weak, icon: "waveform",
                 text: analysis.loudness == .strong ? "קול חזק" : analysis.loudness == .medium ? "קול בינוני" : "קול חלש")
            item(ok: analysis.long, icon: "text.bubble", text: String(format: "%.1f ש׳ דיבור", analysis.duration))
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(analysis.clear ? "התשובה האחרונה נספרה" : "התשובה האחרונה לא נספרה")
    }

    private func item(ok: Bool, icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? Theme.success : Theme.danger)
            Text(text)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background((ok ? Theme.success : Theme.danger).opacity(0.10), in: Capsule())
        .overlay(Capsule().strokeBorder((ok ? Theme.success : Theme.danger).opacity(0.25)))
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
