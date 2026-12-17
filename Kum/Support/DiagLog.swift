import Foundation
import os

/// The app's own diagnostic log: every step of the night and the wake-up, with exact times,
/// kept in a file (the device log keeps only seconds). The user copies it from the settings.
enum DiagLog {
    private static let queue = DispatchQueue(label: "com.israel.kum.diag")
    private static let maxBytes = 300_000

    static var url: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kum-diag.log")
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "dd/MM HH:mm:ss.SSS"
        return f
    }()

    static func add(_ text: String) {
        kumLog.notice("\(text, privacy: .public)")
        let line = formatter.string(from: Date()) + "  " + text + "\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil,
                              attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            }
            // Keep the newest part when it grows too big.
            if let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maxBytes,
               let all = try? Data(contentsOf: url) {
                try? all.suffix(maxBytes / 2).write(to: url)
            }
        }
    }

    static func read() -> String {
        queue.sync {
            (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
    }

    static func clear() {
        queue.sync {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
