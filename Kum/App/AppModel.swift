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
    /// Screenshot mode (launch argument -qaScreen): demo data, no alarms, no audio.
    let isQA: Bool
    @Published var qaSheet: String?

    let scheduler = AlarmScheduler()
    private let night = NightKeeper()
    private var nightTimer: Timer?
    private var wakeTimer: Timer?
    private var backupTimer: Timer?
    private var isPushing = false
    private var isActive = true

    private init() {
        let args = ProcessInfo.processInfo.arguments
        let qaIndex = args.firstIndex(of: "-qaScreen")
        isQA = qaIndex != nil
        settings = AppSettings.load()
        plan = WakePlan.load()
        let key = Keychain.readKey()
        hasKey = key != nil
        maskedKey = KeyMask.mask(key ?? "")
        expiry = Provisioning.appExpiration
        refreshPermissions()
        dropStalePlan()
        if let qaIndex, qaIndex + 1 < args.count {
            applyQA(args[qaIndex + 1])
            return
        }
        if let plan, plan.phase != .done, settings.nightMode { startNight() }
        scheduleWakeTimer()
    }

    // MARK: Screenshot mode

    private func applyQA(_ screen: String) {
        settings.name = "ישראל"
        settings.onboarded = screen != "onboarding"
        hasKey = screen != "onboarding"
        maskedKey = hasKey ? "sk-…X6sA" : ""
        alarmAccess = .authorized
        micGranted = screen != "onboarding"
        expiry = nil
        let wake = ChainPlanner.nextOccurrence(hour: 7, minute: 0, after: Date())
        var demo = WakePlan(wakeTime: wake,
                            planText: "פגישה עם רואה החשבון ב-9:30, לאסוף את הילדים ב-13:00, להתקשר לבנק",
                            leaveTime: wake.addingTimeInterval(75 * 60),
                            intensity: .nudnik)
        demo.armedAt = Date().addingTimeInterval(-wake.timeIntervalSinceNow / 2)
        switch screen {
        case "home-armed", "settings":
            plan = demo
        case "home-morning":
            demo.phase = .verified
            demo.verifiedAt = Date().addingTimeInterval(-300)
            plan = demo
        case "wake", "wake-offline", "goodmorning":
            plan = demo
            let ctx = Prompts.Context(kind: .wake, name: "ישראל", planText: demo.planText, wakeTime: Date(),
                                      leaveTime: demo.leaveTime, intensity: .nudnik, now: Date())
            let session = WakeSession(kind: .wake, context: ctx, apiKey: nil, model: settings.model,
                                      voice: settings.voice, background: false)
            switch screen {
            case "wake":
                session.applyDemo(status: .listening,
                                  aiLine: "ישראל, השעה 07:02. יש לך פגישה ב-9:30. רגליים על הרצפה, עכשיו!",
                                  userLine: "כן כן, אני קם",
                                  answers: 1,
                                  analysis: VoiceAnalysis(latency: 1.4, duration: 0.5, level: 0.04),
                                  verified: false, notice: nil, level: 0.35)
            case "wake-offline":
                session.applyDemo(status: .offline,
                                  aiLine: "ישראל, קום! השעה 07:02.",
                                  userLine: "",
                                  answers: 0, analysis: nil, verified: false,
                                  notice: "אין חיבור לבינה המלאכותית. אני ממשיך בקול של הטלפון.", level: 0.2)
            default:
                session.applyDemo(status: .verified, aiLine: "", userLine: "", answers: 3,
                                  analysis: nil, verified: true, notice: nil, level: 0.1)
            }
            activeSession = session
        default:
            plan = nil
        }
        if screen == "setup" { qaSheet = "setup" }
        if screen == "settings" { qaSheet = "settings" }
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
        let times = ChainPlanner.times(start: wakeTime, everyMinutes: settings.repeatMinutes, forMinutes: settings.chainMinutes)
        do {
            // The new chain first: if it fails, the old one still stands.
            let ids = try await scheduler.schedule(at: times, title: wakeTitle, sound: nil)
            if let old = plan { scheduler.cancel(old.chainIDs + old.checkIDs) }
            var p = WakePlan(wakeTime: wakeTime, planText: planText, leaveTime: leaveTime, intensity: intensity)
            p.chainIDs = ids
            p.armedAt = Date()
            setPlan(p)
            if settings.nightMode { startNight() }
            scheduleWakeTimer()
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
        wakeTimer?.invalidate()
        wakeTimer = nil
        show("ההשכמה בוטלה", .info)
    }

    // MARK: Conversation

    /// Starts the right conversation if it is time: the wake-up, or the surprise check.
    func evaluate(reason: String) {
        if let finished = activeSession, finished.verified, finished.kind != .test {
            closeSession()      // closeSession evaluates again
            return
        }
        guard activeSession == nil, let p = plan else { return }
        let now = Date()
        switch p.phase {
        case .armed:
            if now >= p.wakeTime.addingTimeInterval(-5) {
                kumLog.notice("starting wake (\(reason, privacy: .public))")
                startSession(.wake)
            }
        case .verified:
            if let due = p.checkDueAt, now >= due {
                kumLog.notice("starting check (\(reason, privacy: .public))")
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
        session.start(alarmSound: kind == .test ? nil : settings.sound)
        if kind != .test { startBackupKeeper() }
    }

    private func sessionVerified(_ kind: SessionKind) {
        stopBackupKeeper()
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
                    let ids = (try? await scheduler.schedule(at: times, title: title, sound: nil)) ?? []
                    if var current = plan, current.phase == .verified {
                        current.checkIDs = ids
                        setPlan(current)
                        scheduleWakeTimer()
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
        stopBackupKeeper()
        activeSession?.end()
        activeSession = nil
        scheduleWakeTimer()
        defer { evaluate(reason: "closed") }
        if let p = plan, p.phase == .verified, settings.nightMode {
            // Stay alive so the surprise check can start talking by itself.
            startNight()
        }
    }

    // MARK: Exact wake time

    private var wakeTitle: String { "\(settings.displayName), קום! הגיע הזמן" }

    /// When the app is alive at the wake time, it starts talking itself, exactly on time.
    /// Eight seconds before, it moves the system alarms two minutes ahead, so their
    /// screen does not cover the voice. They stay as the safety net.
    private func scheduleWakeTimer() {
        wakeTimer?.invalidate()
        wakeTimer = nil
        guard !isQA else { return }
        guard let p = plan else { return }
        let target: Date?
        switch p.phase {
        case .armed: target = p.wakeTime
        case .verified: target = p.checkDueAt
        case .done: target = nil
        }
        guard let target, target.addingTimeInterval(-8) > Date() else { return }
        let timer = Timer(fire: target.addingTimeInterval(-8), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wakeTimerFired(target: target) }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    private func wakeTimerFired(target: Date) {
        kumLog.notice("wake timer fired")
        Task {
            await pushBackupAhead()
            let wait = max(0, target.timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            evaluate(reason: "wake timer")
        }
    }

    /// Re-plans the system alarms to start two minutes from now. While a conversation runs
    /// this repeats every 90 seconds, so they never ring over it; if the app dies or he
    /// silences it, the next one rings within two minutes.
    private func pushBackupAhead() async {
        guard !isPushing, let p = plan, p.phase != .done else { return }
        isPushing = true
        defer { isPushing = false }
        let isCheck = p.phase == .verified
        let start = Date().addingTimeInterval(120)
        let plannedEnd = isCheck
            ? (p.checkDueAt ?? Date()).addingTimeInterval(20 * 60)
            : p.wakeTime.addingTimeInterval(TimeInterval(settings.chainMinutes * 60))
        let end = max(plannedEnd, start.addingTimeInterval(20 * 60))
        let times = ChainPlanner.times(start: start, everyMinutes: settings.repeatMinutes,
                                       forMinutes: Int(end.timeIntervalSince(start) / 60))
        let title = isCheck ? "\(settings.displayName), בדיקת פתע! אתה ער?" : wakeTitle
        // New alarms first, then cancel the old ones: there is never a moment without a safety net.
        let ids = (try? await scheduler.schedule(at: times, title: title, sound: nil)) ?? []
        guard !ids.isEmpty else {
            kumLog.error("could not move the backup alarms; keeping the old ones")
            return
        }
        guard var current = plan, current.phase == p.phase else {
            scheduler.cancel(ids)
            return
        }
        scheduler.cancel(isCheck ? current.checkIDs : current.chainIDs)
        if isCheck { current.checkIDs = ids } else { current.chainIDs = ids }
        setPlan(current)
        kumLog.notice("backup alarms moved ahead: \(ids.count)")
    }

    private func startBackupKeeper() {
        backupTimer?.invalidate()
        Task { await pushBackupAhead() }
        backupTimer = Timer.scheduledTimer(withTimeInterval: 90, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let session = self.activeSession, session.kind != .test else { return }
                // He has not been heard for 3 minutes, or the audio died: let the system alarms ring.
                guard session.keepsAlarmsAway else { return }
                Task { await self.pushBackupAhead() }
            }
        }
    }

    private func stopBackupKeeper() {
        backupTimer?.invalidate()
        backupTimer = nil
    }

    // MARK: Night

    private func startNight() {
        guard !isQA else { return }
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
        guard phase == .active, !isQA else { return }
        refreshPermissions()
        expiry = Provisioning.appExpiration
        dropStalePlan()
        activeSession?.appBecameActive()
        scheduleWakeTimer()
        evaluate(reason: "foreground")
    }

    // MARK: Toast

    func show(_ text: String, _ tone: Toast.Tone) {
        toast = Toast(text: text, tone: tone)
    }
}
