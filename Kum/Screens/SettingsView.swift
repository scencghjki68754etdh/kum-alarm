import SwiftUI
import UserNotifications
import VisionKit

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var newKey = ""
    @State private var keyResult: String?
    @State private var testing = false
    @State private var showScanner = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("השם שלך", text: $model.settings.name)
                        .textContentType(.givenName)
                } header: {
                    Text("איך לקרוא לך?")
                } footer: {
                    Text("בבוקר הוא יקרא לך בשם הזה.")
                }

                KeySection(newKey: $newKey, keyResult: $keyResult, testing: $testing,
                           showScanner: $showScanner, confirmDelete: $confirmDelete)

                Section("הקול והצליל") {
                    Picker("צליל השכמה", selection: $model.settings.sound) {
                        ForEach(AlarmSound.allCases) { Text($0.title).tag($0) }
                    }
                    .onChange(of: model.settings.sound) { _, newValue in
                        SoundPreview.play(newValue.fileName)
                    }
                    Picker("קול", selection: $model.settings.voice) {
                        ForEach(VoiceOption.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("מודל", selection: $model.settings.model) {
                        ForEach(ModelOption.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    Picker("קשיחות ברירת מחדל", selection: $model.settings.intensity) {
                        ForEach(Intensity.allCases) { Text($0.title).tag($0) }
                    }
                }

                Section {
                    Picker("לצלצל שוב כל", selection: $model.settings.repeatMinutes) {
                        ForEach([2, 3, 5], id: \.self) { Text(HebrewTime.minutes($0)).tag($0) }
                    }
                    Picker("להמשיך לצלצל במשך", selection: $model.settings.chainMinutes) {
                        ForEach([20, 30, 45, 60], id: \.self) { Text(HebrewTime.minutes($0)).tag($0) }
                    }
                    Toggle("בדיקת פתע אחרי שקמתי", isOn: $model.settings.surpriseCheck)
                    Toggle("מצב לילה", isOn: $model.settings.nightMode)
                } header: {
                    Text("השכמה")
                } footer: {
                    Text("במצב לילה האפליקציה נשארת ערה ברקע, כדי שבבוקר תתחיל לדבר בעצמה בלי שתיגע בטלפון. זה צורך קצת סוללה, אז עדיף שהטלפון יהיה בטעינה. השינויים כאן חלים מההשכמה הבאה שתגדיר.")
                }

                PermissionsSection()

                Section {
                    Text("אם אתה ישן דרך שעונים חזקים באופן קבוע, גם כשאתה ישן מספיק, כדאי לבדוק את זה אצל רופא שינה. זה יכול להיות דום נשימה בשינה, שעון ביולוגי מאוחר או עייפות יתר, ויש להם טיפול.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                    Text("ב-15 עד 30 הדקות הראשונות אחרי ההשכמה הריכוז עוד נמוך. לא כדאי לנהוג מיד אחרי שקמת.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                } header: {
                    Text("על השינה")
                }

                Section {
                    NavigationLink {
                        DiagView()
                    } label: {
                        Label("יומן אבחון", systemImage: "list.bullet.rectangle")
                    }
                } header: {
                    Text("אבחון")
                } footer: {
                    Text("כל שלב של הלילה וההשכמה, עם שעה מדויקת. אם משהו לא עבד, תעתיק ותשלח.")
                }

                Section("האפליקציה") {
                    LabeledContent("גרסה", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                    if let expiry = model.expiry {
                        LabeledContent("תוקף ההתקנה", value: HebrewTime.dayLine(expiry) + " " + HebrewTime.clock(expiry))
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(NightSky(dawn: 0.06))
            .navigationTitle("הגדרות")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("סיום") { dismiss() }
                }
            }
            .sheet(isPresented: $showScanner) {
                KeyScannerSheet { code in
                    model.saveKey(code)
                    showScanner = false
                }
            }
        }
    }
}

/// Paste, scan, test or delete the API key. The key itself is never shown.
struct KeySection: View {
    @EnvironmentObject private var model: AppModel
    @Binding var newKey: String
    @Binding var keyResult: String?
    @Binding var testing: Bool
    @Binding var showScanner: Bool
    @Binding var confirmDelete: Bool

    var body: some View {
        Section {
            HStack {
                Text("מפתח שמור")
                Spacer()
                Text(model.hasKey ? model.maskedKey : "אין")
                    .foregroundStyle(model.hasKey ? Theme.success : Theme.textMuted)
                    .environment(\.layoutDirection, .leftToRight)
            }
            Button {
                showScanner = true
            } label: {
                Label("סרוק מפתח מהמחשב", systemImage: "qrcode.viewfinder")
            }
            HStack {
                SecureField("או הדבק מפתח כאן", text: $newKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !newKey.isEmpty {
                    Button("שמור") {
                        model.saveKey(newKey)
                        newKey = ""
                        keyResult = nil
                    }
                    .fontWeight(.semibold)
                }
            }
            if model.hasKey {
                Button {
                    Task {
                        testing = true
                        keyResult = await model.testKey()
                        testing = false
                    }
                } label: {
                    HStack {
                        Label("בדוק שהמפתח עובד", systemImage: "checkmark.shield")
                        Spacer()
                        if testing { ProgressView() }
                    }
                }
                .disabled(testing)
                if let keyResult {
                    Text(keyResult)
                        .font(.footnote)
                        .foregroundStyle(Theme.textMuted)
                }
                Button("מחק את המפתח מהטלפון", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("למחוק את המפתח?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("מחק", role: .destructive) { model.deleteKey() }
                        Button("ביטול", role: .cancel) {}
                    } message: {
                        Text("בלי מפתח השעון ידבר רק בקול של הטלפון, בלי שיחה.")
                    }
            }
        } header: {
            Text("בינה מלאכותית")
        } footer: {
            Text("המפתח נשמר במחזיק המפתחות המוצפן של האייפון. הוא נשלח רק לשירות הבינה המלאכותית עצמו, בזמן שיחה.")
        }
    }
}

/// Shows the diagnostic log and copies it.
struct DiagView: View {
    @State private var text = ""
    @State private var copied = false

    var body: some View {
        ScrollView {
            Text(text.isEmpty ? "היומן ריק" : text)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.text)
                .environment(\.layoutDirection, .leftToRight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .padding()
        }
        .background(Theme.bg)
        .navigationTitle("יומן אבחון")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(copied ? "הועתק ✓" : "העתק יומן") {
                    UIPasteboard.general.string = String(text.suffix(60_000))
                    copied = true
                }
            }
            ToolbarItem(placement: .secondaryAction) {
                Button("נקה", role: .destructive) {
                    DiagLog.clear()
                    text = ""
                }
            }
        }
        .onAppear { text = DiagLog.read() }
    }
}

struct PermissionsSection: View {
    @EnvironmentObject private var model: AppModel
    @State private var notificationsAsked = false

    var body: some View {
        Section {
            PermissionRow(title: "שעונים מעוררים", icon: "alarm.fill",
                          granted: model.alarmAccess == .authorized,
                          denied: model.alarmAccess == .denied) {
                Task { await model.requestAlarmAccess() }
            }
            PermissionRow(title: "מיקרופון", icon: "mic.fill", granted: model.micGranted, denied: false) {
                Task { await model.requestMic() }
            }
            PermissionRow(title: "תנועה וצעדים", icon: "figure.walk", granted: model.stepsGranted, denied: false) {
                model.requestStepsAccess()
            }
            PermissionRow(title: "התראות (תזכורת לפני שהתוקף נגמר)", icon: "bell.fill",
                          granted: notificationsAsked, denied: false) {
                Task {
                    await model.requestNotifications()
                    notificationsAsked = true
                }
            }
        } header: {
            Text("הרשאות")
        } footer: {
            Text("כדי ששיחת ההשכמה תצלצל גם במצב שינה: בהגדרות של האייפון, תחת מצבי ריכוז ואז שינה, תוסיף את \"קום\" לאפליקציות המותרות, ותגביר את עוצמת הצלצול. הצלצולים של מערכת השעון עוקפים את מצב השקט ואת מצבי הריכוז בכל מקרה.")
        }
        .task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            notificationsAsked = status == .authorized || status == .provisional
        }
    }
}

struct PermissionRow: View {
    let title: String
    let icon: String
    let granted: Bool
    let denied: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            if granted {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                    .accessibilityLabel("מאושר")
            } else if denied {
                Button("פתח הגדרות") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .font(.subheadline.weight(.semibold))
            } else {
                Button("אשר", action: action)
                    .font(.subheadline.weight(.semibold))
            }
        }
    }
}

