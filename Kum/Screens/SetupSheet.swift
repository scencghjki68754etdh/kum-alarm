import SwiftUI

/// The evening screen: when to wake, what is waiting tomorrow, how hard to push.
struct SetupSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var time = SetupSheet.defaultTime(hour: 8, minute: 0)
    @State private var planText = ""
    @State private var hasLeave = false
    @State private var leave = SetupSheet.defaultTime(hour: 9, minute: 0)
    @State private var intensity: Intensity = .nudnik
    @State private var saving = false
    @State private var loaded = false
    @FocusState private var planFocused: Bool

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
                        if AudioIO.outputVolume < 0.4 {
                            Banner(icon: "speaker.wave.1.fill",
                                   text: "הווליום של הטלפון נמוך. בבוקר אני אנסה להגביר אותו לבד, אבל עדיף להגביר כבר עכשיו.",
                                   tone: Theme.warning)
                        }
                    }
                    .padding(Theme.Space.l)
                    .padding(.bottom, 120)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryButton(title: "לילה טוב · הפעל השכמה", icon: "moon.fill", isLoading: saving) {
                    Task { await save() }
                }
                .padding(.horizontal, Theme.Space.l)
                .padding(.vertical, Theme.Space.m)
                .background(Theme.bg.opacity(0.92).ignoresSafeArea())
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
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: Cards

    private var timeCard: some View {
        Card {
            FieldLabel(text: "מתי לקום?")
            DatePicker("שעת השכמה", selection: $time, displayedComponents: .hourAndMinute)
                .datePickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .environment(\.locale, Locale(identifier: "he_IL"))
            HStack {
                Image(systemName: "calendar")
                    .foregroundStyle(Theme.accent)
                Text(HebrewTime.dayLine(wakeDate) + " · " + HebrewTime.until(wakeDate.timeIntervalSinceNow))
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
            }
        }
    }

    private var planCard: some View {
        Card {
            FieldLabel(text: "מה מחכה לך מחר?")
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
                    .frame(minHeight: 110)
            }
            .padding(Theme.Space.s)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                .strokeBorder(planFocused ? Theme.accent.opacity(0.7) : Theme.border, lineWidth: planFocused ? 1.5 : 1))
            HelperText(text: "אפשר להכתיב בקול, עם המיקרופון שבמקלדת. בבוקר הוא ישתמש בזה כדי לזרז אותך.")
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
            FieldLabel(text: "כמה קשוח?")
            Picker("קשיחות", selection: $intensity) {
                ForEach(Intensity.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            HelperText(text: intensity.detail)
                .animation(Theme.ease, value: intensity)
        }
    }

    // MARK: Logic

    private static func defaultTime(hour: Int, minute: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: Date()) ?? Date()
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
        if let plan = model.plan {
            time = plan.wakeTime
            planText = plan.planText
            intensity = plan.intensity
            if let l = plan.leaveTime {
                hasLeave = true
                leave = l
            }
        }
    }

    private func save() async {
        saving = true
        let ok = await model.arm(wakeTime: wakeDate, planText: planText, leaveTime: leaveDate, intensity: intensity)
        saving = false
        if ok { dismiss() }
    }
}
