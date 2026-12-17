import AVFoundation
import SwiftUI

/// One wake-up conversation: voice in and out, nudges when he goes quiet,
/// the app's own floor under "he is awake", reconnects, and an offline fallback.
@MainActor
final class WakeSession: ObservableObject, Identifiable {
    enum Status: Equatable { case connecting, speaking, listening, reconnecting, offline, verified }

    let id = UUID()
    let kind: SessionKind
    let startedAt = Date()

    @Published private(set) var status: Status = .connecting
    @Published private(set) var aiLine = ""
    @Published private(set) var userLine = ""
    @Published private(set) var level: Float = 0
    /// Clear answers (the ones that count).
    @Published private(set) var answers = 0
    @Published private(set) var lastAnalysis: VoiceAnalysis?
    @Published private(set) var motionNow: MotionSensor.Snapshot?
    @Published private(set) var progress = WakeProgress()
    @Published private(set) var report: WakeReport?
    let viaCall: Bool
    @Published private(set) var micActive = false
    @Published private(set) var verified = false
    @Published private(set) var notice: String?
    @Published private(set) var math: MathChallenge
    @Published private(set) var mathSolved = 0
    @Published var mathInput = ""

    var onVerified: ((SessionKind) -> Void)?

    var isOffline: Bool { status == .offline }
    var requiredAnswers: Int { WakeGuard.requirement(for: kind).answers }
    static let mathNeeded = 3

    private var context: Prompts.Context
    private let apiKey: String?
    private let model: String
    private let voice: String
    private var background: Bool

    private let audio = AudioIO()
    private var client: RealtimeClient?
    private var tick: Timer?
    private var observers: [NSObjectProtocol] = []
    private let synth = AVSpeechSynthesizer()
    private var rng = SystemRandomNumberGenerator()

    private var sessionReady = false
    private var connectStartedAt = Date()
    private var lastActivity = Date()
    private var responseActive = false
    private var responseStartedAt = Date()
    private var userSpeaking = false
    private var speechStartMs: Int?
    private var transcriptBuffer = ""
    private var configLevel = 0
    private var configConfirmed = false
    private var nudgeCount = 0
    private var reconnects = 0
    private var interruptedAt: Date?
    private(set) var verifiedAt: Date?
    private var ended = false
    private var shutDown = false
    private var offlineIndex = 0
    private var alarmSound: AlarmSound?
    private var voiceQuietSince: Date?
    private var speechStartedAt: Date?
    private var answerLatency: Double?
    private var levelSum: Float = 0
    private var liveUserText = ""
    private var pendingResponse = false
    private var micMutedUntil = Date.distantPast
    private var audioReady = false
    private var totalAnswers = 0
    private var latencies: [Double] = []
    private var responseHadAudio = false
    private var toolFollowUp = false
    private let motionSensor = MotionSensor()
    private var sessionCreatedAt = Date()
    private var kickedOffHere = false
    private var aiItemID: String?
    private var aiFullText = ""
    private var captionTimer: Timer?
    private var hasOpened = false
    private var lastHeardAt = Date()
    private var engineDownSince: Date?
    private var levelCount = 0
    private var introUntil = Date.distantPast
    private var micOpen = false
    private var effectPlaying = false
    private var lastOfflineLine = Date.distantPast

    init(kind: SessionKind, context: Prompts.Context, apiKey: String?, model: String, voice: String, background: Bool,
         viaCall: Bool = false) {
        self.kind = kind
        self.viaCall = viaCall
        self.context = context
        self.apiKey = apiKey
        self.model = model
        self.voice = voice
        self.background = background
        var g = SystemRandomNumberGenerator()
        self.math = MathChallenge.random(using: &g)
    }

    // MARK: Lifecycle

