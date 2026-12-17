import AVFoundation
import SwiftUI

/// The evening screen: when to wake, what is waiting tomorrow, how hard to push, which sound.
struct SetupSheet: View {
    var initialTime: Date? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var time = SetupSheet.time(from: "08:00")
    @State private var planText = ""
    @State private var hasLeave = false
    @State private var leave = SetupSheet.time(from: "09:00")
    @State private var intensity: Intensity = .nudnik
    @State private var sound: AlarmSound = .rise
    @State private var saving = false
    @State private var loaded = false
    @FocusState private var planFocused: Bool

    init(initialTime: Date? = nil) {
        self.initialTime = initialTime
    }

    static let presets = ["05:30", "06:00", "06:30", "07:00", "07:30", "08:00", "08:30", "09:00"]

    var body: some View {
        NavigationStack {
            ZStack {
                NightSky(dawn: 0.1)
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        timeCard
                        if model.expiresBefore(wakeDate) {
                            Banner(icon: "exclamationmark.triangle.fill",
                                   text: "תוקף ההתקנה נגמר לפני ההשכמה. השעון לא יעבוד! צריך להתקין את האפליקציה מחדש מהמחשב לפני השינה.",
                                   tone: Theme.danger)
                        }
                        planCard
                        leaveCard
                        intensityCard
                        soundCard
                        if AudioIO.outputVolume < 0.4 {
                            Banner(icon: "speaker.wave.1.fill",
                                   text: "הווליום של הטלפון נמוך. בבוקר אני מגביר אותו לבד, אבל עדיף להגביר כבר עכשיו.",
                                   tone: Theme.warning)
                        }
                    }
                    .padding(Theme.Space.l)
                    .padding(.bottom, 120)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: saving ? "מקליט את הצלצולים המדברים…" : "לילה טוב · הפעל השכמה ל-\(HebrewTime.clock(wakeDate))",
                              icon: "moon.fill", isLoading: saving) {
                    Task { await save() }
                }
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.m)
                .background(Theme.bg.opacity(0.94).ignoresSafeArea())
            }
            .navigationTitle(model.plan == nil ? "השכמה חדשה" : "עריכת השכמה")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("ביטול") { dismiss() }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("סיום") { planFocused = false }
                }
            }
            .onAppear(perform: load)
            .onDisappear { SoundPreview.stop() }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: Cards

    private var timeCard: some View {
        GlowCard {
            HStack {
                Label("מתי לקום?", systemImage: "alarm.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .labelStyle(TintedIconLabel())
                Spacer()
                Text(HebrewTime.dayLine(wakeDate))
                    .font(.footnote)
                    .foregroundStyle(Theme.textMuted)
            }
            DatePicker("שעת השכמה", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .clipped()
                .environment(\.locale, Locale(identifier: "he_IL"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s), count: 4), spacing: Theme.Space.s) {
                ForEach(Self.presets, id: \.self) { text in
                    PresetChip(text: text, selected: HebrewTime.clock(time) == text) {
                        withAnimation(Theme.ease) { time = Self.time(from: text) }
                    }
                }
            }
            HStack(spacing: Theme.Space.s) {
                Image(systemName: "bed.double.fill")
                    .foregroundStyle(Theme.night)
                Text(sleepLine)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private var sleepLine: String {
        let interval = wakeDate.timeIntervalSinceNow
        let total = Int(interval / 60)
        let h = total / 60
        let m = total % 60
        let text: String
        if h == 0 { text = HebrewTime.minutes(m) }
        else if m == 0 { text = HebrewTime.hours(h) }
        else { text = HebrewTime.hours(h) + (m == 1 ? " ו" : " ו-") + HebrewTime.minutes(m) }
        return "אם תירדם עכשיו: " + text + " שינה"
    }

    private var planCard: some View {
        Card {
            Label("מה מחכה לך מחר?", systemImage: "list.bullet.clipboard.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                .labelStyle(TintedIconLabel())
            ZStack(alignment: .topLeading) {
                if planText.isEmpty {
                    Text("למשל: פגישה עם רואה החשבון ב-9:30, לאסוף את הילדים, להתקשר לבנק")
                        .font(.body)
                        .foregroundStyle(Theme.textMuted.opacity(0.7))
                        .padding(.top, 8)
                        .padding(.horizontal, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $planText)
                    .focused($planFocused)
                    .scrollContentBackground(.hidden)
                    .font(.body)
                    .foregroundStyle(Theme.text)
                    .frame(minHeight: 100)
            }
            .padding(Theme.Space.s)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                .strokeBorder(planFocused ? Theme.accent.opacity(0.7) : Theme.border, lineWidth: planFocused ? 1.5 : 1))
            HelperText(text: "אפשר להכתיב בקול עם המיקרופון שבמקלדת. בבוקר הוא משתמש בזה כדי לזרז אותך.")
        }
    }

    private var leaveCard: some View {
        Card {
            Toggle(isOn: $hasLeave.animation(Theme.ease)) {
                VStack(alignment: .leading, spacing: 2) {
                    FieldLabel(text: "יש שעה שאני חייב לצאת")
                    HelperText(text: "הוא יספור לך לאחור את הדקות שנשארו.")
                }
            }
            .tint(Theme.accent)
            if hasLeave {
                DatePicker("שעת יציאה", selection: $leave, displayedComponents: .hourAndMinute)
                    .foregroundStyle(Theme.text)
                    .environment(\.locale, Locale(identifier: "he_IL"))
            }
        }
    }

    private var intensityCard: some View {
        Card {
            Label("כמה קשוח?", systemImage: "flame.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                .labelStyle(TintedIconLabel())
            HStack(spacing: Theme.Space.s) {
                ChoiceTile(icon: "leaf.fill", title: Intensity.gentle.title, selected: intensity == .gentle) { intensity = .gentle }
                ChoiceTile(icon: "flame.fill", title: Intensity.nudnik.title, selected: intensity == .nudnik) { intensity = .nudnik }
                ChoiceTile(icon: "bolt.fill", title: Intensity.merciless.title, selected: intensity == .merciless) { intensity = .merciless }
            }
            HelperText(text: intensity.detail)
                .animation(Theme.ease, value: intensity)
        }
    }

    private var soundCard: some View {
        Card {
            Label("צליל ההשכמה", systemImage: "speaker.wave.3.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.text)
                .labelStyle(TintedIconLabel())
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.s), count: 3), spacing: Theme.Space.s) {
                ForEach(AlarmSound.allCases) { option in
                    ChoiceTile(icon: option.icon, title: option.title, selected: sound == option) {
                        sound = option
                        SoundPreview.play(option.fileName)
                    }
                }
            }
            HelperText(text: sound.detail + ". לחיצה משמיעה דוגמה.")
                .animation(Theme.ease, value: sound)
        }
    }

    // MARK: Logic

    static func time(from text: String) -> Date {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        let hour = parts.first ?? 8
        let minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
    }

    private var wakeDate: Date {
        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
        return ChainPlanner.nextOccurrence(hour: c.hour ?? 8, minute: c.minute ?? 0, after: Date())
    }

    private var leaveDate: Date? {
        guard hasLeave else { return nil }
        let c = Calendar.current.dateComponents([.hour, .minute], from: leave)
        return ChainPlanner.nextOccurrence(hour: c.hour ?? 9, minute: c.minute ?? 0, after: wakeDate.addingTimeInterval(-60))
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        intensity = model.settings.intensity
        sound = model.settings.sound
        if let plan = model.plan {
            time = plan.wakeTime
            planText = plan.planText
            intensity = plan.intensity
            if let l = plan.leaveTime {
                hasLeave = true
                leave = l
            }
        }
        if let initialTime { time = initialTime }
    }

    private func save() async {
        saving = true
        SoundPreview.stop()
        model.settings.sound = sound
        let ok = await model.arm(wakeTime: wakeDate, planText: planText, leaveTime: leaveDate, intensity: intensity)
        saving = false
        if ok { dismiss() }
    }
}

/// Plays a short sample of an alarm sound when it is picked.
enum SoundPreview {
    private static var player: AVAudioPlayer?
    private static var token = 0

    static func play(_ file: String) {
        stop()
        let name = (file as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav") else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        player = try? AVAudioPlayer(contentsOf: url)
        player?.volume = 0.8
        player?.play()
        token += 1
        let mine = token
        // A sample, not the whole alarm.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if token == mine { stop() } }
    }

    static func stop() {
        player?.stop()
        player = nil
    }
}
