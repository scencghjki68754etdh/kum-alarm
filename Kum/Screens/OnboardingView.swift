import SwiftUI

/// First run: name, key, permissions. Everything can be changed later in the settings.
struct OnboardingView: View {
    @EnvironmentObject private var model: AppModel
    @State private var name = ""
    @State private var newKey = ""
    @State private var showScanner = false
    @State private var notificationsAsked = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        ZStack {
            NightSky(dawn: 0.22)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.Space.xl) {
                    hero
                    nameCard
                    keyCard
                    permissionsCard
                }
                .padding(Theme.Space.l)
                .padding(.bottom, 120)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom) {
            PrimaryButton(title: "בוא נתחיל", icon: "arrow.forward", isEnabled: !trimmedName.isEmpty) {
                model.settings.name = trimmedName
                model.settings.onboarded = true
            }
            .padding(.horizontal, Theme.Space.l)
            .padding(.vertical, Theme.Space.m)
            .background(Theme.bg.opacity(0.92).ignoresSafeArea())
        }
        .sheet(isPresented: $showScanner) {
            KeyScannerSheet { code in
                model.saveKey(code)
                showScanner = false
            }
        }
        .onAppear { name = model.settings.name }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var hero: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Orb(level: 0.05, calm: true)
                .frame(width: 120, height: 120)
                .scaleEffect(0.42)
                .frame(maxWidth: .infinity)
            Text("קום")
                .font(.system(size: 44, weight: .heavy, design: .rounded))
                .foregroundStyle(Theme.text)
            Text("השעון המעורר שמדבר איתך, בשם שלך, עד שאתה באמת קם. ואחר כך בודק שלא חזרת למיטה.")
                .font(.body)
                .foregroundStyle(Theme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Theme.Space.xl)
    }

    private var nameCard: some View {
        Card {
            FieldLabel(text: "איך לקרוא לך?")
            TextField("השם שלך", text: $name)
                .focused($nameFocused)
                .textContentType(.givenName)
                .font(.title3)
                .padding(Theme.Space.m)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous)
                    .strokeBorder(nameFocused ? Theme.accent.opacity(0.7) : Theme.border))
            HelperText(text: "בבוקר הוא יקרא לך ככה.")
        }
    }

    private var keyCard: some View {
        Card {
            HStack {
                FieldLabel(text: "מפתח לבינה המלאכותית")
                Spacer()
                if model.hasKey {
                    StatusPill(text: "שמור", color: Theme.success)
                }
            }
            if model.hasKey {
                HelperText(text: "המפתח שמור: \(model.maskedKey)")
                    .environment(\.layoutDirection, .leftToRight)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                SecondaryButton(title: "סרוק מהמחשב", icon: "qrcode.viewfinder") { showScanner = true }
                HStack {
                    SecureField("או הדבק מפתח", text: $newKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(Theme.Space.m)
                        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
                    if !newKey.isEmpty {
                        Button("שמור") {
                            model.saveKey(newKey)
                            newKey = ""
                        }
                        .fontWeight(.semibold)
                    }
                }
            }
            HelperText(text: "בלי מפתח השעון עדיין עובד, אבל מדבר בקול של הטלפון בלי שיחה אמיתית. אפשר להוסיף אותו גם אחר כך.")
        }
    }

    private var permissionsCard: some View {
        Card {
            FieldLabel(text: "הרשאות")
            OnboardingPermission(title: "שעונים מעוררים",
                                 detail: "כדי לצלצל גם כשהטלפון על שקט.",
                                 icon: "alarm.fill",
                                 granted: model.alarmAccess == .authorized) {
                Task { await model.requestAlarmAccess() }
            }
            OnboardingPermission(title: "מיקרופון",
                                 detail: "כדי שתוכל לענות לו בקול.",
                                 icon: "mic.fill",
                                 granted: model.micGranted) {
                Task { await model.requestMic() }
            }
            OnboardingPermission(title: "תנועה וצעדים",
                                 detail: "כדי לדעת שבאמת קמת והלכת.",
                                 icon: "figure.walk",
                                 granted: model.stepsGranted) {
                model.requestStepsAccess()
            }
            OnboardingPermission(title: "התראות",
                                 detail: "תזכורת יום לפני שתוקף ההתקנה נגמר.",
                                 icon: "bell.fill",
                                 granted: notificationsAsked) {
                Task {
                    await model.requestNotifications()
                    notificationsAsked = true
                }
            }
        }
    }
}

struct OnboardingPermission: View {
    let title: String
    let detail: String
    let icon: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 36, height: 36)
                .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.radiusControl, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text)
                Text(detail).font(.footnote).foregroundStyle(Theme.textMuted)
            }
            Spacer()
            if granted {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Theme.success)
            } else {
                Button("אשר", action: action)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.onAccent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Theme.accent, in: Capsule())
            }
        }
    }
}