// MARK: - Key scanner

/// Scans a QR code shown on the computer screen, so the key never travels by chat or email.
struct KeyScannerSheet: View {
    let onKey: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    QRScanner { code in
                        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.hasPrefix("sk-") && trimmed.count > 20 {
                            onKey(trimmed)
                        } else {
                            error = "הקוד שנסרק הוא לא מפתח. כוון למסך של המחשב."
                        }
                    }
                    .ignoresSafeArea()
                } else {
                    VStack(spacing: Theme.Space.m) {
                        Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(Theme.textMuted)
                        Text("המצלמה לא זמינה. אפשר להדביק את המפתח במקום לסרוק.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(Theme.textMuted)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Text(error ?? "כוון את המצלמה לקוד שעל המסך של המחשב")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(error == nil ? Theme.text : Theme.warning)
                    .padding(Theme.Space.m)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, Theme.Space.xxl)
            }
            .background(Theme.bg)
            .navigationTitle("סריקת מפתח")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("ביטול") { dismiss() } }
            }
        }
    }
}

struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced,
                                           recognizesMultipleItems: false,
                                           isHighFrameRateTrackingEnabled: false,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        if !vc.isScanning { try? vc.startScanning() }
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let value = barcode.payloadStringValue {
                    if value.hasPrefix("sk-") { done = true }
                    onCode(value)
                    return
                }
            }
        }
    }
}
