import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var setupTime: SetupRequest?
    @State private var showSettings = false
    @State private var confirmCancel = false

    /// Opens the evening screen, optionally with a time already picked.
    struct SetupRequest: Identifiable {
        let id = UUID()
        var time: Date?
    }

    var body: some View {
        NavigationStack {
            ZStack {
                NightSky(dawn: model.plan == nil ? 0.12 : 0.22)
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        header
                        banners
                        TimelineView(.periodic(from: .now, by: 20)) { context in
                            hero(now: context.date)
                        }
                        if let plan = model.plan, plan.phase == .armed {
                            planCard(plan)
                            nightTip
                        }
                    }
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.top, Theme.Space.s)
                    .padding(.bottom, 170)
                }
                .scrollIndicators(.hidden)
            }
            .safeAreaInset(edge: .bottom) { actions }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $setupTime) { request in
                SetupSheet(initialTime: request.time).environmentObject(model)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView().environmentObject(model)
            }
            .confirmationDialog("לבטל את ההשכמה של מחר?", isPresented: $confirmCancel, titleVisibility: .visible) {
                Button("בטל השכמה", role: .destructive) { model.disarm() }
                Button("השאר", role: .cancel) {}
            } message: {
                Text("כל השעונים של הלילה יימחקו, ושום דבר לא יעיר אותך.")
            }
            .onAppear {
                switch model.qaSheet {
                case "setup": setupTime = SetupRequest(time: nil)
                case "settings": showSettings = true
                default: break
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting)
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.text)
                Text(HebrewTime.dayLine(Date()))
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface.opacity(0.9), in: Circle())
                    .overlay(Circle().strokeBorder(Theme.border))
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("הגדרות")
        }
        .padding(.top, Theme.Space.l)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let name = model.settings.displayName
        switch h {
        case 5..<12: return "בוקר טוב, \(name)"
        case 12..<17: return "צהריים טובים, \(name)"
        case 17..<21: return "ערב טוב, \(name)"
        default: return "לילה טוב, \(name)"
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if !model.hasKey {
            Banner(icon: "key.fill",
                   text: "חסר מפתח לבינה המלאכותית. בלעדיו השעון ידבר בקול של הטלפון, בלי שיחה אמיתית.",
                   actionTitle: "הוסף מפתח") { showSettings = true }
        }
        if model.alarmAccess == .denied {
            Banner(icon: "alarm.waves.left.and.right.fill",
                   text: "אין הרשאה לשעונים מעוררים, אז הצלצולים לא יעבדו. אפשר לאשר בהגדרות של האייפון.",
                   tone: Theme.danger,
                   actionTitle: "פתח הגדרות") { openSystemSettings() }
        }
        if !model.micGranted {
            Banner(icon: "mic.slash.fill",
                   text: "אין הרשאה למיקרופון, אז לא תוכל לענות לו בקול.",
                   actionTitle: "אשר מיקרופון") { Task { await model.requestMic() } }
        }
        if model.expiresSoon, let expiry = model.expiry {
            Banner(icon: "hourglass",
                   text: "תוקף ההתקנה נגמר \(HebrewTime.dayLine(expiry)) ב-\(HebrewTime.clock(expiry)). אחרי זה השעון יפסיק לעבוד, אז צריך להתקין אותו מחדש מהמחשב.",
                   tone: Theme.danger)
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    // MARK: Hero

    @ViewBuilder private func hero(now: Date) -> some View {
        if let plan = model.plan {
            switch plan.phase {
            case .armed: armedHero(plan, now: now)
            case .verified, .done: morningHero(plan, now: now)
            }
        } else {
            emptyHero(now: now)
        }
    }

    private func armedHero(_ plan: WakePlan, now: Date) -> some View {
        let start = plan.armedAt ?? plan.wakeTime.addingTimeInterval(-8 * 3600)
        let total = max(60, plan.wakeTime.timeIntervalSince(start))
        let progress = now.timeIntervalSince(start) / total
        return GlowCard {
            HStack {
                StatusPill(text: "דרוך", color: Theme.success, pulsing: true)
                Spacer()
                Text(HebrewTime.until(plan.wakeTime.timeIntervalSince(now)))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.accent)
            }
            SunriseDial(progress: progress)
                .frame(height: 120)
                .padding(.top, Theme.Space.xs)
            VStack(spacing: 2) {
                Text(HebrewTime.clock(plan.wakeTime))
                    .font(Theme.clockFont(76))
                    .foregroundStyle(
                        LinearGradient(colors: [Theme.text, Theme.text.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                    )
                    .environment(\.layoutDirection, .leftToRight)
                    .accessibilityLabel("השכמה ב-\(HebrewTime.clock(plan.wakeTime))")
                Text(HebrewTime.dayLine(plan.wakeTime, now: now))
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, -Theme.Space.l)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: Theme.Space.s), GridItem(.flexible())], spacing: Theme.Space.s) {
                InfoChip(icon: "phone.arrow.down.left.fill", text: "שיחה על מסך הנעילה")
                InfoChip(icon: model.settings.sound.icon, text: "צליל " + model.settings.sound.title)
                InfoChip(icon: "repeat", text: "שוב כל \(HebrewTime.minutes(model.settings.repeatMinutes))")
                InfoChip(icon: "flame.fill", text: plan.intensity.title)
            }
            .padding(.top, Theme.Space.xs)
        }
    }

    private func morningHero(_ plan: WakePlan, now: Date) -> some View {
        GlowCard {
            HStack(spacing: Theme.Space.l) {
                ZStack {
                    Circle().fill(Theme.success.opacity(0.14)).frame(width: 64, height: 64)
                    Image(systemName: plan.phase == .done ? "checkmark.seal.fill" : "sun.max.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(plan.phase == .done ? Theme.success : Theme.accent)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("קמת ב-\(HebrewTime.clock(plan.verifiedAt ?? now))")
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .foregroundStyle(Theme.text)
                    Text(plan.phase == .done
                         ? "עברת גם את בדיקת הפתע. אפשר כבר להגדיר את ההשכמה הבאה."
                         : "בדיקת פתע בדרך. אל תחזור למיטה.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textMuted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let report = plan.lastReport {
                ReportGrid(report: report)
                    .padding(.top, Theme.Space.xs)
            }
        }
    }

    private func emptyHero(now: Date) -> some View {
        GlowCard {
            VStack(spacing: Theme.Space.m) {
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Theme.night.opacity(0.55), .clear], center: .center, startRadius: 4, endRadius: 60))
                        .frame(width: 120, height: 120)
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(LinearGradient(colors: [Theme.accent, Theme.accentDeep], startPoint: .top, endPoint: .bottom))
                }
                Text("מתי להעיר אותך?")
                    .font(.system(.title2, design: .rounded).weight(.bold))
                    .foregroundStyle(Theme.text)
                Text("תבחר שעה. בבוקר הוא קורא לך בשם, חופר עד שאתה עומד, ובודק שלא חזרת למיטה.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: Theme.Space.s) {
                    ForEach(["06:30", "07:00", "07:30", "08:00"], id: \.self) { text in
                        PresetChip(text: text, selected: false) {
                            setupTime = SetupRequest(time: SetupSheet.time(from: text))
                        }
                    }
                }
                .padding(.top, Theme.Space.xs)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, Theme.Space.s)
        }
    }

    private func planCard(_ plan: WakePlan) -> some View {
        Card {
            HStack {
                Label("מה מחכה לך", systemImage: "list.bullet.clipboard.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .labelStyle(TintedIconLabel())
                Spacer()
                if let leave = plan.leaveTime {
                    InfoChip(icon: "figure.walk", text: "יציאה ב-\(HebrewTime.clock(leave))")
                }
            }
            let text = plan.planText.trimmingCharacters(in: .whitespacesAndNewlines)
            Text(text.isEmpty ? "לא סיפרת. הוא ישאל אותך בבוקר." : text)
                .font(.body)
                .foregroundStyle(text.isEmpty ? Theme.textMuted : Theme.text)
                .lineLimit(5)
        }
    }

    private var nightTip: some View {
        HStack(alignment: .top, spacing: Theme.Space.m) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(Theme.night)
                .font(.body)
            Text(model.settings.nightMode
                 ? "השאר את האפליקציה פתוחה ברקע (בלי להחליק אותה החוצה) והטלפון בטעינה. כך בדיוק בשעה תקבל שיחה על מסך הנעילה. אם תסגור אותה, צלצולי המערכת עדיין יגיעו כל 2 דקות, וכל עצירה פותחת את הקול."
                 : "מצב לילה כבוי: בבוקר יצלצל שעון, והשיחה תתחיל כשתעצור אותו.")
                .font(.footnote)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Space.xs)
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: Theme.Space.s) {
            if let plan = model.plan, plan.phase == .armed {
                SecondaryButton(title: "ערוך השכמה", icon: "slider.horizontal.3") { setupTime = SetupRequest(time: nil) }
                GhostButton(title: "בטל השכמה", icon: "xmark", tint: Theme.danger) { confirmCancel = true }
            } else {
                PrimaryButton(title: "הגדר השכמה", icon: "alarm.fill") { setupTime = SetupRequest(time: nil) }
                GhostButton(title: "נסה השכמה עכשיו", icon: "waveform") { model.startTest() }
            }
        }
        .padding(.horizontal, Theme.Space.l)
        .padding(.top, Theme.Space.m)
        .padding(.bottom, Theme.Space.s)
        .background(
            LinearGradient(colors: [Theme.bg.opacity(0), Theme.bg.opacity(0.95), Theme.bg],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
    }
}

/// Label whose icon takes the accent color.
struct TintedIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 8) {
            configuration.icon.foregroundStyle(Theme.accent)
            configuration.title
        }
    }
}
