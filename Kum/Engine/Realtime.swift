import Foundation

/// Server events the app cares about, parsed from the realtime API's JSON.
enum RealtimeEvent: Equatable {
    case sessionCreated
    case sessionUpdated
    case audioDelta(itemID: String?, data: Data)
    case transcriptDelta(String)
    case transcriptDone(String)
    case userTranscript(String)
    case userTranscriptDelta(String)
    case speechStarted(itemID: String?, audioStartMs: Int?)
    case speechStopped(audioEndMs: Int?)
    case functionCall(name: String, callID: String, arguments: String)
    case responseCreated
    case responseDone(status: String?)
    case error(message: String, code: String?, param: String?)
}

enum RealtimeParser {
    static func parse(_ text: String) -> RealtimeEvent? {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return parse(json)
    }

    static func parse(_ json: [String: Any]) -> RealtimeEvent? {
        guard let type = json["type"] as? String else { return nil }
        switch type {
        case "session.created":
            return .sessionCreated
        case "session.updated":
            return .sessionUpdated
        // Current names first; the older beta names are accepted too.
        case "response.output_audio.delta", "response.audio.delta":
            guard let b64 = json["delta"] as? String, let data = Data(base64Encoded: b64) else { return nil }
            return .audioDelta(itemID: json["item_id"] as? String, data: data)
        case "response.output_audio_transcript.delta", "response.audio_transcript.delta":
            return .transcriptDelta(json["delta"] as? String ?? "")
        case "response.output_audio_transcript.done", "response.audio_transcript.done":
            return .transcriptDone(json["transcript"] as? String ?? "")
        case "conversation.item.input_audio_transcription.completed":
            return .userTranscript(json["transcript"] as? String ?? "")
        case "conversation.item.input_audio_transcription.delta":
            return .userTranscriptDelta(json["delta"] as? String ?? "")
        case "input_audio_buffer.speech_started":
            return .speechStarted(itemID: json["item_id"] as? String, audioStartMs: json["audio_start_ms"] as? Int)
        case "input_audio_buffer.speech_stopped":
            return .speechStopped(audioEndMs: json["audio_end_ms"] as? Int)
        case "response.function_call_arguments.done":
            guard let name = json["name"] as? String, let callID = json["call_id"] as? String else { return nil }
            return .functionCall(name: name, callID: callID, arguments: json["arguments"] as? String ?? "{}")
        case "response.created":
            return .responseCreated
        case "response.done":
            let response = json["response"] as? [String: Any]
            return .responseDone(status: response?["status"] as? String)
        case "error":
            let err = json["error"] as? [String: Any] ?? [:]
            return .error(message: err["message"] as? String ?? "שגיאה לא ידועה",
                          code: err["code"] as? String,
                          param: err["param"] as? String)
        default:
            return nil
        }
    }
}

extension RealtimeEvent {
    /// Short name for the device log (never the audio or the words).
    var logName: String {
        switch self {
        case .sessionCreated: return "session.created"
        case .sessionUpdated: return "session.updated"
        case .audioDelta: return "audio"
        case .transcriptDelta: return "transcript.delta"
        case .transcriptDone: return "transcript.done"
        case .userTranscript: return "user.transcript"
        case .userTranscriptDelta: return "user.transcript.delta"
        case .speechStarted: return "speech.started"
        case .speechStopped: return "speech.stopped"
        case .functionCall(let name, _, _): return "function.\(name)"
        case .responseCreated: return "response.created"
        case .responseDone(let status): return "response.done(\(status ?? "-"))"
        case .error(_, let code, let param): return "error(\(code ?? "-"), \(param ?? "-"))"
        }
    }
}

/// Client events, built as plain dictionaries.
enum RealtimeMessages {
    /// Session settings. `level` steps down when the server refuses a setting:
    /// 0 = everything with live transcription of his words, 1 = transcription after each answer,
    /// 2 = no transcription, 3 = only the essentials.
    static func sessionUpdate(instructions: String, voice: String, level: Int, hint: String = "") -> [String: Any] {
        let format: [String: Any] = ["type": "audio/pcm", "rate": 24000]
        let turnDetection: [String: Any] = level >= 3 ? ["type": "server_vad"] : [
            "type": "server_vad",
            // A decimal, not a Double: 0.6 as a Double is written as 0.59999999999999998,
            // and the server refuses the whole settings message for "too many decimal places".
            "threshold": NSDecimalNumber(string: "0.5"),
            "prefix_padding_ms": 300,
            "silence_duration_ms": 800,
            // The app answers each turn itself, after it adds its voice analysis.
            "create_response": false,
            // The voice always finishes its sentence: its own echo must never cut it off.
            "interrupt_response": false
        ]
        var input: [String: Any] = [
            "format": format,
            "turn_detection": turnDetection
        ]
        if level <= 1 {
            var transcription: [String: Any] = ["model": level == 0 ? "gpt-live-transcribe" : "gpt-transcribe", "language": "he"]
            // Context for the recogniser: his name and the words a morning conversation uses,
            // so groggy Hebrew is written down right.
            if !hint.isEmpty { transcription["prompt"] = hint }
            input["transcription"] = transcription
        }
        let reasonProperty: [String: Any] = ["type": "string", "description": "למה אתה משוכנע שהוא ער, במשפט אחד"]
        let parameters: [String: Any] = [
            "type": "object",
            "properties": ["reason": reasonProperty] as [String: Any],
            "required": ["reason"]
        ]
        let tool: [String: Any] = [
            "type": "function",
            "name": "confirm_awake",
            "description": Prompts.confirmToolDescription,
            "parameters": parameters
        ]
        let flag: [String: Any] = ["type": "boolean"]
        let note: [String: Any] = ["type": "string", "description": "מה ראית, במשפט קצר"]
        let progressParameters: [String: Any] = [
            "type": "object",
            "properties": ["thinking_ok": flag, "standing_ok": flag, "note": note] as [String: Any],
            "required": ["thinking_ok", "standing_ok"]
        ]
        let progressTool: [String: Any] = [
            "type": "function",
            "name": "report_progress",
            "description": Prompts.progressToolDescription,
            "parameters": progressParameters
        ]
        let output: [String: Any] = ["format": format, "voice": voice]
        let audio: [String: Any] = ["input": input, "output": output]
        let session: [String: Any] = [
            "type": "realtime",
            "output_modalities": ["audio"],
            "instructions": instructions,
            "audio": audio,
            "tools": [tool, progressTool],
            "tool_choice": "auto"
        ]
        return ["type": "session.update", "session": session]
    }

