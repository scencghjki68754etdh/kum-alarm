import Foundation

/// What a conversation is for.
enum SessionKind: String, Codable {
    case wake      // the morning wake-up
    case check     // the surprise check a few minutes after
    case test      // a trial from the home screen; touches no alarms
}

/// Where the night is up to. Saved, so a killed app picks up where it was.
enum WakePhase: String, Codable {
    case armed      // waiting for the wake time
    case verified   // he proved he is up; waiting for the surprise check
    case done       // the check passed too
}

struct WakePlan: Codable, Equatable {
    var wakeTime: Date
    var planText: String
    var leaveTime: Date?
    var intensity: Intensity
    var phase: WakePhase = .armed
    var chainIDs: [UUID] = []
    var checkIDs: [UUID] = []
    var verifiedAt: Date?
    var checkDueAt: Date?
    var armedAt: Date?
    var lastReport: WakeReport?
    /// The talking alarm files made in the evening (in Library/Sounds), mildest first.
    var voiceFiles: [String]?

    private static let key = "kum.plan.v1"

    static func load(from defaults: UserDefaults = .standard) -> WakePlan? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WakePlan.self, from: data)
    }

    static func save(_ plan: WakePlan?, to defaults: UserDefaults = .standard) {
        if let plan, let data = try? JSONEncoder().encode(plan) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Pure timing rules (unit tested).
enum ChainPlanner {
    /// The alarm and its repeats: start, start+every, … up to start+duration.
    static func times(start: Date, everyMinutes: Int, forMinutes: Int) -> [Date] {
        let every = max(1, everyMinutes)
        let span = max(0, forMinutes)
        var result: [Date] = []
        var offset = 0
        while offset <= span {
            result.append(start.addingTimeInterval(TimeInterval(offset * 60)))
            offset += every
        }
        return result
    }

    /// The next time the clock shows hour:minute (today if still ahead, otherwise tomorrow).
    static func nextOccurrence(hour: Int, minute: Int, after now: Date, calendar: Calendar = .current) -> Date {
        var parts = calendar.dateComponents([.year, .month, .day], from: now)
        parts.hour = hour
        parts.minute = minute
        parts.second = 0
        let today = calendar.date(from: parts) ?? now
        if today > now.addingTimeInterval(30) { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today.addingTimeInterval(86_400)
    }

    /// Surprise check delay: between 12 and 18 minutes (morning grogginess usually lasts
    /// 15 to 30 minutes). `unit` is a random number in 0...1.
    static func checkDelay(unit: Double) -> TimeInterval {
        let u = min(1, max(0, unit))
        return (12 + 6 * u) * 60
    }

    /// A wake that was missed by more than this is stale and is dropped.
    static let staleAfter: TimeInterval = 6 * 3600
}

/// The app's own floor under the model's judgement: the model cannot release him too early.
enum WakeGuard {
    struct Requirement: Equatable {
        let answers: Int
        let seconds: TimeInterval
    }

    static func requirement(for kind: SessionKind) -> Requirement {
        switch kind {
        case .wake: return Requirement(answers: 3, seconds: 60)
        case .check: return Requirement(answers: 2, seconds: 20)
        case .test: return Requirement(answers: 1, seconds: 10)
        }
    }

    static func evaluate(kind: SessionKind, answers: Int, elapsed: TimeInterval) -> (accepted: Bool, message: String) {
        let need = requirement(for: kind)
        if answers < need.answers {
            return (false, "מוקדם מדי: היו רק \(answers) תשובות ברורות, וצריך לפחות \(need.answers). אל תשחרר אותו. המשך לבדוק, שאל עוד שאלה.")
        }
        if elapsed < need.seconds {
            return (false, "מוקדם מדי: עברו רק \(Int(elapsed)) שניות. המשך לדבר איתו ולבדוק שהוא באמת ער.")
        }
        return (true, "אושר. תגיד לו בוקר טוב בקצרה.")
    }
}

/// What the app measures in each of his answers. The voice model also hears the tone itself;
/// these numbers are a second, objective opinion, and only clear answers count.
struct VoiceAnalysis: Equatable {
    enum Loudness: Equatable { case weak, medium, strong }

    /// Seconds from the end of the voice to the start of his answer (0 if he cut in). nil = unknown.
    let latency: Double?
    /// How long he spoke, in seconds.
    let duration: Double
    /// Average microphone level while he spoke, 0...1.
    let level: Float

    var loudness: Loudness {
        if level >= 0.18 { return .strong }
        if level >= 0.06 { return .medium }
        return .weak
    }

    var quick: Bool { (latency ?? 0) <= 6 }
    var long: Bool { duration >= 0.6 }

    /// A clear answer: long enough, loud enough, and not after a long pause.
    var clear: Bool { long && loudness != .weak && quick }

    var loudnessText: String {
        switch loudness {
        case .weak: return "חלשה (נשמע כמו לחישה או מלמול מהמיטה)"
        case .medium: return "בינונית"
        case .strong: return "חזקה"
        }
    }

    /// The note the voice model gets after each answer.
    func note(clearCount: Int, required: Int) -> String {
        var parts: [String] = []
        if let latency { parts.append("זמן תגובה \(String(format: "%.1f", latency)) שניות" + (quick ? "" : " (איטי מאוד)")) }
        parts.append("משך \(String(format: "%.1f", duration)) שניות" + (long ? "" : " (קצר מדי)"))
        parts.append("עוצמה " + loudnessText)
        let verdict = clear ? "התשובה נספרה כברורה" : "התשובה לא נספרה"
        var text = "[מערכת: ניתוח הקול של התשובה: " + parts.joined(separator: ", ") + ". " + verdict
            + ". תשובות ברורות עד עכשיו: \(clearCount) מתוך \(required). תקשיב גם לטון שלו ותענה לו עכשיו."
        if clearCount >= required {
            text += " הוא כבר עמד בכל המדידות. אם התשובות שלו הגיוניות והוא נשמע ער, תקרא עכשיו לכלי confirm_awake, בלי לחפור עוד."
        }
        return text + "]"
    }
}

/// The stages of waking, shown live on the wake screen.
struct WakeProgress: Equatable {
    var clearAnswers = 0
    var required = 3
    /// He answered a thinking question correctly (reported by the voice model).
    var thinkingOK = false
    /// He said he is out of bed and gave a detail (reported by the voice model).
    var standingOK = false
    var steps = 0
    var stillFor: Double = 0
    var moved = false
    var lastLatency: Double?
    /// The on-screen reaction test (tap when the circle lights up).
    var reactionOK = false
    var reactionMs: Int?

    var voiceOK: Bool { clearAnswers >= required }
    /// Thinking: a correct answer to the voice's question, or a passed reaction test.
    var thinkingPassed: Bool { thinkingOK || reactionOK }
    /// Walking, or the phone moved in the last 20 seconds.
    var movingOK: Bool { steps >= 8 || (moved && stillFor < 20) }
    var passedCount: Int { [voiceOK, thinkingPassed, standingOK, movingOK].filter { $0 }.count }
}

/// Reaction test rules (unit tested). Morning-lenient version of the psychomotor vigilance test.
enum ReactionRule {
    static func median(_ ms: [Int]) -> Int? {
        guard !ms.isEmpty else { return nil }
        let s = ms.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    /// Passed: three taps, median under 600 ms, none slower than 1 s (a lapse).
    static func passed(_ ms: [Int]) -> Bool {
        guard ms.count >= 3, let m = median(ms) else { return false }
        return m <= 600 && (ms.max() ?? 0) <= 1000
    }
}

/// What the morning looked like, kept for the home screen.
struct WakeReport: Codable, Equatable {
    var startedAt: Date
    var passedAt: Date
    var answers: Int
    var clearAnswers: Int
    var nudges: Int
    var steps: Int
    var averageLatency: Double?

    var seconds: Int { max(0, Int(passedAt.timeIntervalSince(startedAt))) }

    /// "4 דקות ו-12 שניות" / "52 שניות".
    var durationText: String {
        let m = seconds / 60
        let s = seconds % 60
        if m == 0 { return "\(s) שניות" }
        if s == 0 { return HebrewTime.minutes(m) }
        return HebrewTime.minutes(m) + " ו-\(s) שניות"
    }
}

/// Offline fallback check: simple sums typed on screen.
struct MathChallenge: Equatable {
    let a: Int
    let b: Int
    var answer: Int { a + b }
    var question: String { "\(a) + \(b) = ?" }

    static func random<G: RandomNumberGenerator>(using rng: inout G) -> MathChallenge {
        MathChallenge(a: Int.random(in: 12...49, using: &rng), b: Int.random(in: 12...49, using: &rng))
    }

    func check(_ text: String) -> Bool {
        Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) == answer
    }
}
