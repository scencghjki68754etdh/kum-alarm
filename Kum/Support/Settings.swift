import Foundation
import os

let kumLog = Logger(subsystem: "com.israel.kum", category: "app")

/// How hard the voice pushes. Stored with the plan and in the settings.
enum Intensity: String, Codable, CaseIterable, Identifiable {
    case gentle, nudnik, merciless

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gentle: return "עדין"
        case .nudnik: return "נודניק"
        case .merciless: return "בלי רחמים"
        }
    }

    var detail: String {
        switch self {
        case .gentle: return "רגוע ותומך, בלי צעקות. עדיין לא מוותר."
        case .nudnik: return "לחוץ ועקשן. חוזר על ההוראות שוב ושוב עד שאתה עומד."
        case .merciless: return "טון של מפקד, דחיפות מקסימלית. בלי קללות, אבל בלי הנחות."
        }
    }

    /// Instruction text for the voice model.
    var promptLine: String {
        switch self {
        case .gentle:
            return "רגוע ותומך: טון שקט ובטוח, בלי צעקות, אבל לא מוותר."
        case .nudnik:
            return "עקשן ולחוץ: חוזר על ההוראות שוב ושוב, דוחק בו כל הזמן, לא נותן לו לחזור לישון."
        case .merciless:
            return "מפקד: טון חד ודחוף, לחץ מקסימלי, משפטים קצרים כמו פקודות. בלי קללות ובלי העלבות."
        }
    }
}

/// Voices of the realtime model. Male voices first; cedar is the default.
enum VoiceOption: String, CaseIterable, Identifiable {
    case cedar, ash, echo, verse, marin
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cedar: return "סידר (גברי, ברירת מחדל)"
        case .ash: return "אש (גברי, עמוק)"
        case .echo: return "אקו (גברי, רך)"
        case .verse: return "ורס (גברי, אנרגטי)"
        case .marin: return "מרין (נשי)"
        }
    }
}

/// The alarm sound played by the app when the wake-up starts, and again when he goes quiet.
enum AlarmSound: String, CaseIterable, Identifiable {
    case anthem, pulse, deep, rise, classic, urgent
    var id: String { rawValue }
    var title: String {
        switch self {
        case .anthem: return "המנון בוקר"
        case .pulse: return "פעימה"
        case .deep: return "עמוק"
        case .rise: return "זריחה"
        case .classic: return "קלאסי"
        case .urgent: return "דחוף"
        }
    }
    var detail: String {
        switch self {
        case .anthem: return "מוזיקה אנרגטית בעוצמה מלאה מהשנייה הראשונה, תופים ונשיפה נמוכה"
        case .pulse: return "בס פועם ומוטיב השכמה שחוזר, דחוף אבל מוזיקלי"
        case .deep: return "צליל נמוך ועשיר, שבמחקרים העיר הכי טוב אנשים בשינה עמוקה. מומלץ"
        case .rise: return "פעמונים שעולים ומאיצים, ונגמרים בבהילות"
        case .classic: return "צפצוף של שעון דיגיטלי, הולך ומתחזק"
        case .urgent: return "צפירה בשני טונים, בלי רחמים"
        }
    }
    var icon: String {
        switch self {
        case .anthem: return "music.note"
        case .pulse: return "metronome.fill"
        case .deep: return "waveform.path"
        case .rise: return "sunrise.fill"
        case .classic: return "alarm.fill"
        case .urgent: return "light.beacon.max.fill"
        }
    }
    var fileName: String { "kum_\(rawValue).wav" }
}

/// Which realtime model to use.
enum ModelOption: String, CaseIterable, Identifiable {
    case mini = "gpt-realtime-2.1-mini"
    case full = "gpt-realtime-2.1"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mini: return "חסכוני (מבין עברית פחות טוב)"
        case .full: return "חכם (מומלץ)"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var name: String = ""
    var voice: String = VoiceOption.cedar.rawValue
    var model: String = ModelOption.full.rawValue
    var intensity: Intensity = .nudnik
    var repeatMinutes: Int = 2
    var chainMinutes: Int = 45
    var surpriseCheck: Bool = true
    var nightMode: Bool = true
    var onboarded: Bool = false
    /// Optional so settings saved by an older version still load.
    var alarmSoundRaw: String?

    var sound: AlarmSound {
        get { alarmSoundRaw.flatMap(AlarmSound.init(rawValue:)) ?? .anthem }
        set { alarmSoundRaw = newValue.rawValue }
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "חבר" : trimmed
    }

    private static let key = "kum.settings.v1"

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              var value = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        // Version 1.2 moves everyone once to the larger model: it understands Hebrew far better.
        let migrated = "kum.settings.model.v12"
        if !defaults.bool(forKey: migrated) {
            value.model = ModelOption.full.rawValue
            // ... and to the low tone that wakes deep sleepers best.
            value.sound = .anthem
            // ... and a denser, longer system alarm chain: it is the only thing that still rings
            // when the app was swiped away.
            value.repeatMinutes = min(value.repeatMinutes, 2)
            value.chainMinutes = max(value.chainMinutes, 45)
            defaults.set(true, forKey: migrated)
            value.save(to: defaults)
        }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.key)
        }
    }
}

/// Shows a secret without revealing it: "sk-…4f2a".
enum KeyMask {
    static func mask(_ key: String) -> String {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard k.count > 8 else { return k.isEmpty ? "" : "••••" }
        let prefix = k.hasPrefix("sk-") ? "sk-" : String(k.prefix(2))
        return prefix + "…" + String(k.suffix(4))
    }
}
