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
        case .gentle: return "חם ומעודד, בלי צעקות. מתאים לבוקר רגוע."
        case .nudnik: return "חופר, מציק ועוקץ בהומור. לא נותן לך מנוח."
        case .merciless: return "קשוח ודרמטי, לחץ מקסימלי. בלי קללות, אבל בלי הנחות."
        }
    }

    /// Instruction text for the voice model.
    var promptLine: String {
        switch self {
        case .gentle:
            return "עדין וחם: מעודד, רגוע, עם חיוך. בלי צעקות, אבל עדיין לא מוותר."
        case .nudnik:
            return "נודניק אמיתי: חופר, מציק, עוקץ בהומור, לא נותן לו מנוח לרגע."
        case .merciless:
            return "בלי רחמים: קשוח, דרמטי, אנרגיה מטורפת ולחץ מקסימלי. בלי קללות ובלי להעליב באמת."
        }
    }
}

/// The two voices the realtime model recommends.
enum VoiceOption: String, CaseIterable, Identifiable {
    case marin, cedar
    var id: String { rawValue }
    var title: String {
        switch self {
        case .marin: return "מרין (נשי)"
        case .cedar: return "סידר (גברי)"
        }
    }
}

/// Which realtime model to use.
enum ModelOption: String, CaseIterable, Identifiable {
    case mini = "gpt-realtime-2.1-mini"
    case full = "gpt-realtime-2.1"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .mini: return "מהיר וחסכוני"
        case .full: return "חכם יותר, יקר יותר"
        }
    }
}

struct AppSettings: Codable, Equatable {
    var name: String = ""
    var voice: String = VoiceOption.cedar.rawValue
    var model: String = ModelOption.mini.rawValue
    var intensity: Intensity = .nudnik
    var repeatMinutes: Int = 3
    var chainMinutes: Int = 30
    var surpriseCheck: Bool = true
    var nightMode: Bool = true
    var onboarded: Bool = false

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "חבר" : trimmed
    }

    private static let key = "kum.settings.v1"

    static func load(from defaults: UserDefaults = .standard) -> AppSettings {
        guard let data = defaults.data(forKey: key),
              let value = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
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
