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
    @Published private(set) var answers = 0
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
    private var withTranscription = true
    private var nudgeCount = 0
    private var reconnects = 0
    private var interruptedAt: Date?
    private var verifiedAt: Date?
    private var ended = false
    private var shutDown = false
    private var offlineIndex = 0
    private var lastOfflineLine = Date.distantPast

    init(kind: SessionKind, context: Prompts.Context, apiKey: String?, model: String, voice: String, background: Bool) {
        self.kind = kind
        self.context = context
        self.apiKey = apiKey
        self.model = model
        self.voice = voice
        self.background = background
        var g = SystemRandomNumberGenerator()
        self.math = MathChallenge.random(using: &g)
    }

    // MARK: Lifecycle

    func start() {
        kumLog.info("session start kind=\(self.kind.rawValue, privacy: .public) background=\(self.background)")
        observeAudioSession()
        startAudio()
        if let key = apiKey, !key.isEmpty {
            connect()
        } else {
            goOffline("אין מפתח לבינה המלאכותית, אז אני מדבר בקול של הטלפון. אפשר להוסיף מפתח בהגדרות.")
        }
        tick = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.onTick() }
        }
    }

    /// The app came to the foreground: if the session started in the background without the mic, add it now.
    func appBecameActive() {
        guard !shutDown else { return }
        if background {
            background = false
            if AudioIO.micPermissionGranted && !audio.micRunning {
                startAudio()
            }
        }
        audio.resumeIfNeeded()
    }

    func end() {
        guard !ended else { return }
        ended = true
        tick?.invalidate()
        tick = nil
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
        synth.stopSpeaking(at: .immediate)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        level = 0
    }

    // MARK: Audio

    private func startAudio() {
        let wantMic = AudioIO.micPermissionGranted
        do {
            try AudioIO.configureSession(background: background, wantMic: wantMic)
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
        audio.onMicChunk = { @Sendable [weak self] data in
            guard let self else { return }
            Task { @MainActor in self.sendMic(data) }
        }
        audio.onInputLevel = { @Sendable [weak self] value in
            guard let self else { return }
            Task { @MainActor in self.setLevel(value) }
        }
        audio.onOutputLevel = { @Sendable [weak self] value in
            guard let self else { return }
            Task { @MainActor in self.setLevel(value) }
        }
    }

    private func setLevel(_ value: Float) {
        level = max(value, level * 0.6)
    }

    private func sendMic(_ data: Data) {
        guard sessionReady, !shutDown, !verified else { return }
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
            kumLog.info("audio interrupted")
        case .ended:
            interruptedAt = nil
            audio.resumeIfNeeded()
            if sessionReady && !verified && !isOffline {
                client?.send(RealtimeMessages.systemNote(Prompts.resumeAfterInterruption))
                requestResponse()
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
        connectStartedAt = Date()
        if status != .offline { status = reconnects == 0 ? .connecting : .reconnecting }
        c.connect(apiKey: key, model: model)
    }

    private func sendSessionUpdate() {
        context.now = Date()
        client?.send(RealtimeMessages.sessionUpdate(instructions: Prompts.instructions(context),
                                                    voice: voice,
                                                    withTranscription: withTranscription))
    }

    private func kickoff() {
        let text = reconnects == 0
            ? Prompts.kickoff(kind: kind)
            : "[מערכת: החיבור נותק וחזר. תמשיך להעיר אותו מאיפה שעצרת.]"
        client?.send(RealtimeMessages.systemNote(text))
        requestResponse()
    }

    private func requestResponse() {
        client?.send(RealtimeMessages.responseCreate)
        responseActive = true
        responseStartedAt = Date()
        lastActivity = Date()
    }

    private func handle(_ event: RealtimeEvent) {
        guard !shutDown else { return }
        switch event {
        case .sessionCreated:
            sendSessionUpdate()
        case .sessionUpdated:
            if !sessionReady {
                sessionReady = true
                reconnectsResetIfStable()
                kickoff()
            }
        case .audioDelta(let itemID, let data):
            audio.play(pcm16: data, itemID: itemID)
            if status != .verified { status = .speaking }
            lastActivity = Date()
        case .transcriptDelta(let delta):
            transcriptBuffer += delta
            aiLine = transcriptBuffer
        case .transcriptDone(let text):
            if !text.isEmpty { aiLine = text }
            transcriptBuffer = ""
        case .userTranscript(let text):
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { userLine = clean }
        case .speechStarted(_, let startMs):
            userSpeaking = true
            speechStartMs = startMs
            if let cut = audio.interruptPlayback(), cut.playedMs > 0 {
                client?.send(RealtimeMessages.truncate(itemID: cut.itemID, audioEndMs: cut.playedMs))
            }
            if status != .verified { status = .listening }
            lastActivity = Date()
        case .speechStopped(let endMs):
            userSpeaking = false
            if let s = speechStartMs, let e = endMs {
                if e - s >= 600 { answers += 1 }
            } else {
                answers += 1
            }
            speechStartMs = nil
            lastActivity = Date()
        case .functionCall(let name, let callID, _):
            handleTool(name: name, callID: callID)
        case .responseCreated:
            responseActive = true
            responseStartedAt = Date()
            transcriptBuffer = ""
        case .responseDone:
            responseActive = false
            lastActivity = Date()
        case .error(let message, let code, let param):
            handleServerError(message: message, code: code, param: param)
        }
    }

    private func reconnectsResetIfStable() {
        // A fresh session that came up counts as recovered.
        if status == .reconnecting { status = .speaking }
    }

    private func handleTool(name: String, callID: String) {
        guard name == "confirm_awake" else {
            client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: false, message: "כלי לא מוכר"))
            requestResponse()
            return
        }
        let elapsed = Date().timeIntervalSince(startedAt)
        let result = WakeGuard.evaluate(kind: kind, answers: answers, elapsed: elapsed)
        kumLog.info("confirm_awake answers=\(self.answers) elapsed=\(Int(elapsed)) accepted=\(result.accepted)")
        client?.send(RealtimeMessages.functionOutput(callID: callID, accepted: result.accepted, message: result.message))
        requestResponse()
        if result.accepted { markVerified() }
    }

    private func markVerified() {
        guard !verified else { return }
        verified = true
        verifiedAt = Date()
        status = .verified
        onVerified?(kind)
    }

    private func handleServerError(message: String, code: String?, param: String?) {
        kumLog.error("realtime error code=\(code ?? "-", privacy: .public) param=\(param ?? "-", privacy: .public) \(message, privacy: .public)")
        let lower = message.lowercased()
        if withTranscription && ((param ?? "").contains("transcription") || lower.contains("transcri")) {
            withTranscription = false
            sendSessionUpdate()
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

        if verified {
            let quiet = !responseActive && !audio.isSpeaking && !synth.isSpeaking
            let since = Date().timeIntervalSince(verifiedAt ?? Date())
            if (quiet && since > 3) || since > 25 { shutdown() }
            return
        }

        if isOffline || status == .reconnecting {
            speakOfflineLineIfQuiet()
            if isOffline { return }
        }

        if !sessionReady {
            // session.updated never came: start anyway with what the server has.
            if client != nil, Date().timeIntervalSince(connectStartedAt) > 6 {
                sessionReady = true
                kickoff()
            }
            return
        }

        if responseActive && Date().timeIntervalSince(responseStartedAt) > 25 && !audio.isSpeaking {
            responseActive = false
        }

        if !audio.isSpeaking && status == .speaking { status = micActive ? .listening : .speaking }

        let silent = Date().timeIntervalSince(lastActivity)
        let wait: TimeInterval = micActive ? 6 : 3
        if !responseActive && !audio.isSpeaking && !userSpeaking && silent >= wait {
            nudgeCount += 1
            let note = Prompts.nudge(silentSeconds: Int(silent), attempt: nudgeCount, lowVolume: AudioIO.outputVolume < 0.35)
            client?.send(RealtimeMessages.systemNote(note))
            requestResponse()
        }
    }

    // MARK: Offline fallback

    private func goOffline(_ message: String) {
        kumLog.info("offline: \(message, privacy: .public)")
        notice = message
        status = .offline
        client?.disconnect()
        client = nil
        sessionReady = false
    }

    private func speakOfflineLineIfQuiet() {
        guard !synth.isSpeaking, !audio.isSpeaking,
              Date().timeIntervalSince(lastOfflineLine) > 3 else { return }
        let lines = Prompts.offlineLines(name: context.name, planText: context.planText, now: Date())
        let line = lines[offlineIndex % lines.count]
        offlineIndex += 1
        lastOfflineLine = Date()
        aiLine = line
        say(line)
    }

    private func say(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "he-IL")
        u.volume = 1
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        synth.speak(u)
    }

    /// Offline only: solving three sums proves he is awake enough.
    func submitMath() {
        guard isOffline, !verified else { return }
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
