import AVFoundation
import CallKit
import UIKit

/// The wake-up as a phone call: a full-screen incoming call on the lock screen, with a loud
/// ringtone. He answers with a swipe, without unlocking, and the voice talks to him on the
/// speaker. Works while the app is alive in the background (night mode).
final class WakeCall: NSObject, CXProviderDelegate {
    static let shared = WakeCall()

    /// He answered. CallKit will activate the audio a moment later (`onAudioActivated`).
    var onAnswer: (() -> Void)?
    /// The call ended: `answered` says whether he had picked up, `byApp` whether the app ended it.
    var onEnd: ((_ answered: Bool, _ byApp: Bool) -> Void)?
    var onAudioActivated: (() -> Void)?
    var onAudioDeactivated: (() -> Void)?
    /// iOS refused to show the call.
    var onRefused: (() -> Void)?

    private let provider: CXProvider
    private let controller = CXCallController()
    private(set) var currentCall: UUID?
    private var answered = false
    private var endingByApp = false
    private var ringTimeout: DispatchWorkItem?

    var isRinging: Bool { currentCall != nil && !answered }
    var isActive: Bool { currentCall != nil && answered }

    private override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = false
        config.ringtoneSound = "kum_deep.wav"
        if let icon = UIImage(systemName: "sun.max.fill")?.pngData() {
            config.iconTemplateImageData = icon
        }
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)
    }

    /// Rings now. Unanswered, it stops after `timeout` seconds and reports a missed call.
    func ring(callerName: String, ringtone: String? = nil, timeout: TimeInterval = 45) {
        guard currentCall == nil else { return }
        if let ringtone {
            let config = provider.configuration
            config.ringtoneSound = ringtone
            provider.configuration = config
        }
        let id = UUID()
        currentCall = id
        answered = false
        endingByApp = false
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: "קום")
        update.localizedCallerName = callerName
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        provider.reportNewIncomingCall(with: id, update: update) { [weak self] error in
            guard let self else { return }
            if let error {
                DiagLog.add("ERROR incoming call refused: \(error.localizedDescription)")
                DispatchQueue.main.async {
                    self.currentCall = nil
                    self.onRefused?()
                }
            } else {
                DiagLog.add("wake call ringing")
            }
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.currentCall == id, !self.answered else { return }
            DiagLog.add("wake call not answered")
            self.provider.reportCall(with: id, endedAt: Date(), reason: .unanswered)
            self.currentCall = nil
            self.onEnd?(false, false)
        }
        ringTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: work)
    }

    /// Hangs up from the app's side (after he passed).
    func end() {
        guard let id = currentCall else { return }
        endingByApp = true
        controller.request(CXTransaction(action: CXEndCallAction(call: id))) { error in
            if let error { DiagLog.add("ERROR end call failed: \(error.localizedDescription)") }
        }
    }

    /// Puts the voice on the loudspeaker during the call.
    static func useSpeaker() {
        try? AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker)
    }

    // MARK: CXProviderDelegate (main queue)

    func providerDidReset(_ provider: CXProvider) {
        currentCall = nil
        answered = false
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        ringTimeout?.cancel()
        answered = true
        // CallKit activates the session itself; it must already have the right category.
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
        action.fulfill()
        DiagLog.add("wake call answered")
        onAnswer?()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        ringTimeout?.cancel()
        let wasAnswered = answered
        let byApp = endingByApp
        currentCall = nil
        answered = false
        endingByApp = false
        action.fulfill()
        DiagLog.add("wake call ended answered=\(wasAnswered) byApp=\(byApp)")
        onEnd?(wasAnswered, byApp)
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        WakeCall.useSpeaker()
        onAudioActivated?()
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        onAudioDeactivated?()
    }
}
