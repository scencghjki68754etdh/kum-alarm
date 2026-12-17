import AVFoundation
import Foundation

/// Builds the talking alarm sounds in the evening: short spoken messages in a male voice (his name,
/// the time, his plans) over the alarm music, saved where the system alarm can play them. This is
/// the one path that is documented to sound on a locked phone, through silent mode and Focus.
enum VoiceAlarmMaker {
    static let maxSeconds = 28.0
    static let sampleRate = 44_100.0

    static var soundsFolder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Sounds", isDirectory: true)
    }

    /// Three messages, each more urgent: the first alarm, the second, and all the later ones.
    static func texts(name: String, wake: Date, planText: String, leaveTime: Date?) -> [String] {
        let time = spokenTime(wake)
        let plan = planText.trimmingCharacters(in: .whitespacesAndNewlines)
        let planLine = plan.isEmpty ? "" : "מחכה לך היום: \(String(plan.prefix(110)))."
        let leaveLine = leaveTime.map { "אתה צריך לצאת ב-\(spokenTime($0))." } ?? planLine
        return [
            "\(name), בוקר טוב! השעה \(time). הגיע הזמן לקום. \(planLine) תפקח עיניים ותשים רגליים על הרצפה.",
            "\(name)! אתה עוד במיטה. \(planLine) קום עכשיו, תדליק אור ותלך לשטוף פנים במים קרים. אני לא מוותר עליך.",
            "\(name), די! אתה כבר מאחר. \(leaveLine) קום מהמיטה ברגע זה, ולחץ על דבר איתי כדי להוכיח לי שאתה ער."
        ]
    }

    /// "7:05" -> "7 ו-5 דקות", "7:00" -> "7", "7:30" -> "7 וחצי".
    static func spokenTime(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        let h = c.hour ?? 0
        let m = c.minute ?? 0
        switch m {
        case 0: return "\(h)"
        case 15: return "\(h) ורבע"
        case 30: return "\(h) וחצי"
        default: return "\(h) ו-\(m) דקות"
        }
    }

    /// Makes the files; returns their names (for AlarmKit), or [] if the voice could not be made.
    static func make(apiKey: String, voice: String, name: String, wake: Date, planText: String,
                     leaveTime: Date?, musicFile: String) async -> [String] {
        let lines = texts(name: name, wake: wake, planText: planText, leaveTime: leaveTime)
        try? FileManager.default.createDirectory(at: soundsFolder, withIntermediateDirectories: true)
        let music = musicSamples(musicFile)
        var names: [String] = []
        for (i, line) in lines.enumerated() {
            guard let speech = await speak(line, apiKey: apiKey, voice: voice, urgency: i) else {
                DiagLog.add("ERROR voice alarm \(i): no speech")
                return []
            }
            let mixed = mix(voice: speech, music: music)
            let fileName = "kum_msg_\(i).wav"
            do {
                try PCM.wav(samples: mixed, sampleRate: Int(sampleRate)).write(to: soundsFolder.appendingPathComponent(fileName))
                names.append(fileName)
            } catch {
                DiagLog.add("ERROR voice alarm write: \(error.localizedDescription)")
                return []
            }
        }
        DiagLog.add("voice alarms ready: \(names.count)")
        return names
    }

    // MARK: Speech

    /// Hebrew speech from OpenAI's speech endpoint, as 24 kHz mono floats.
    private static func speak(_ text: String, apiKey: String, voice: String, urgency: Int) async -> [Float]? {
        guard let url = URL(string: "https://api.openai.com/v1/audio/speech") else { return nil }
        let tone = ["אנרגטי וחם", "דחוף ותקיף", "דחוף מאוד, כמו מפקד"][min(urgency, 2)]
        let body: [String: Any] = [
            "model": "gpt-4o-mini-tts",
            "voice": voice,
            "input": text,
            "instructions": "דבר בעברית ישראלית טבעית, בקול גברי, כמו מאמן כושר שמעיר מישהו בבוקר. טון \(tone). הגייה ברורה, הדגשה של השם.",
            "response_format": "pcm"
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200, data.count > 4800 else {
                DiagLog.add("ERROR speech http=\(code) " + (String(data: data.prefix(200), encoding: .utf8) ?? ""))
                return nil
            }
            return PCM.int16LEToFloat(data)
        } catch {
            DiagLog.add("ERROR speech: \(error.localizedDescription)")
            return nil
        }
    }

    // MARK: Mixing

    private static func musicSamples(_ file: String) -> [Float] {
        guard let buffer = AudioIO.effectBuffer(file), let ch = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
    }

    /// 2.5 s of music, the message, a short gap, the message again; music under it all.
    static func mix(voice: [Float], music: [Float]) -> [Float] {
        let v = resample(voice, from: 24_000, to: sampleRate)
        let intro = Int(2.5 * sampleRate)
        let gap = Int(1.2 * sampleRate)
        let total = min(Int(maxSeconds * sampleRate), intro + v.count * 2 + gap + Int(1.0 * sampleRate))
        var out = [Float](repeating: 0, count: total)
        // Music bed: full in the intro, quiet under the voice.
        if !music.isEmpty {
            for i in 0..<total {
                let gain: Float = i < intro ? 1.0 : 0.22
                out[i] += music[i % music.count] * gain
            }
        }
        // The message, twice.
        for start in [intro, intro + v.count + gap] {
            for j in 0..<v.count where start + j < total {
                out[start + j] += v[j] * 1.6
            }
        }
        // Normalise, short fade out.
        let peak = out.map(abs).max() ?? 1
        let scale = peak > 0 ? 0.97 / peak : 1
        let fade = Int(0.3 * sampleRate)
        for i in 0..<total {
            var s = out[i] * scale
            if i > total - fade { s *= Float(total - i) / Float(fade) }
            out[i] = s
        }
        return out
    }

    static func resample(_ input: [Float], from: Double, to: Double) -> [Float] {
        guard !input.isEmpty, from != to else { return input }
        let ratio = from / to
        let count = Int(Double(input.count) / ratio)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let pos = Double(i) * ratio
            let k = Int(pos)
            let t = Float(pos - Double(k))
            let a = input[min(k, input.count - 1)]
            let b = input[min(k + 1, input.count - 1)]
            out[i] = a + (b - a) * t
        }
        return out
    }
}

extension PCM {
    /// A 16-bit mono WAV file from float samples.
    static func wav(samples: [Float], sampleRate: Int) -> Data {
        var d = Data()
        let dataBytes = samples.count * 2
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
        var pcm = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            pcm[i] = Int16(max(-1, min(1, samples[i])) * 32767).littleEndian
        }
        pcm.withUnsafeBufferPointer { d.append(Data(buffer: $0)) }
        return d
    }
}
