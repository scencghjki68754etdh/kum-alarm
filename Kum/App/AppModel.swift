import AVFoundation
import SwiftUI
import UserNotifications

struct Toast: Identifiable, Equatable {
    enum Tone { case success, info, error }
    let id = UUID()
    let text: String
    let tone: Tone
}

/// The app's state: settings, tonight's plan, the alarms, and the running conversation.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var settings: AppSettings {
        didSet { if settings != oldValue { settings.save() } }
    }
    @Published private(set) var plan: WakePlan?
    @Published var activeSession: WakeSession?
    @Published private(set) var hasKey: Bool
    @Published private(set) var maskedKey: String
    @Published private(set) var alarmAccess: AlarmScheduler.Access = .notDetermined
    @Published private(set) var micGranted = false
    @Published private(set) var expiry: Date?
    @Published var toast: Toast?

    let scheduler = AlarmScheduler()
    private let night = NightKeeper()
    private var nightTimer: Timer?
    private var isActive = true

    private init() {
        settings = AppSettings.load()
        plan = WakePlan.load()
        let key = Keychain.readKey()
        hasKey = key != nil
        maskedKey = KeyMask.mask(key ?? "")
        expiry = Provisioning.appExpiration
        refreshPermissions()
        dropStalePlan()
        if let plan, plan.phase != .done, settings.nightMode { startNight() }
    }

    // MARK: Derived

    var expiresSoon: Bool {
        guard let expiry else { return false }
        return expiry.timeIntervalSinceNow < 2 * 86_400
    }

    func expiresBefore(_ date: Date) -> Bool {
        guard let expiry else { return false }
        return expiry < date.addingTimeInterval(3600)
    }

    // MARK: Permissions

    func refreshPermissions() {
        alarmAccess = scheduler.access
        micGranted = AudioIO.micPermissionGranted
    }

    func requestAlarmAccess() async {
        _ = await scheduler.requestAccess()
        refreshPermissions()
    }

    func requestMic() async {
        let granted = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            AVAudioApplication.requestRecordPermission { cont.resume(returning: $0) }
        }
        micGranted = granted
    }

    func requestNotifications() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        scheduleExpiryReminder()
    }

    /// A reminder the day before the 7-day signing runs out.
    private func scheduleExpiryReminder() {
        guard let expiry else { return }
        let fire = expiry.addingTimeInterval(-86_400)
        guard fire > Date() else { return }
        let content = UNMutableNotificationContent()
        content.title = "קום יפסיק לעבוד מחר"
        content.body = "תוקף ההתקנה נגמר ב-\(HebrewTime.clock(expiry)). כדי שהשעון ימשיך להעיר אותך, התקן את האפליקציה מחדש מהמחשב."
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: "kum.expiry", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Key

    func saveKey(_ key: String) {
        let ok = Keychain.saveKey(key)
        let stored = Keychain.readKey()
        hasKey = stored != nil
        maskedKey = KeyMask.mask(stored ?? "")
        show(ok ? "המפתח נשמר" : "לא הצלחתי לשמור את המפתח", ok ? .success : .error)
    }

    func deleteKey() {
        Keychain.deleteKey()
        hasKey = false
        maskedKey = ""
        show("המפתח נמחק מהטלפון", .info)
    }

    /// Asks the API whether the key works and the chosen model is available.
    func testKey() async -> String {
        guard let key = Keychain.readKey() else { return "לא שמור מפתח" }
        guard let url = URL(string: "https://api.openai.com/v1/models/\(settings.model)") else { return "שגיאה פנימית" }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch code {
            case 200: return "המפתח תקין והמודל זמין ✓"
            case 401: return "המפתח לא תקין"
            case 403: return "למפתח אין הרשאה למודל הזה"
            case 404: return "המפתח תקין, אבל המודל לא זמין בחשבון שלך"
            case 429: return "החשבון חסום זמנית או שנגמרה היתרה"
            default: return "תשובה לא צפויה מהשרת (קוד \(code))"
            }
        } catch {
            return "אין חיבור לאינטרנט"
        }
    }

    // MARK: Plan

    private func setPlan(_ newValue: WakePlan?) {
        plan = newValue
        WakePlan.save(newValue)
    }

    private func dropStalePlan() {
        guard let p = plan else { return }
        let now = Date()
        var stale = false
        switch p.phase {
        case .armed: stale = now.timeIntervalSince(p.wakeTime) > ChainPlanner.staleAfter
        case .verified: stale = now.timeIntervalSince(p.checkDueAt ?? p.wakeTime) > ChainPlanner.staleAfter
        case .done: stale = now.timeIntervalSince(p.verifiedAt ?? p.wakeTime) > ChainPlanner.staleAfter
        }
        if stale {
            scheduler.cancel(p.chainIDs + p.checkIDs)
            setPlan(nil)
        }
    }

    /// Sets tomorrow's wake-up: the alarm chain in the system, and the plan for the conversation.
    func arm(wakeTime: Date, planText: String, leaveTime: Date?, intensity: Intensity) async -> Bool {
        guard await scheduler.requestAccess() else {
            refreshPermissions()
            show("אין הרשאה לשעונים מעוררים. אפשר לאשר בהגדרות של האייפון.", .error)
            return false
        }
        refreshPermissions()
        if let old = plan { scheduler.cancel(old.chainIDs + old.checkIDs) }
        let times = ChainPlanner.times(start: wakeTime, everyMinutes: settings.repeatMinutes, forMinutes: settings.chainMinutes)
        do {
            let ids = try await scheduler.schedule(at: times, title: "\(settings.displayName), קום! הגיע הזמן")
            var p = WakePlan(wakeTime: wakeTime, planText: planText, leaveTime: leaveTime, intensity: intensity)
            p.chainIDs = ids
            setPlan(p)
            if settings.nightMode { startNight() }
            show("ההשכמה נקבעה ל-\(HebrewTime.clock(wakeTime)). לילה טוב, \(settings.displayName)!", .success)
            return true
        } catch {
            kumLog.error("arm failed: \(error.localizedDescription, privacy: .public)")
            show("לא הצלחתי לקבוע את השעון. נסה שוב.", .error)
            return false
        }
    }

    func disarm() {
        if let p = plan { scheduler.cancel(p.chainIDs + p.checkIDs) }
        setPlan(nil)
        stopNight()
        show("ההשכמה בוטלה", .info)
    }

    // MARK: Conversation

    /// Starts the right conversation if it is time: the wake-up, or the surprise check.
    func evaluate(reason: String) {
        guard activeSession == nil, let p = plan else { return }
        let now = Date()
        switch p.phase {
        case .armed:
            if now >= p.wakeTime.addingTimeInterval(-5) {
                kumLog.info("starting wake (\(reason, privacy: .public))")
                startSession(.wake)
            }
        case .verified:
            if let due = p.checkDueAt, now >= due {
                kumLog.info("starting check (\(reason, privacy: .public))")
                startSession(.check)
            }
        case .done:
            break
        }
    }

    func startTest() {
        startSession(.test)
    }

    private func startSession(_ kind: SessionKind) {
        guard activeSession == nil else { return }
        stopNight()
        let p = plan
        let context = Prompts.Context(kind: kind,
                                      name: settings.displayName,
                                      planText: p?.planText ?? "",
                                      wakeTime: kind == .test ? nil : p?.wakeTime,
                                      leaveTime: kind == .test ? nil : p?.leaveTime,
                                      intensity: p?.intensity ?? settings.intensity,
                                      now: Date())
        let session = WakeSession(kind: kind, context: context, apiKey: Keychain.readKey(),
                                  model: settings.model, voice: settings.voice, background: !isActive)
        session.onVerified = { [weak self] kind in self?.sessionVerified(kind) }
        activeSession = session
        session.start()
    }

    private func sessionVerified(_ kind: SessionKind) {
        switch kind {
        case .wake:
            guard var p = plan else { return }
            scheduler.cancel(p.chainIDs)
            p.chainIDs = []
            p.verifiedAt = Date()
            if settings.surpriseCheck {
                let due = Date().addingTimeInterval(ChainPlanner.checkDelay(unit: Double.random(in: 0...1)))
                p.checkDueAt = due
                p.phase = .verified
                setPlan(p)
                let times = ChainPlanner.times(start: due, everyMinutes: settings.repeatMinutes, forMinutes: 20)
                let title = "\(settings.displayName), בדיקת פתע! אתה ער?"
                Task {
                    let ids = (try? await scheduler.schedule(at: times, title: title)) ?? []
                    if var current = plan, current.phase == .verified {
                        current.checkIDs = ids
                        setPlan(current)
                    } else {
                        scheduler.cancel(ids)
                    }
                }
            } else {
                p.phase = .done
                setPlan(p)
            }
        case .check:
            guard var p = plan else { return }
            scheduler.cancel(p.checkIDs)
            p.checkIDs = []
            p.phase = .done
            setPlan(p)
        case .test:
            break
        }
    }

    /// The "close" button after a passed conversation.
    func closeSession() {
        activeSession?.end()
        activeSession = nil
        if let p = plan, p.phase == .verified, settings.nightMode {
            // Stay alive so the surprise check can start talking by itself.
            startNight()
        }
    }

    // MARK: Night

    private func startNight() {
        night.start()
        nightTimer?.invalidate()
        nightTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.night.resumeIfNeeded()
                self.evaluate(reason: "night tick")
            }
        }
    }

    private func stopNight() {
        nightTimer?.invalidate()
        nightTimer = nil
        night.stop()
    }

    // MARK: Scene

    func scenePhaseChanged(_ phase: ScenePhase) {
        isActive = phase == .active
        guard phase == .active else { return }
        refreshPermissions()
        expiry = Provisioning.appExpiration
        dropStalePlan()
        activeSession?.appBecameActive()
        evaluate(reason: "foreground")
    }

    // MARK: Toast

    func show(_ text: String, _ tone: Toast.Tone) {
        toast = Toast(text: text, tone: tone)
    }
}
