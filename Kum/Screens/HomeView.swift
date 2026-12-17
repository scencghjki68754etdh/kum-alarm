import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showSetup = false
    @State private var showSettings = false
    @State private var confirmCancel = false

    var body: some View {
        NavigationStack {
            ZStack {
                NightSky(dawn: model.plan == nil ? 0.12 : 0.2)
                ScrollView {
                    VStack(alignment: .leading, spacing: Theme.Space.xl) {
                        header
                        banners
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            heroCard(now: context.date)
                        }
                        if let plan = model.plan, plan.phase == .armed {
                            planCard(plan)
                            nightTip
                        }
                    }
                    .padding(.horizontal, Theme.Space.l)
                    .padding(.top, Theme.Space.s)
                    .padding(.bottom, 160)
                }
                .scrollIndicators(.hidden)
            }
            .safeAreaInset(edge: .bottom) { actions }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $showSetup) {
                SetupSheet().environmentObject(model)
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
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.text)
                Text(HebrewTime.dayLine(Date()))
                    .font(.subheadline)
                    .foregroundStyle(Theme.textMuted)
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(width: 44, height: 44)
                    .background(Theme.surface, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.border))
            }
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

    @ViewBuilder private func heroCard(now: Date) -> some View {
        Card(padding: Theme.Space.xl) {
            if let plan = model.plan {
                switch plan.phase {
                case .armed:
                    HStack {
                        StatusPill(text: "דרוך", color: Theme.success, pulsing: true)
                        Spacer()
                        Text(HebrewTime.until(plan.wakeTime.timeIntervalSince(now)))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.textMuted)
                    }
                    Text(HebrewTime.clock(plan.wakeTime))
                        .font(Theme.clockFont(84))
                        .foregroundStyle(Theme.text)
                        .environment(\.layoutDirection, .leftToRight)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, Theme.Space.xs)
                        .accessibilityLabel("השכמה ב-\(HebrewTime.clock(plan.wakeTime))")
                    Text(HebrewTime.dayLine(plan.wakeTime, now: now))
                        .font(.subheadline)
                        .foregroundStyle(Theme.textMuted)
                        .frame(maxWidth: .infinity, alignment: .center)
                    Divider().overlay(Theme.border).padding(.vertical, Theme.Space.xs)
                    factRow(icon: "repeat", text: "מצלצל שוב כל \(HebrewTime.minutes(model.settings.repeatMinutes)), עד שתוכיח שקמת")
                    factRow(icon: "flame", text: "רמת קשיחות: \(plan.intensity.title)")
                    if model.settings.surpriseCheck {
                        factRow(icon: "eye", text: "בדיקת פתע כמה דקות אחרי שתקום")
                    }
                case .verified:
                    StatusPill(text: "קמת", color: Theme.success)
                    Text("קמת ב-\(HebrewTime.clock(plan.verifiedAt ?? now))")
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.text)
                    HelperText(text: "בדיקת פתע בדרך. אל תחזור למיטה, הוא יבדוק אותך.")
                case .done:
                    StatusPill(text: "הבוקר הצליח", color: Theme.success)
                    Text("קמת ב-\(HebrewTime.clock(plan.verifiedAt ?? now))")
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.text)
                    HelperText(text: "עברת גם את בדיקת הפתע. אפשר להגדיר כבר את ההשכמה הבאה.")
                }
            } else {
                VStack(spacing: Theme.Space.m) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(Theme.accent)
                        .padding(.bottom, Theme.Space.xs)
                    Text("עוד לא הגדרת השכמה")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(Theme.text)
                    Text("תגיד לי מתי לקום ומה מחכה לך מחר, ואני כבר אדאג שתקום. בשם שלך, בקול, ובלי לוותר.")
                        .font(.subheadline)
                        .foregroundStyle(Theme.textMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, Theme.Space.l)
            }
        }
    }

    private func factRow(icon: String, text: String) -> some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 20)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.text)
        }
    }

    private func planCard(_ plan: WakePlan) -> some View {
        Card {
            HStack {
                FieldLabel(text: "מה מחכה לך")
                Spacer()
                if let leave = plan.leaveTime {
                    Label("יציאה ב-\(HebrewTime.clock(leave))", systemImage: "figure.walk")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.accent)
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
                .foregroundStyle(Theme.night.opacity(1))
                .font(.body)
            Text(model.settings.nightMode
                 ? "השאר את האפליקציה פתוחה ברקע (בלי להחליק אותה החוצה), והטלפון בטעינה. כך בבוקר היא תתחיל לדבר בעצמה. גם אם תסגור אותה, הצלצולים יגיעו."
                 : "מצב לילה כבוי: בבוקר יצלצל שעון, והשיחה תתחיל כשתלחץ על \"דבר איתי\" או תפתח את האפליקציה.")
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
                SecondaryButton(title: "ערוך השכמה", icon: "slider.horizontal.3") { showSetup = true }
                GhostButton(title: "בטל השכמה", icon: "xmark", tint: Theme.danger) { confirmCancel = true }
            } else {
                PrimaryButton(title: "הגדר השכמה", icon: "alarm.fill") { showSetup = true }
                GhostButton(title: "נסה שיחה עכשיו", icon: "waveform") { model.startTest() }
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
