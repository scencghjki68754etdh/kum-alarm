import MediaPlayer
import SwiftUI

/// The morning screen. There is no close button until he passes.
struct WakeView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: WakeSession
    @FocusState private var mathFocused: Bool
    @State private var closeIn = 0
    @State private var showReaction = false
    @State private var savedBrightness: CGFloat?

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
                    ProgressRing(segments: 4,
                                 filled: session.verified ? 4 : session.progress.passedCount,
                                 tint: session.verified ? Theme.success : Theme.accent)
                        .frame(width: 232, height: 232)
                    Orb(level: session.verified ? 0.1 : session.level,
                        tone: session.verified ? Theme.success : Theme.accent,
                        toneDeep: session.verified ? Color(hex: 0x15803D) : Theme.accentDeep,
                        calm: session.verified)
                        .scaleEffect(0.64)
                }
                .frame(height: 244)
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
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            // Bright light helps against morning grogginess: full screen brightness while waking.
            if session.kind != .test && !model.isQA {
                savedBrightness = UIScreen.main.brightness
                UIScreen.main.brightness = 1.0
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if let savedBrightness { UIScreen.main.brightness = savedBrightness }
        }
        .sheet(isPresented: $showReaction) {
            ReactionTestSheet { results in
                session.recordReaction(results)
            }
            .presentationDetents([.medium])
        }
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
        let done = session.progress.passedCount
        return done == 0 ? "ארבעה שלבים, ואני משתחרר ממך" : "עברת \(done) מתוך 4 שלבים"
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
                StagesPanel(progress: session.progress, analysis: session.lastAnalysis)
                if !session.progress.thinkingPassed {
                    Button {
                        showReaction = true
                    } label: {
                        Label("בדיקת תגובה מהירה (10 שניות)", systemImage: "bolt.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }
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
            if let report = session.report {
                ReportGrid(report: report)
            }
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
            closeIn = 25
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

// MARK: - Stages

/// The four stages of waking, live: what counts, what is missing, and the numbers behind it.
struct StagesPanel: View {
    let progress: WakeProgress
    let analysis: VoiceAnalysis?

    var body: some View {
        VStack(spacing: 7) {
            row(ok: progress.voiceOK, icon: "waveform", title: "קול ברור", value: voiceText)
            row(ok: progress.thinkingPassed, icon: "brain.head.profile", title: "חשיבה",
                value: progress.thinkingOK ? "ענית נכון"
                    : progress.reactionOK ? "תגובה \(progress.reactionMs ?? 0) מ״ש"
                    : progress.reactionMs.map { "תגובה איטית: \($0) מ״ש" } ?? "ממתין לתשובה")
            row(ok: progress.standingOK, icon: "figure.stand", title: "מחוץ למיטה",
                value: progress.standingOK ? "אישרת שאתה עומד" : "עוד לא")
            row(ok: progress.movingOK, icon: "figure.walk", title: "תנועה", value: movementText)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
        .animation(Theme.ease, value: progress)
    }

    private var voiceText: String {
        var text = "\(min(progress.clearAnswers, progress.required))/\(progress.required)"
        if let a = analysis {
            if a.clear {
                text += a.latency.map { String(format: " · תגובה %.1f ש׳", $0) } ?? ""
            } else if !a.long {
                text += " · האחרונה קצרה מדי"
            } else if a.loudness == .weak {
                text += " · האחרונה חלשה מדי"
            } else {
                text += " · האחרונה איטית מדי"
            }
        }
        return text
    }

    private var movementText: String {
        if progress.steps > 0 { return "\(progress.steps) צעדים" }
        if progress.stillFor >= 20 { return "הטלפון לא זז \(Int(progress.stillFor)) ש׳" }
        return progress.moved ? "הטלפון זז" : "ממתין"
    }

    private func row(ok: Bool, icon: String, title: String, value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
                .font(.body.weight(.semibold))
                .foregroundStyle(ok ? Theme.success : Theme.textMuted)
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 18)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
            Spacer(minLength: 8)
            Text(value)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(ok ? Theme.success : Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The morning in numbers.
struct ReportGrid: View {
    let report: WakeReport

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
            tile(icon: "stopwatch", value: report.durationText, label: "עד שקמת")
            tile(icon: "waveform", value: "\(report.clearAnswers)/\(report.answers)", label: "תשובות ברורות")
            tile(icon: "figure.walk", value: "\(report.steps)", label: "צעדים")
            tile(icon: "bell.badge", value: "\(report.nudges)", label: "פעמים שדחקתי בך")
        }
    }

    private func tile(icon: String, value: String, label: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
            Text(value)
                .font(.system(.headline, design: .rounded).monospacedDigit())
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Theme.surface.opacity(0.7), in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous).strokeBorder(Theme.border))
    }
}

// MARK: - Reaction test

/// Tap when the circle lights up, three times. The standard objective check of alertness
/// (a short, morning-lenient psychomotor vigilance test): people judge their own alertness badly.
struct ReactionTestSheet: View {
    let onDone: ([Int]) -> Void
    @Environment(\.dismiss) private var dismiss

    private enum Phase: Equatable { case ready, waiting, go, early, finished }
    @State private var phase: Phase = .ready
    @State private var results: [Int] = []
    @State private var goAt = Date()
    @State private var trial = 0

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            Text(title)
                .font(.system(.title2, design: .rounded).weight(.bold))
                .foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(Theme.textMuted)
                .multilineTextAlignment(.center)
            Button(action: tap) {
                Circle()
                    .fill(circleColor)
                    .frame(width: 170, height: 170)
                    .overlay(Text(circleText).font(.title3.weight(.bold)).foregroundStyle(Theme.onAccent))
                    .shadow(color: circleColor.opacity(0.6), radius: phase == .go ? 30 : 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(circleText)
            HStack(spacing: Theme.Space.s) {
                ForEach(results.indices, id: \.self) { i in
                    Text("\(results[i]) מ״ש")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(results[i] <= 600 ? Theme.success : Theme.warning)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(Theme.surfaceRaised, in: Capsule())
                }
            }
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

    private var title: String {
        switch phase {
        case .finished: return ReactionRule.passed(results) ? "חד כמו תער ✓" : "עדיין איטי"
        default: return "בדיקת תגובה \(min(trial + 1, 3)) מתוך 3"
        }
    }

    private var subtitle: String {
        switch phase {
        case .ready: return "כשהעיגול נדלק בכתום, לגעת בו מהר ככל האפשר."
        case .waiting: return "חכה…"
        case .go: return "עכשיו!"
        case .early: return "מוקדם מדי. מתחילים את הניסיון מחדש."
        case .finished:
            return "חציון: \(ReactionRule.median(results) ?? 0) מילישניות. " +
                (ReactionRule.passed(results) ? "שלב החשיבה הושלם." : "אפשר לנסות שוב.")
        }
    }

    private var circleColor: Color {
        switch phase {
        case .go: return Theme.accent
        case .early: return Theme.danger
        case .finished: return ReactionRule.passed(results) ? Theme.success : Theme.surfaceRaised
        default: return Theme.surfaceRaised
        }
    }

    private var circleText: String {
        switch phase {
        case .ready: return "התחל"
        case .waiting: return ""
        case .go: return "גע!"
        case .early: return "שוב"
        case .finished: return ReactionRule.passed(results) ? "סגור" : "שוב"
        }
    }

    private func tap() {
        switch phase {
        case .ready, .early:
            arm()
        case .waiting:
            phase = .early
        case .go:
            results.append(Int(Date().timeIntervalSince(goAt) * 1000))
            trial += 1
            if results.count >= 3 {
                phase = .finished
                onDone(results)
            } else {
                arm()
            }
        case .finished:
            if ReactionRule.passed(results) {
                dismiss()
            } else {
                results = []
                trial = 0
                arm()
            }
        }
    }

    private func arm() {
        phase = .waiting
        let current = trial
        let delay = Double.random(in: 1.2...3.2)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard phase == .waiting, trial == current else { return }
            goAt = Date()
            phase = .go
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
