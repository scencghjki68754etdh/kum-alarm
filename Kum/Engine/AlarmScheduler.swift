import ActivityKit
import AlarmKit
import AppIntents
import SwiftUI

struct KumAlarmMetadata: AlarmMetadata {}

/// System alarms (AlarmKit): they ring even on silent and even when the app was closed.
/// The wake-up is a chain of them; only passing the conversation cancels the rest.
@MainActor
final class AlarmScheduler {
    private let manager = AlarmManager.shared

    enum Access { case authorized, denied, notDetermined }

    var access: Access {
        switch manager.authorizationState {
        case .authorized: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    func requestAccess() async -> Bool {
        if access == .authorized { return true }
        do {
            let state = try await manager.requestAuthorization()
            return state == .authorized
        } catch {
            kumLog.error("alarm authorization failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Schedules one alarm per date. Returns their ids (to cancel later).
    /// `sound` is a file in the app bundle; nil keeps the iPhone's own loud alarm sound,
    /// which is the most reliable one.
    func schedule(at dates: [Date], title: String, sound: String?) async throws -> [UUID] {
        var ids: [UUID] = []
        do {
            for date in dates where date > Date() {
                let id = UUID()
                _ = try await manager.schedule(id: id, configuration: configuration(at: date, title: title, id: id, sound: sound))
                ids.append(id)
            }
        } catch {
            cancel(ids)
            throw error
        }
        kumLog.info("scheduled \(ids.count) alarms")
        return ids
    }

    func cancel(_ ids: [UUID]) {
        for id in ids {
            try? manager.stop(id: id)
            try? manager.cancel(id: id)
        }
    }

    /// Ids of this app's alarms that the system still holds.
    var pendingIDs: Set<UUID> {
        let alarms: [Alarm] = (try? manager.alarms) ?? []
        return Set(alarms.map(\.id))
    }

    /// One button only. "Stop" does not let him off: it opens the app, and the voice starts.
    private func configuration(at date: Date, title: String, id: UUID, sound: String?) -> AlarmManager.AlarmConfiguration<KumAlarmMetadata> {
        let alert: AlarmPresentation.Alert
        if #available(iOS 27.0, *) {
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title),
                                            secondaryButton: nil,
                                            secondaryButtonBehavior: nil)
        } else {
            let stop = AlarmButton(text: "עצור", textColor: .white, systemImageName: "stop.circle")
            alert = AlarmPresentation.Alert(title: LocalizedStringResource(stringLiteral: title),
                                            stopButton: stop,
                                            secondaryButton: nil,
                                            secondaryButtonBehavior: nil)
        }
        let attributes = AlarmAttributes<KumAlarmMetadata>(presentation: AlarmPresentation(alert: alert),
                                                          metadata: KumAlarmMetadata(),
                                                          tintColor: Theme.accent)
        let alertSound: AlertConfiguration.AlertSound = sound.map { .named($0) } ?? .default
        return .alarm(schedule: .fixed(date),
                      attributes: attributes,
                      stopIntent: OpenKumIntent(alarmID: id.uuidString),
                      secondaryIntent: nil,
                      sound: alertSound)
    }
}

/// Runs when the alarm is stopped: opens the app, which starts the conversation at once.
struct OpenKumIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "פתח את קום"
    static var description = IntentDescription("פותח את השעון המעורר ומתחיל לדבר")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "alarmID")
    var alarmID: String

    init(alarmID: String) { self.alarmID = alarmID }
    init() { self.alarmID = "" }

    func perform() async throws -> some IntentResult {
        await MainActor.run { AppModel.shared.evaluate(reason: "alarm button") }
        return .result()
    }
}