    static func appendAudio(_ pcm16: Data) -> [String: Any] {
        ["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()]
    }

    static func systemNote(_ text: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": text]]
            ] as [String: Any]
        ]
    }

    static let responseCreate: [String: Any] = ["type": "response.create"]

    static func functionOutput(callID: String, accepted: Bool, message: String) -> [String: Any] {
        let payload: [String: Any] = ["accepted": accepted, "message": message]
        let output = (try? JSONSerialization.data(withJSONObject: payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return [
            "type": "conversation.item.create",
            "item": ["type": "function_call_output", "call_id": callID, "output": output]
        ]
    }

    static func truncate(itemID: String, audioEndMs: Int) -> [String: Any] {
        ["type": "conversation.item.truncate", "item_id": itemID, "content_index": 0, "audio_end_ms": audioEndMs]
    }
}

/// The WebSocket connection. Events are delivered on the main queue.
final class RealtimeClient: NSObject, URLSessionWebSocketDelegate {
    var onEvent: ((RealtimeEvent) -> Void)?
    var onOpen: (() -> Void)?
    var onClose: ((_ reason: String, _ httpStatus: Int?) -> Void)?

    private var task: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var closed = false

    func connect(apiKey: String, model: String) {
        closed = false
        var components = URLComponents(string: "wss://api.openai.com/v1/realtime")!
        components.queryItems = [URLQueryItem(name: "model", value: model)]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 20
        let session = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        urlSession = session
        let t = session.webSocketTask(with: request)
        t.maximumMessageSize = 16 * 1024 * 1024
        task = t
        t.resume()
        receive()
    }

    func send(_ object: [String: Any]) {
        guard let task, !closed,
              let data = try? JSONSerialization.data(withJSONObject: object),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { error in
            if let error { kumLog.error("realtime send failed: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func disconnect() {
        closed = true
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text, let event = RealtimeParser.parse(text) {
                    DispatchQueue.main.async { self.onEvent?(event) }
                }
                self.receive()
            case .failure(let error):
                self.finish(reason: error.localizedDescription)
            }
        }
    }

    private func finish(reason: String) {
        guard !closed else { return }
        closed = true
        let status = (task?.response as? HTTPURLResponse)?.statusCode
        kumLog.error("realtime closed: \(reason, privacy: .public) http=\(status ?? 0)")
        DispatchQueue.main.async { self.onClose?(reason, status) }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        DispatchQueue.main.async { self.onOpen?() }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? "code \(closeCode.rawValue)"
        finish(reason: text)
    }
}

/// PCM helpers (unit tested).
enum PCM {
    static func int16LEToFloat(_ data: Data) -> [Float] {
        let count = data.count / 2
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                let v = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))
                out[i] = Float(v) / 32768.0
            }
        }
        return out
    }

    static func rms(_ samples: UnsafeBufferPointer<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    static func rms(_ samples: [Float]) -> Float {
        samples.withUnsafeBufferPointer { rms($0) }
    }

    static func rmsInt16LE(_ data: Data) -> Float {
        rms(int16LEToFloat(data))
    }

    /// 0...1 level for the on-screen orb.
    static func level(fromRMS rms: Float) -> Float {
        min(1, max(0, rms * 4))
    }

    /// A short WAV of silence, built in code (no media file is shipped).
    static func silentWAV(seconds: Int, sampleRate: Int = 8000) -> Data {
        let samples = max(1, seconds) * sampleRate
        let dataBytes = samples * 2
        var d = Data()
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append("RIFF".data(using: .ascii)!)
        u32(UInt32(36 + dataBytes))
        d.append("WAVE".data(using: .ascii)!)
        d.append("fmt ".data(using: .ascii)!)
        u32(16); u16(1); u16(1)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 2))
        u16(2); u16(16)
        d.append("data".data(using: .ascii)!)
        u32(UInt32(dataBytes))
        d.append(Data(count: dataBytes))
        return d
    }
}
