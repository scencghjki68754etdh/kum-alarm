import Foundation

/// Reads the signing expiry of a sideloaded app (free Apple ID: 7 days).
/// When it passes, iOS refuses to open the app, and its alarms can no longer start a conversation.
enum Provisioning {
    static func expirationDate(fromProfile data: Data) -> Date? {
        guard let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              start.lowerBound < end.upperBound else { return nil }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xml.data(using: .isoLatin1),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }

    /// nil when the app has no embedded profile (simulator, App Store).
    static var appExpiration: Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expirationDate(fromProfile: data)
    }
}

/// Hebrew wording for durations and times.
enum HebrewTime {
    static let locale = Locale(identifier: "he_IL")

    static func clock(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    static func dayLine(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateFormat = "EEEE, d בMMMM"
        let day = f.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return "היום · " + day }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return "מחר · " + day }
        return day
    }

    static func hours(_ h: Int) -> String {
        switch h {
        case 1: return "שעה"
        case 2: return "שעתיים"
        default: return "\(h) שעות"
        }
    }

    static func minutes(_ m: Int) -> String {
        m == 1 ? "דקה" : "\(m) דקות"
    }

    /// "בעוד 9 שעות ו-12 דקות", "בעוד דקה", "עכשיו".
    static func until(_ interval: TimeInterval) -> String {
        let total = Int((interval / 60).rounded(.up))
        if total <= 0 { return "עכשיו" }
        let h = total / 60
        let m = total % 60
        if h == 0 { return "בעוד " + minutes(m) }
        if m == 0 { return "בעוד " + hours(h) }
        // "ו-12 דקות" with a number, "ודקה" with a word.
        return "בעוד " + hours(h) + (m == 1 ? " ו" : " ו-") + minutes(m)
    }
}
