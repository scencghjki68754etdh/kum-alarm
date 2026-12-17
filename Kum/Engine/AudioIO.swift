import AudioToolbox
import AVFoundation

/// Microphone in (PCM16, 24 kHz, mono) and voice out, on one AVAudioEngine.
/// Callbacks arrive on a background thread; the owner hops to the main thread.
final class AudioIO {
    var onMicChunk: ((Data) -> Void)?
    var onInputLevel: ((Float) -> Void)?
    var onOutputLevel: ((Float) -> Void)?
    /// The voice finished speaking (all queued audio played).
    var onPlaybackIdle: (() -> Void)?

    private(set) var micRunning = false
    private(set) var started = false

    private var engine = AVAudioEngine()
    private var player = AVAudioPlayerNode()
    private var fxPlayer = AVAudioPlayerNode()
    private let fxFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private static var fxCache: [String: AVAudioPCMBuffer] = [:]
    private let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!
    private let wireFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var pendingMic = Data()

    private let lock = NSLock()
    private var pendingBuffers = 0
    private var generation = 0
    private var playedFrames: [String: Int] = [:]
    private var queuedFrames: [String: Int] = [:]
    private var currentItemID: String?

    /// Gain on the voice; the voice model speaks softly for an alarm.
    var outputGain: Float = 1.6

    var isSpeaking: Bool {
        lock.lock(); defer { lock.unlock() }
        return pendingBuffers > 0
    }

    // MARK: Session

