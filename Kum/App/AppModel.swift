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
    private var callKind: SessionKind = .wake
    private var nextRingNotBefore = Date.distantPast
    private var lastAlarmStop = Date.distantPast
    @Published private(set) var stepsGranted = MotionSensor.stepsAuthorized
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
        wireCalls()
        observeLock()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        DiagLog.add("app launched v\(version) plan=\(plan?.phase.rawValue ?? "none") wake=\(plan.map { HebrewTime.clock($0.wakeTime) } ?? "-") night=\(settings.nightMode)")
        if let plan, plan.phase != .done, settings.nightMode { startNight() }
        scheduleWakeTimer()
    }

    /// Lock and unlock, to see in the log whether the app stays alive behind the lock screen.
    private func observeLock() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main) { _ in
            DiagLog.add("screen locked")
        }
        nc.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { _ in
            DiagLog.add("screen unlocked")
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            DiagLog.add("app in background")
        }
        nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            DiagLog.add("app terminating")
        }
    }

    // MARK: Wake call (lock screen)

    private func wireCalls() {
        let call = WakeCall.shared
        call.onAnswer = { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.startSession(self.callKind, viaCall: true)
            }
        }
        call.onAudioActivated = { [weak self] in
            MainActor.assumeIsolated { self?.activeSession?.callAudioActivated() }
        }
        call.onEnd = { [weak self] answered, byApp in
            MainActor.assumeIsolated { self?.callEnded(answered: answered, byApp: byApp) }
        }
        call.onRefused = { [weak self] in
            MainActor.assumeIsolated { self?.callRefused() }
        }
    }

    /// Rings the lock-screen call (app in the background), at most once every 12 seconds.
    private func ringCall(_ kind: SessionKind) {
        guard !WakeCall.shared.isRinging, !WakeCall.shared.isActive else { return }
        let wait = nextRingNotBefore.timeIntervalSinceNow
        if wait > 0 {
            Task {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                evaluate(reason: "ring again")
            }
            return
        }
        callKind = kind
        let name = settings.displayName
        WakeCall.shared.ring(callerName: kind == .check ? "קום · בדיקת פתע, \(name)" : "קום · \(name), הגיע הזמן לקום",
                             ringtone: settings.sound.fileName)
    }

    /// iOS refused the call: ring the system alarm right away instead.
    private func callRefused() {
        DiagLog.add("ERROR call refused, system alarm now")
        let title = wakeTitle
        Task { _ = try? await scheduler.schedule(at: [Date().addingTimeInterval(3)], title: title, sound: settings.sound.fileName) }
    }

    private func callEnded(answered: Bool, byApp: Bool) {
        guard !byApp else { return }
        nextRingNotBefore = Date().addingTimeInterval(12)
        if answered, let session = activeSession, !session.verified {
            // He hung up before he proved anything: the call comes back.
            DiagLog.add("hung up before passing: calling again")
            stopBackupKeeper()
            activeSession?.end()
            activeSession = nil
        }
        Task {
            try? await Task.sleep(nanoseconds: 12_500_000_000)
            evaluate(reason: answered ? "hung up" : "missed call")
        }
    }

    /// The system alarm's stop button: the app is about to open, so start directly, not by call.
    func alarmStopped() {
        lastAlarmStop = Date()
        evaluate(reason: "alarm stopped")
    }

    func requestStepsAccess() {
        MotionSensor.requestStepsAccess { [weak self] ok in
            MainActor.assumeIsolated { self?.stepsGranted = ok }
        }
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
            demo.lastReport = WakeReport(startedAt: Date().addingTimeInterval(-552), passedAt: Date().addingTimeInterval(-300),
                                         answers: 5, clearAnswers: 3, nudges: 2, steps: 23, averageLatency: 1.6)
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
                                  analysis: VoiceAnalysis(latency: 1.4, duration: 2.1, level: 0.04),
                                  verified: false, notice: nil, level: 0.35,
                                  progress: WakeProgress(clearAnswers: 1, required: 3, thinkingOK: true, standingOK: false,
                                                         steps: 0, stillFor: 42, moved: false, lastLatency: 1.4))
            case "wake-offline":
                session.applyDemo(status: .offline,
                                  aiLine: "ישראל, קום! השעה 07:02.",
                                  userLine: "",
                                  answers: 0, analysis: nil, verified: false,
                                  notice: "אין חיבור לבינה המלאכותית. אני ממשיך בקול של הטלפון.", level: 0.2)
            default:
                session.applyDemo(status: .verified, aiLine: "", userLine: "", answers: 3,
                                  analysis: nil, verified: true, notice: nil, level: 0.1,
                                  progress: WakeProgress(clearAnswers: 3, required: 3, thinkingOK: true, standingOK: true,
                                                         steps: 23, stillFor: 1, moved: true, lastLatency: 0.9),
                                  report: WakeReport(startedAt: Date().addingTimeInterval(-252), passedAt: Date(),
                                                     answers: 5, clearAnswers: 3, nudges: 2, steps: 23, averageLatency: 1.6))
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

    /// Short sleep is a heavy sleeper's main enemy: a reminder 8 h 15 min before the wake time.
    private func scheduleBedtimeReminder(wake: Date) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["kum.bedtime"])
        let fire = wake.addingTimeInterval(-(8 * 3600 + 15 * 60))
        guard fire > Date().addingTimeInterval(60) else { return }
        let content = UNMutableNotificationContent()
        content.title = "הגיע הזמן לישון, \(settings.displayName)"
        content.body = "כדי לקום ב-\(HebrewTime.clock(wake)) רענן, צריך להירדם עכשיו. השאר את קום פתוח ברקע והטלפון בטעינה."
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
        center.add(UNNotificationRequest(identifier: "kum.bedtime", content: content,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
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
        // The talking alarms: made now, played by the system on the lock screen tomorrow.
        var voiceFiles: [String] = []
        if let key = Keychain.readKey() {
            voiceFiles = await VoiceAlarmMaker.make(apiKey: key, voice: settings.voice, name: settings.displayName,
                                                    wake: wakeTime, planText: planText, leaveTime: leaveTime,
                                                    musicFile: settings.sound.fileName)
        }
        do {
            // The new chain first: if it fails, the old one still stands.
            let ids = try await scheduler.schedule(at: times, title: wakeTitle, sound: settings.sound.fileName,
                                                   voiceFiles: voiceFiles)
            if let old = plan { scheduler.cancel(old.chainIDs + old.checkIDs) }
            var p = WakePlan(wakeTime: wakeTime, planText: planText, leaveTime: leaveTime, intensity: intensity)
            p.chainIDs = ids
            p.armedAt = Date()
            p.voiceFiles = voiceFiles
            setPlan(p)
            if settings.nightMode { startNight() }
            scheduleWakeTimer()
            scheduleBedtimeReminder(wake: wakeTime)
            show(voiceFiles.isEmpty
                 ? "ההשכמה נקבעה ל-\(HebrewTime.clock(wakeTime)). לילה טוב, \(settings.displayName)!"
                 : "ההשכמה נקבעה ל-\(HebrewTime.clock(wakeTime)), עם צלצולים מדברים. לילה טוב, \(settings.displayName)!", .success)
            return true
        } catch {
            DiagLog.add("ERROR arm failed: \(error.localizedDescription)")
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
        let due: SessionKind?
        switch p.phase {
        case .armed: due = now >= p.wakeTime.addingTimeInterval(-5) ? .wake : nil
        case .verified: due = (p.checkDueAt.map { now >= $0 } ?? false) ? .check : nil
        case .done: due = nil
        }
        guard let kind = due else { return }
        if isActive {
            WakeCall.shared.end()
            DiagLog.add("starting \(kind.rawValue) on screen (\(reason))")
            startSession(kind)
        } else if Date().timeIntervalSince(lastAlarmStop) < 6 {
            // The alarm was just stopped and the app is opening: wait for it.
            Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                evaluate(reason: "after alarm stop")
            }
        } else {
            DiagLog.add("ringing \(kind.rawValue) call (\(reason))")
            ringCall(kind)
        }
    }

    func startTest() {
        startSession(.test)
    }

    private func startSession(_ kind: SessionKind, viaCall: Bool = false) {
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
                                  model: settings.model, voice: settings.voice, background: !isActive,
                                  viaCall: viaCall)
        session.onVerified = { [weak self] kind in self?.sessionVerified(kind) }
        activeSession = session
        // On a call the ringtone already did the waking; on screen the alarm sound opens.
        session.start(alarmSound: kind == .test || viaCall ? nil : settings.sound)
        if kind != .test { startBackupKeeper() }
    }

    private func sessionVerified(_ kind: SessionKind) {
        stopBackupKeeper()
        if kind == .wake, var p = plan, let report = activeSession?.report {
            p.lastReport = report
            setPlan(p)
        }
        if WakeCall.shared.isActive {
            // Let the good-morning line and some of the music play, then hang up.
            Task {
                try? await Task.sleep(nanoseconds: 16_000_000_000)
                WakeCall.shared.end()
            }
        }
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
                    let ids = (try? await scheduler.schedule(at: times, title: title, sound: settings.sound.fileName)) ?? []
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
        if WakeCall.shared.isActive { WakeCall.shared.end() }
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
        DiagLog.add("wake timer set for \(HebrewTime.clock(target))")
        let timer = Timer(fire: target.addingTimeInterval(-8), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.wakeTimerFired(target: target) }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        wakeTimer = timer
    }

    private func wakeTimerFired(target: Date) {
        DiagLog.add("wake timer fired")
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
        // Already past the first alarm: the more urgent talking messages.
        let voices = isCheck ? [] : Array((p.voiceFiles ?? []).dropFirst())
        let ids = (try? await scheduler.schedule(at: times, title: title, sound: settings.sound.fileName,
                                                 voiceFiles: voices)) ?? []
        guard !ids.isEmpty else {
            DiagLog.add("ERROR could not move the backup alarms; keeping the old ones")
            return
        }
        guard var current = plan, current.phase == p.phase else {
            scheduler.cancel(ids)
            return
        }
        scheduler.cancel(isCheck ? current.checkIDs : current.chainIDs)
        if isCheck { current.checkIDs = ids } else { current.chainIDs = ids }
        setPlan(current)
        DiagLog.add("backup alarms moved ahead: \(ids.count)")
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

    private var nightTicks = 0

    private func startNight() {
        guard !isQA else { return }
        night.start()
        nightTimer?.invalidate()
        nightTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.nightTicks += 1
                if self.nightTicks % 6 == 0 {
                    // A sign of life every minute: proves the app is awake behind the lock screen.
                    DiagLog.add("alive (night) locked=\(!UIApplication.shared.isProtectedDataAvailable) audio=\(self.night.isRunning)")
                }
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
        DiagLog.add("scene \(phase == .active ? "active" : phase == .inactive ? "inactive" : "background")")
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