    func start(alarmSound: AlarmSound? = nil) {
        self.alarmSound = alarmSound
        kumLog.notice("session start kind=\(self.kind.rawValue, privacy: .public) background=\(self.background)")
        observeAudioSession()
        motionSensor.start()
        if viaCall {
            // CallKit turns the audio on a moment after he answers (callAudioActivated).
            installAudioCallbacks()
        } else {
            startAudio()
        }
        if let sound = alarmSound {
            // The alarm sound first, loud; the voice comes in over it after a few seconds.
            let length = audio.playEffect(sound.fileName)
            effectPlaying = length > 0
            introUntil = Date().addingTimeInterval(min(length, 5))
            AudioIO.vibrate()
        }
        if let key = apiKey, !key.isEmpty {
            connect()
        } else {
            goOffline("אין מפתח לבינה המלאכותית, אז אני מדבר בקול של הטלפון. אפשר להוסיף מפתח בהגדרות.")
        }
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
        captionTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCaption() }
        }
    }

    /// Shows the voice's words in step with what has actually been heard.
    private func updateCaption() {
        guard !shutDown, let item = aiItemID, !aiFullText.isEmpty, audio.isSpeaking else { return }
        let words = aiFullText.split(separator: " ", omittingEmptySubsequences: false)
        let shown = Int((Double(words.count) * audio.progress(of: item)).rounded(.up))
        let text = words.prefix(max(1, shown)).joined(separator: " ")
        if text != aiLine { aiLine = text }
    }

    /// The app came to the foreground: if the session started in the background without the mic, add it now.
    func appBecameActive() {
        guard !shutDown else { return }
        background = false
        // Also after he just allowed the mic from this screen.
        if AudioIO.micPermissionGranted && !audio.micRunning && !isOffline {
            startAudio()
        }
        audio.resumeIfNeeded()
    }

    /// The call's audio is on: start the engine without activating the session ourselves.
    func callAudioActivated() {
        guard viaCall, !shutDown, !audioReady else { return }
        kumLog.notice("call audio active")
        startAudio(activate: false)
    }

    /// The on-screen reaction test finished.
    func recordReaction(_ ms: [Int]) {
        guard !verified, !shutDown || QAMode.active else { return }
        let passed = ReactionRule.passed(ms)
        progress.reactionMs = ReactionRule.median(ms)
        if passed { progress.reactionOK = true }
        kumLog.notice("reaction median=\(self.progress.reactionMs ?? -1) passed=\(passed)")
        let text = "[מערכת: בדיקת תגובה על המסך: חציון \(progress.reactionMs ?? 0) מילישניות, " +
            (passed ? "עבר. שלב החשיבה הושלם." : "נכשל, הוא עדיין איטי. תגיד לו ותמשיך.") + "]"
        client?.send(RealtimeMessages.systemNote(text))
        requestResponseWhenFree()
    }

    /// Typing sums is the way out when the voice cannot hear him (offline, or no mic permission).
    var mathAvailable: Bool { isOffline || !AudioIO.micPermissionGranted }

    /// While this is true the app keeps the system alarms away from the voice. It turns false
    /// when he has not been heard for 2 minutes or the audio has been dead for 20 seconds,
    /// so the system alarms ring again.
    var keepsAlarmsAway: Bool {
        guard !shutDown, !verified else { return false }
        if let down = engineDownSince, Date().timeIntervalSince(down) > 20 { return false }
        return Date().timeIntervalSince(lastHeardAt) < 120
    }

    func end() {
        guard !ended else { return }
        ended = true
        tick?.invalidate()
        tick = nil
        captionTimer?.invalidate()
        captionTimer = nil
        for o in observers { NotificationCenter.default.removeObserver(o) }
        observers.removeAll()
        shutdown()
    }

    private func shutdown() {
        guard !shutDown else { return }
        shutDown = true
        client?.disconnect()
        client = nil
        audio.stop()
        motionSensor.stop()
        synth.stopSpeaking(at: .immediate)
        if !viaCall {
            // On a call CallKit owns the audio session.
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        level = 0
    }

    // MARK: Audio

    private func startAudio(activate: Bool = true) {
        installAudioCallbacks()
        let wantMic = AudioIO.micPermissionGranted
        do {
            try AudioIO.configureSession(background: viaCall ? false : background, wantMic: wantMic, activate: activate)
            try audio.start(withMic: wantMic)
        } catch {
            kumLog.error("audio with mic failed: \(error.localizedDescription, privacy: .public)")
            do {
                try AudioIO.configureSession(background: background, wantMic: false)
                try audio.start(withMic: false)
            } catch {
                kumLog.error("audio speak-only failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        micActive = audio.micRunning
        audioReady = audio.engineRunning
        if viaCall { WakeCall.useSpeaker() }
    }

    private func installAudioCallbacks() {
        audio.onMicChunk = { @Sendable [weak self] data in
            guard let self else { return }
            Task { @MainActor in self.sendMic(data) }
        }
        audio.onInputLevel = { @Sendable [weak self] value in
            guard let self else { return }
            Task { @MainActor in self.micLevel(value) }
        }
        audio.onPlaybackIdle = { @Sendable [weak self] in
            guard let self else { return }
            Task { @MainActor in
                self.voiceQuietSince = Date()
                self.lastActivity = Date()
                // A short tail, so the room's echo of the last word is not taken for him.
                self.micMutedUntil = Date().addingTimeInterval(0.35)
                if !self.aiFullText.isEmpty { self.aiLine = self.aiFullText }
            }
        }
        audio.onOutputLevel = { @Sendable [weak self] value in
            guard let self else { return }
            Task { @MainActor in self.setLevel(value) }
        }
    }

    private func setLevel(_ value: Float) {
        level = max(value, level * 0.6)
    }

    private func micLevel(_ value: Float) {
        setLevel(value)
        if userSpeaking {
            levelSum += value
            levelCount += 1
        }
    }

    private func sendMic(_ data: Data) {
        guard sessionReady, micOpen, !shutDown, !verified else { return }
        // Half duplex: while the voice or an alarm sound plays, the phone hears itself, not him.
        guard !audio.isSpeaking, !audio.effectPlaying, Date() >= micMutedUntil else { return }
        client?.send(RealtimeMessages.appendAudio(data))
    }

    private func observeAudioSession() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated { self?.handleInterruption(raw) }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.audio.resumeIfNeeded() }
        })
    }

    private func handleInterruption(_ raw: UInt?) {
        guard let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            interruptedAt = Date()
            audio.interruptPlayback()
            kumLog.notice("audio interrupted")
        case .ended:
            interruptedAt = nil
            audio.resumeIfNeeded()
            if sessionReady && !verified && !isOffline {
                client?.send(RealtimeMessages.systemNote(Prompts.resumeAfterInterruption))
                requestResponseWhenFree()
            }
        @unknown default:
            break
        }
    }

    // MARK: Realtime

    private func connect() {
        guard let key = apiKey else { return }
        let c = RealtimeClient()
        c.onEvent = { [weak self] event in self?.handle(event) }
        c.onClose = { [weak self] reason, http in self?.handleClose(reason: reason, http: http) }
        client = c
        sessionReady = false
        kickedOffHere = false
        connectStartedAt = Date()
        if status != .offline { status = reconnects == 0 ? .connecting : .reconnecting }
        c.connect(apiKey: key, model: model)
    }

    private func sendSessionUpdate() {
        context.now = Date()
        kumLog.notice("session.update level=\(self.configLevel) voice=\(self.voice, privacy: .public)")
        client?.send(RealtimeMessages.sessionUpdate(instructions: Prompts.instructions(context),
                                                    voice: voice,
                                                    level: configLevel,
                                                    hint: Prompts.transcriptionHint(name: context.name, planText: context.planText)))
    }

    /// The server refused a session setting: start a fresh connection with fewer settings,
    /// so the voice and the instructions still apply (the voice cannot change mid-session).
    private func restartWithFewerSettings() {
        configLevel += 1
        kumLog.notice("restart with config level \(self.configLevel)")
        client?.disconnect()
        client = nil
        sessionReady = false
        configConfirmed = false
        hasOpened = false
        pendingResponse = false
        responseActive = false
        audio.interruptPlayback()
        connect()
    }

    private func kickoffIfReady() {
        guard sessionReady, audioReady, !kickedOffHere, !shutDown, !isOffline, Date() >= introUntil else { return }
        guard configConfirmed || Date().timeIntervalSince(sessionCreatedAt) > 4 else { return }
        kickedOffHere = true
        kickoff()
    }

    private func kickoff() {
        let text = hasOpened
            ? "[מערכת: החיבור נותק וחזר. תמשיך להעיר את \(context.name) מאיפה שעצרת, באותו סגנון.]"
            : Prompts.kickoff(kind: kind, name: context.name, now: Date())
        hasOpened = true
        client?.send(RealtimeMessages.systemNote(text))
        pendingResponse = false
        requestResponse()
        micOpen = true
    }

    private func requestResponse() {
        client?.send(RealtimeMessages.responseCreate)
        responseActive = true
        responseStartedAt = Date()
        lastActivity = Date()
    }

    /// The server refuses a new response while one is running: wait for it to finish.
    private func requestResponseWhenFree() {
        if responseActive {
            pendingResponse = true
        } else {
            requestResponse()
        }
    }

    private func handle(_ event: RealtimeEvent) {
        guard !shutDown else { return }
        switch event {
        case .audioDelta, .transcriptDelta: break
        default: kumLog.notice("rt \(event.logName, privacy: .public)")
        }
        switch event {
        case .sessionCreated:
            // Settings first, then speak at once: the server handles events in order,
            // so the first words already use the voice and the instructions.
            // Settings first; the voice starts once they took (see kickoffIfReady), so a
            // refused setting restarts the connection before he heard anything.
            sendSessionUpdate()
            sessionReady = true
            sessionCreatedAt = Date()
            reconnectsResetIfStable()
            kickoffIfReady()
        case .sessionUpdated:
            configConfirmed = true
            kickoffIfReady()
        case .audioDelta(let itemID, let data):
            if effectPlaying {
                audio.stopEffect()
                effectPlaying = false
            }
            responseHadAudio = true
            if let itemID, itemID != aiItemID { aiItemID = itemID }
            audio.play(pcm16: data, itemID: itemID)
            if status != .verified { status = .speaking }
            lastActivity = Date()
            reconnects = 0      // the connection works again
        case .transcriptDelta(let delta):
            transcriptBuffer += delta
            aiFullText = transcriptBuffer
        case .transcriptDone(let text):
            if !text.isEmpty { aiFullText = text }
            if !audio.isSpeaking { aiLine = aiFullText }
            transcriptBuffer = ""
        case .userTranscript(let text):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { userLine = clean }
            liveUserText = ""
        case .userTranscriptDelta(let delta):
            // His words appear while he speaks.
            liveUserText += delta
            let clean = liveUserText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { userLine = clean }
        case .speechStarted(_, let startMs):
            userSpeaking = true
            speechStartMs = startMs
            speechStartedAt = Date()
            lastHeardAt = Date()
            levelSum = 0
            levelCount = 0
            liveUserText = ""
            if audio.isSpeaking {
                answerLatency = 0          // he cut in: quick
            } else if let quiet = voiceQuietSince {
                answerLatency = max(0, Date().timeIntervalSince(quiet))
            } else {
                answerLatency = nil
            }
            if status != .verified { status = .listening }
            lastActivity = Date()
        case .speechStopped(let endMs):
            userSpeaking = false
            let duration: Double
            if let s = speechStartMs, let e = endMs, e > s {
                duration = Double(e - s) / 1000
            } else {
                duration = Date().timeIntervalSince(speechStartedAt ?? Date())
            }
            let analysis = VoiceAnalysis(latency: answerLatency, duration: duration,
                                         level: levelCount > 0 ? levelSum / Float(levelCount) : 0)
            lastAnalysis = analysis
            totalAnswers += 1
            if let l = analysis.latency { latencies.append(l) }
            if analysis.clear { answers += 1 }
            progress.clearAnswers = answers
            progress.lastLatency = analysis.latency
            kumLog.notice("answer clear=\(analysis.clear) dur=\(duration) level=\(analysis.level) latency=\(analysis.latency ?? -1)")
            speechStartMs = nil
            lastActivity = Date()
            if !verified && answers >= requiredAnswers + 2
                && Date().timeIntervalSince(startedAt) >= WakeGuard.requirement(for: kind).seconds + 60 {
                // Plenty of clear answers and the model still has not released him: the app does.
                kumLog.notice("app releases after \(self.answers) clear answers")
                client?.send(RealtimeMessages.systemNote("[מערכת: האפליקציה אישרה שהוא ער. תגיד בוקר טוב במשפט אחד, תזכיר את הדבר הכי חשוב היום, ותסיים.]"))
                requestResponseWhenFree()
                markVerified()
            } else if !verified {
                var note = analysis.note(clearCount: answers, required: requiredAnswers)
                let movement = MotionSensor.note(motionSensor.snapshot)
                if !movement.isEmpty { note = String(note.dropLast()) + " " + movement + "]" }
                client?.send(RealtimeMessages.systemNote(note))
                // With the full settings the server waits for us; with the minimal ones it answers by itself.
                if configLevel < 3 { requestResponseWhenFree() }
            }
        case .functionCall(let name, let callID, let arguments):
            if verified {
                // Already released: close the call without another round of talk.
                client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: true, message: "כבר אושר. אל תגיד יותר כלום."))
            } else {
                handleTool(name: name, callID: callID, arguments: arguments)
            }
        case .responseCreated:
            responseActive = true
            responseHadAudio = false
            responseStartedAt = Date()
            transcriptBuffer = ""
            aiFullText = ""
            aiItemID = nil
        case .responseDone:
            responseActive = false
            lastActivity = Date()
            if toolFollowUp {
                // A response that only reported progress said nothing: let him hear the next line.
                toolFollowUp = false
                if !responseHadAudio && !verified { pendingResponse = true }
            }
            if pendingResponse {
                pendingResponse = false
                requestResponse()
            }
        case .error(let message, let code, let param):
            handleServerError(message: message, code: code, param: param)
        }
    }

    private func reconnectsResetIfStable() {
        // A fresh session that came up counts as recovered.
        if status == .reconnecting { status = .speaking }
    }

    private func handleTool(name: String, callID: String, arguments: String) {
        if name == "report_progress" {
            let json = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
            if json["thinking_ok"] as? Bool == true { progress.thinkingOK = true }
            if json["standing_ok"] as? Bool == true { progress.standingOK = true }
            kumLog.notice("progress thinking=\(self.progress.thinkingOK) standing=\(self.progress.standingOK)")
            client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: true, message: "נרשם. תמשיך."))
            toolFollowUp = true
            return
        }
        guard name == "confirm_awake" else {
            client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: false, message: "כלי לא מוכר"))
            requestResponseWhenFree()
            return
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        let result = WakeGuard.evaluate(kind: kind, answers: answers, elapsed: elapsed)
        kumLog.notice("confirm_awake answers=\(self.answers) elapsed=\(Int(elapsed)) accepted=\(result.accepted)")
        client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: result.accepted, message: result.message))
        requestResponseWhenFree()
        if result.accepted { markVerified() }
    }

    private func markVerified() {
        guard !verified else { return }
        let snap = motionSensor.snapshot
        report = WakeReport(startedAt: startedAt, passedAt: Date(), answers: totalAnswers, clearAnswers: answers,
                            nudges: nudgeCount, steps: snap.steps,
                            averageLatency: latencies.isEmpty ? nil : latencies.reduce(0, +) / Double(latencies.count))
        verified = true
        verifiedAt = Date()
        status = .verified
        audio.stopEffect()
        audio.playEffect("kum_success.wav", volume: 0.8)
        // Upbeat melodic music after waking (linked with less grogginess), under the voice.
        if kind != .test {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, !self.shutDown else { return }
                self.audio.playEffect("kum_morning.wav", volume: 0.45)
            }
        }
        onVerified?(kind)
    }

    private func handleServerError(message: String, code: String?, param: String?) {
        kumLog.error("realtime error code=\(code ?? "-", privacy: .public) param=\(param ?? "-", privacy: .public) \(message, privacy: .public)")
        let lower = message.lowercased()
        let aboutSettings = (param ?? "").hasPrefix("session") || lower.contains("session") || lower.contains("transcri")
        if !configConfirmed && aboutSettings && configLevel < 3 {
            restartWithFewerSettings()
            return
        }
        if code == "invalid_api_key" {
            goOffline("המפתח לא תקין. אפשר לבדוק אותו בהגדרות.")
        } else if code == "model_not_found" {
            goOffline("המודל לא זמין בחשבון שלך. אפשר לבחור מודל אחר בהגדרות.")
        } else if code == "insufficient_quota" {
            goOffline("נגמרה היתרה בחשבון הבינה המלאכותית.")
        }
        // Anything else (for example a late truncate) is harmless: the conversation goes on.
    }

    private func handleClose(reason: String, http: Int?) {
        guard !shutDown, !isOffline else { return }
        client = nil
        sessionReady = false
        if http == 401 || http == 403 {
            goOffline("המפתח לא תקין. אפשר לבדוק אותו בהגדרות.")
            return
        }
        if verified {
            shutdown()
            return
        }
        reconnects += 1
        if reconnects > 5 {
            goOffline("אין חיבור לבינה המלאכותית. אני ממשיך בקול של הטלפון.")
            return
        }
        status = .reconnecting
        let delay = UInt64(min(reconnects * 2, 8)) * 1_000_000_000
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard let self, !self.shutDown, !self.isOffline, self.client == nil else { return }
            self.connect()
        }
    }

    // MARK: Ticks

    private func onTick() {
        guard !shutDown else { return }

        // Bring the audio back after the system alarm or a call, even when iOS never says it ended.
        if let since = interruptedAt, Date().timeIntervalSince(since) > 8 {
            interruptedAt = nil
            audio.resumeIfNeeded()
        } else if interruptedAt == nil && !audio.engineRunning {
            audio.resumeIfNeeded()
        }
        if audio.engineRunning {
            engineDownSince = nil
            if !viaCall { audioReady = true }
        } else if engineDownSince == nil, audioReady {
            engineDownSince = Date()
        }
        let snap = motionSensor.snapshot
        motionNow = snap
        progress.required = requiredAnswers
        progress.steps = snap.steps
        progress.stillFor = snap.stillFor
        progress.moved = snap.movedSinceStart

        if verified {
            let quiet = !responseActive && !audio.isSpeaking && !synth.isSpeaking && !audio.effectPlaying
            let since = Date().timeIntervalSince(verifiedAt ?? Date())
            if (quiet && since > 3) || since > 40 { shutdown() }
            return
        }

        if isOffline || status == .reconnecting {
            speakOfflineLineIfQuiet()
            if isOffline { return }
        }

        kickoffIfReady()

        if !sessionReady {
            // No answer from the server: drop this connection and try again.
            if let stuck = client, Date().timeIntervalSince(connectStartedAt) > 10 {
                stuck.disconnect()
                handleClose(reason: "no session.created in 10s", http: nil)
            }
            return
        }

        if responseActive && Date().timeIntervalSince(responseStartedAt) > 25 && !audio.isSpeaking {
            responseActive = false
            if pendingResponse {
                pendingResponse = false
                requestResponse()
            }
        }

        if !audio.isSpeaking && status == .speaking { status = micActive ? .listening : .speaking }

        let silent = Date().timeIntervalSince(lastActivity)
        let wait: TimeInterval = micActive ? 6 : 3
        if !responseActive && !audio.isSpeaking && !userSpeaking && silent >= wait {
            nudgeCount += 1
            // He is quiet: a sting and a buzz before the voice, and every third time the full alarm.
            if nudgeCount % 3 == 0, let sound = alarmSound {
                effectPlaying = audio.playEffect(sound.fileName) > 0
            } else {
                audio.playEffect("kum_nudge.wav")
            }
            AudioIO.vibrate()
            var note = Prompts.nudge(silentSeconds: Int(silent), attempt: nudgeCount, lowVolume: AudioIO.outputVolume < 0.35)
            let movement = MotionSensor.note(motionSensor.snapshot)
            if !movement.isEmpty { note = String(note.dropLast()) + " " + movement + "]" }
            client?.send(RealtimeMessages.systemNote(note))
            requestResponse()
        }
    }

    // MARK: Offline fallback

    private func goOffline(_ message: String) {
        kumLog.notice("offline: \(message, privacy: .public)")
        notice = message
        status = .offline
        client?.disconnect()
        client = nil
        sessionReady = false
        // Without the mic's voice processing, which would make the phone's voice quiet.
        audio.stop()
        try? AudioIO.configureSession(background: background, wantMic: false)
        try? audio.start(withMic: false)
        micActive = false
    }

    private func speakOfflineLineIfQuiet() {
        guard !synth.isSpeaking, !audio.isSpeaking,
              Date().timeIntervalSince(lastOfflineLine) > 3 else { return }
        let lines = Prompts.offlineLines(name: context.name, planText: context.planText, now: Date())
        let line = lines[offlineIndex % lines.count]
        offlineIndex += 1
        lastOfflineLine = Date()
        aiLine = line
        if offlineIndex % 2 == 0 {
            audio.playEffect("kum_nudge.wav")
            AudioIO.vibrate()
        }
        say(line)
    }

    private func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "he-IL")
        u.volume = 1
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    /// Screenshot mode only: shows a state without audio or network.
    func applyDemo(status: Status, aiLine: String, userLine: String, answers: Int,
                   analysis: VoiceAnalysis?, verified: Bool, notice: String?, level: Float,
                   progress: WakeProgress? = nil, report: WakeReport? = nil) {
        if let progress { self.progress = progress }
        self.report = report
        self.status = status
        self.aiLine = aiLine
        self.userLine = userLine
        self.answers = answers
        self.lastAnalysis = analysis
        self.verified = verified
        self.notice = notice
        self.level = level
        self.shutDown = true
    }

    /// Offline only: solving three sums proves he is awake enough.
    func submitMath() {
        guard mathAvailable, !verified else { return }
        if math.check(mathInput) {
            mathSolved += 1
            mathInput = ""
            math = MathChallenge.random(using: &rng)
            if mathSolved >= Self.mathNeeded {
                synth.stopSpeaking(at: .immediate)
                markVerified()
                say("כל הכבוד, \(context.name). בוקר טוב! עוד מעט אבדוק שלא חזרת למיטה.")
            }
        } else {
            mathInput = ""
            say("טעות, \(context.name). תתעורר ותנסה שוב.")
        }
    }
}