    /// Foreground: full duplex with echo cancellation. Background: mixable, so iOS lets it start.
    static func configureSession(background: Bool, wantMic: Bool, activate: Bool = true) throws {
        let session = AVAudioSession.sharedInstance()
        if wantMic {
            if background {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .mixWithOthers])
            } else {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
            }
        } else {
            try session.setCategory(.playback, mode: .spokenAudio, options: background ? [.mixWithOthers] : [])
        }
        // Let the phone vibrate while the mic is open.
        try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
        if activate { try session.setActive(true) }
    }

    static var micPermissionGranted: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static var outputVolume: Float {
        AVAudioSession.sharedInstance().outputVolume
    }

    // MARK: Engine

    /// Builds the graph and starts it. With `withMic` false it only speaks.
    func start(withMic: Bool) throws {
        stop()
        engine = AVAudioEngine()
        player = AVAudioPlayerNode()
        fxPlayer = AVAudioPlayerNode()
        engine.attach(player)
        engine.attach(fxPlayer)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        engine.connect(fxPlayer, to: engine.mainMixerNode, format: fxFormat)

        var micOK = false
        if withMic && AudioIO.micPermissionGranted {
            let input = engine.inputNode
            try? input.setVoiceProcessingEnabled(true)
            let inFormat = input.outputFormat(forBus: 0)
            if inFormat.channelCount > 0 && inFormat.sampleRate > 0 {
                let made = AVAudioConverter(from: inFormat, to: wireFormat)
                lock.lock()
                converter = made
                lock.unlock()
                input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
                    self?.handleMic(buffer)
                }
                micOK = true
            }
        }

        engine.prepare()
        try engine.start()
        player.play()
        fxPlayer.play()
        micRunning = micOK
        started = true
    }

    func stop() {
        if started {
            if micRunning { engine.inputNode.removeTap(onBus: 0) }
            player.stop()
            fxPlayer.stop()
            engine.stop()
        }
        lock.lock()
        pendingBuffers = 0
        generation += 1
        lock.unlock()
        micRunning = false
        started = false
        lock.lock()
        converter = nil
        pendingMic.removeAll()
        lock.unlock()
    }

    /// After an interruption (for example the system alarm), bring the engine back.
    func resumeIfNeeded() {
        guard started, !engine.isRunning else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            try engine.start()
            player.play()
            fxPlayer.play()
        } catch {
            kumLog.error("engine resume failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    var engineRunning: Bool { started && engine.isRunning }

    // MARK: Alarm sounds

    /// Plays one of the bundled alarm sounds over everything else. Returns its length in seconds.
    @discardableResult
    func playEffect(_ file: String, volume: Float = 1) -> TimeInterval {
        guard started, engine.isRunning, let buffer = AudioIO.effectBuffer(file) else { return 0 }
        fxPlayer.volume = volume
        fxPlayer.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !fxPlayer.isPlaying { fxPlayer.play() }
        let length = Double(buffer.frameLength) / buffer.format.sampleRate
        effectUntil = Date().addingTimeInterval(length + 0.3)
        return length
    }

    func stopEffect() {
        guard started else { return }
        fxPlayer.stop()
        effectUntil = Date().addingTimeInterval(0.3)
        if engine.isRunning { fxPlayer.play() }
    }

    /// An alarm sound is playing (plus a short tail).
    var effectPlaying: Bool { Date() < effectUntil }
    private var effectUntil = Date.distantPast

    static func effectBuffer(_ file: String) -> AVAudioPCMBuffer? {
        if let cached = fxCache[file] { return cached }
        let name = (file as NSString).deletingPathExtension
        let ext = (file as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: name, withExtension: ext.isEmpty ? "wav" : ext),
              let audioFile = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: audioFile.processingFormat,
                                            frameCapacity: AVAudioFrameCount(audioFile.length)) else {
            kumLog.error("missing sound \(file, privacy: .public)")
            return nil
        }
        do { try audioFile.read(into: buffer) } catch { return nil }
        fxCache[file] = buffer
        return buffer
    }

    static func vibrate() {
        AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }

    // MARK: Mic

    private func handleMic(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let converter = self.converter
        lock.unlock()
        guard let converter else { return }
        let ratio = wireFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard capacity > 0, let out = AVAudioPCMBuffer(pcmFormat: wireFormat, frameCapacity: capacity) else { return }
        final class Fed { var done = false }
        let fed = Fed()
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed.done {
                status.pointee = .noDataNow
                return nil
            }
            fed.done = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let channel = out.int16ChannelData else { return }
        let chunk = Data(bytes: channel[0], count: Int(out.frameLength) * 2)
        lock.lock()
        pendingMic.append(chunk)
        var send: Data?
        // Send about every 100 ms.
        if pendingMic.count >= 4800 {
            send = pendingMic
            pendingMic.removeAll(keepingCapacity: true)
        }
        lock.unlock()
        if let send {
            onInputLevel?(PCM.level(fromRMS: PCM.rmsInt16LE(send)))
            onMicChunk?(send)
        }
    }

    // MARK: Voice out

    func play(pcm16 data: Data, itemID: String?) {
        guard started, engine.isRunning else { return }
        let samples = PCM.int16LEToFloat(data)
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        let gain = outputGain
        for i in 0..<samples.count { dst[i] = max(-1, min(1, samples[i] * gain)) }
        onOutputLevel?(PCM.level(fromRMS: PCM.rms(samples)))

        lock.lock()
        pendingBuffers += 1
        let gen = generation
        if let itemID {
            currentItemID = itemID
            queuedFrames[itemID, default: 0] += samples.count
        }
        lock.unlock()

        let frames = samples.count
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            if gen == self.generation {
                self.pendingBuffers = max(0, self.pendingBuffers - 1)
                if let itemID { self.playedFrames[itemID, default: 0] += frames }
            }
            let idle = self.pendingBuffers == 0
            self.lock.unlock()
            if idle {
                self.onOutputLevel?(0)
                self.onPlaybackIdle?()
            }
        }
        if !player.isPlaying { player.play() }
    }

    /// How much of an answer has been heard so far, 0...1 (for captions in step with the voice).
    func progress(of itemID: String) -> Double {
        lock.lock(); defer { lock.unlock() }
        let queued = queuedFrames[itemID] ?? 0
        guard queued > 0 else { return 0 }
        return min(1, Double(playedFrames[itemID] ?? 0) / Double(queued))
    }

    /// He started talking: cut the voice. Returns what was playing and how much he heard.
    @discardableResult
    func interruptPlayback() -> (itemID: String, playedMs: Int)? {
        lock.lock()
        let item = currentItemID
        let played = item.flatMap { playedFrames[$0] } ?? 0
        let wasSpeaking = pendingBuffers > 0
        pendingBuffers = 0
        generation += 1
        lock.unlock()
        player.stop()
        if started && engine.isRunning { player.play() }
        onOutputLevel?(0)
        guard wasSpeaking, let item else { return nil }
        return (item, played / 24)
    }
}

/// Keeps the app alive overnight with silent audio, so the voice can start by itself in the morning.
/// Plays mixed with other audio, so a podcast at bedtime keeps playing.
final class NightKeeper {
    private var player: AVAudioPlayer?
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let p = try AVAudioPlayer(data: PCM.silentWAV(seconds: 10))
            p.numberOfLoops = -1
            p.volume = 0.01
            p.prepareToPlay()
            p.play()
            player = p
            isRunning = true
            kumLog.info("night keeper started")
        } catch {
            kumLog.error("night keeper failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// After a phone call or another app took the audio.
    func resumeIfNeeded() {
        guard isRunning, let player, !player.isPlaying else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    func stop() {
        player?.stop()
        player = nil
        isRunning = false
    }
}
