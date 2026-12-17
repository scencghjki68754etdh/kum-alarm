import CoreMotion
import Foundation

/// Is the phone lying still on the night table, or moving with him? Counts steps too.
/// The accelerometer needs no permission; steps need "Motion & Fitness" (asked in the settings,
/// never during the wake-up).
final class MotionSensor {
    private let motion = CMMotionManager()
    private let pedometer = CMPedometer()
    private let queue = OperationQueue()
    private let lock = NSLock()

    private var lastMovedAt = Date()
    private var steps = 0
    private var movedAtAll = false

    struct Snapshot: Equatable {
        /// Seconds since the phone last moved noticeably.
        let stillFor: Double
        let steps: Int
        let movedSinceStart: Bool
    }

    static var stepsAuthorized: Bool { CMPedometer.authorizationStatus() == .authorized }
    static var stepsUndetermined: Bool { CMPedometer.authorizationStatus() == .notDetermined }

    func start() {
        lock.lock()
        lastMovedAt = Date()
        steps = 0
        movedAtAll = false
        lock.unlock()
        if motion.isAccelerometerAvailable {
            motion.accelerometerUpdateInterval = 0.2
            motion.startAccelerometerUpdates(to: queue) { [weak self] data, _ in
                guard let self, let a = data?.acceleration else { return }
                // Deviation from gravity alone: picking up, carrying, walking.
                let g = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
                if MotionSensor.isMovement(gravityMagnitude: g) {
                    self.lock.lock()
                    self.lastMovedAt = Date()
                    self.movedAtAll = true
                    self.lock.unlock()
                }
            }
        }
        if CMPedometer.isStepCountingAvailable() && MotionSensor.stepsAuthorized {
            pedometer.startUpdates(from: Date()) { [weak self] data, _ in
                guard let self, let count = data?.numberOfSteps.intValue else { return }
                self.lock.lock()
                self.steps = count
                self.lock.unlock()
            }
        }
    }

    func stop() {
        motion.stopAccelerometerUpdates()
        pedometer.stopUpdates()
    }

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(stillFor: Date().timeIntervalSince(lastMovedAt), steps: steps, movedSinceStart: movedAtAll)
    }

    /// Asks once for step counting (shown in the settings and the first-run screen).
    static func requestStepsAccess(_ done: @escaping (Bool) -> Void) {
        guard CMPedometer.isStepCountingAvailable() else { done(false); return }
        let probe = CMPedometer()
        probe.queryPedometerData(from: Date().addingTimeInterval(-60), to: Date()) { _, _ in
            DispatchQueue.main.async { done(stepsAuthorized) }
        }
    }

    /// Pure rule (unit tested): a jolt of more than 0.12 g away from rest counts as movement.
    static func isMovement(gravityMagnitude g: Double) -> Bool {
        abs(g - 1.0) > 0.12
    }

    /// Words for the voice model.
    static func note(_ s: Snapshot) -> String {
        var parts: [String] = []
        if s.stillFor >= 30 {
            parts.append("הטלפון לא זז כבר \(Int(s.stillFor)) שניות (כנראה מונח ליד המיטה, והוא עוד שוכב)")
        } else if s.movedSinceStart {
            parts.append("הטלפון זז לאחרונה")
        }
        if s.steps > 0 { parts.append("נספרו \(s.steps) צעדים מאז תחילת ההשכמה") }
        return parts.isEmpty ? "" : "תנועה: " + parts.joined(separator: ", ") + "."
    }
}
