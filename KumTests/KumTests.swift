import XCTest
@testable import Kum

final class ChainPlannerTests: XCTestCase {
    func testChainCoversTheWindowAtTheInterval() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        let times = ChainPlanner.times(start: start, everyMinutes: 3, forMinutes: 30)
        XCTAssertEqual(times.count, 11)
        XCTAssertEqual(times.first, start)
        XCTAssertEqual(times.last, start.addingTimeInterval(30 * 60))
        for (a, b) in zip(times, times.dropFirst()) {
            XCTAssertEqual(b.timeIntervalSince(a), 180, accuracy: 0.001)
        }
    }

    func testChainNeverEmptyAndGuardsBadInput() {
        let start = Date()
        XCTAssertEqual(ChainPlanner.times(start: start, everyMinutes: 0, forMinutes: 0), [start])
        XCTAssertEqual(ChainPlanner.times(start: start, everyMinutes: 5, forMinutes: -10), [start])
    }

    func testNextOccurrenceTodayOrTomorrow() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Jerusalem")!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 17, hour: 22, minute: 30))!
        let morning = ChainPlanner.nextOccurrence(hour: 8, minute: 0, after: now, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: morning), 18)
        XCTAssertEqual(cal.component(.hour, from: morning), 8)
        let later = ChainPlanner.nextOccurrence(hour: 23, minute: 15, after: now, calendar: cal)
        XCTAssertEqual(cal.component(.day, from: later), 17)
    }

    func testCheckDelayStaysBetweenTwelveAndEighteenMinutes() {
        XCTAssertEqual(ChainPlanner.checkDelay(unit: 0), 720, accuracy: 0.001)
        XCTAssertEqual(ChainPlanner.checkDelay(unit: 1), 1080, accuracy: 0.001)
        XCTAssertEqual(ChainPlanner.checkDelay(unit: 7), 1080, accuracy: 0.001)
        XCTAssertEqual(ChainPlanner.checkDelay(unit: -3), 720, accuracy: 0.001)
    }
}

final class WakeGuardTests: XCTestCase {
    func testWakeNeedsThreeAnswersAndAMinute() {
        XCTAssertFalse(WakeGuard.evaluate(kind: .wake, answers: 2, elapsed: 300).accepted)
        XCTAssertFalse(WakeGuard.evaluate(kind: .wake, answers: 5, elapsed: 30).accepted)
        XCTAssertTrue(WakeGuard.evaluate(kind: .wake, answers: 3, elapsed: 60).accepted)
    }

    func testCheckAndTestAreLighter() {
        XCTAssertTrue(WakeGuard.evaluate(kind: .check, answers: 2, elapsed: 20).accepted)
        XCTAssertFalse(WakeGuard.evaluate(kind: .check, answers: 1, elapsed: 60).accepted)
        XCTAssertTrue(WakeGuard.evaluate(kind: .test, answers: 1, elapsed: 10).accepted)
    }

    func testRefusalTellsTheModelToKeepGoing() {
        let r = WakeGuard.evaluate(kind: .wake, answers: 1, elapsed: 120)
        XCTAssertTrue(r.message.contains("מוקדם מדי"))
    }
}

final class PromptsTests: XCTestCase {
    private func context(_ kind: SessionKind, plan: String = "פגישה ב-9:30", leave: Date? = nil) -> Prompts.Context {
        let now = Date()
        return Prompts.Context(kind: kind, name: "ישראל", planText: plan,
                               wakeTime: now.addingTimeInterval(-5 * 60), leaveTime: leave,
                               intensity: .merciless, now: now)
    }

    func testWakeInstructionsCarryNamePlanAndRules() {
        let text = Prompts.instructions(context(.wake))
        XCTAssertTrue(text.contains("ישראל"))
        XCTAssertTrue(text.contains("פגישה ב-9:30"))
        XCTAssertTrue(text.contains("confirm_awake"))
        XCTAssertTrue(text.contains("מאחר"))
        XCTAssertTrue(text.contains(Intensity.merciless.promptLine))
    }

    func testEmptyPlanAsksHim() {
        let text = Prompts.instructions(context(.wake, plan: "  "))
        XCTAssertTrue(text.contains("לא סיפר"))
    }

    func testLeaveTimeCountdown() {
        let text = Prompts.instructions(context(.wake, leave: Date().addingTimeInterval(40 * 60)))
        XCTAssertTrue(text.contains("חייב לצאת"))
    }

    func testCheckAndTestHaveTheirOwnTask() {
        XCTAssertTrue(Prompts.instructions(context(.check)).contains("בדיקת פתע"))
        XCTAssertTrue(Prompts.instructions(context(.test)).contains("בדיקה של ההשכמה"))
    }

    func testNudgeMentionsLowVolumeOnlyWhenLow() {
        XCTAssertTrue(Prompts.nudge(silentSeconds: 7, attempt: 2, lowVolume: true).contains("הנמיך"))
        XCTAssertFalse(Prompts.nudge(silentSeconds: 7, attempt: 2, lowVolume: false).contains("הנמיך"))
    }

    func testOfflineLinesUseTheNameAndPlan() {
        let lines = Prompts.offlineLines(name: "ישראל", planText: "בנק", now: Date())
        XCTAssertTrue(lines.allSatisfy { $0.contains("ישראל") })
        XCTAssertTrue(lines.contains { $0.contains("בנק") })
    }
}

final class RealtimeTests: XCTestCase {
    func testParsesAudioDeltaCurrentAndBetaNames() {
        let b64 = Data([1, 0, 2, 0]).base64EncodedString()
        for type in ["response.output_audio.delta", "response.audio.delta"] {
            let event = RealtimeParser.parse("{\"type\":\"\(type)\",\"item_id\":\"it1\",\"delta\":\"\(b64)\"}")
            XCTAssertEqual(event, .audioDelta(itemID: "it1", data: Data([1, 0, 2, 0])))
        }
    }

    func testParsesFunctionCall() {
        let event = RealtimeParser.parse("{\"type\":\"response.function_call_arguments.done\",\"name\":\"confirm_awake\",\"call_id\":\"c9\",\"arguments\":\"{}\"}")
        XCTAssertEqual(event, .functionCall(name: "confirm_awake", callID: "c9", arguments: "{}"))
    }

    func testParsesErrorAndSpeech() {
        XCTAssertEqual(RealtimeParser.parse("{\"type\":\"error\",\"error\":{\"message\":\"bad\",\"code\":\"invalid_api_key\"}}"),
                       .error(message: "bad", code: "invalid_api_key", param: nil))
        XCTAssertEqual(RealtimeParser.parse("{\"type\":\"input_audio_buffer.speech_stopped\",\"audio_end_ms\":1500}"),
                       .speechStopped(audioEndMs: 1500))
        XCTAssertEqual(RealtimeParser.parse("{\"type\":\"response.done\",\"response\":{\"status\":\"completed\"}}"),
                       .responseDone(status: "completed"))
        XCTAssertNil(RealtimeParser.parse("{\"type\":\"rate_limits.updated\"}"))
        XCTAssertNil(RealtimeParser.parse("not json"))
    }

    func testSessionUpdateShape() throws {
        let msg = RealtimeMessages.sessionUpdate(instructions: "x", voice: "cedar", level: 0)
        XCTAssertEqual(msg["type"] as? String, "session.update")
        let session = try XCTUnwrap(msg["session"] as? [String: Any])
        XCTAssertEqual(session["type"] as? String, "realtime")
        let audio = try XCTUnwrap(session["audio"] as? [String: Any])
        let output = try XCTUnwrap(audio["output"] as? [String: Any])
        XCTAssertEqual(output["voice"] as? String, "cedar")
        let input = try XCTUnwrap(audio["input"] as? [String: Any])
        XCTAssertNotNil(input["transcription"])
        XCTAssertTrue(JSONSerialization.isValidJSONObject(msg))

        let later = RealtimeMessages.sessionUpdate(instructions: "x", voice: "cedar", level: 1)
        let laterInput = ((later["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any]
        XCTAssertEqual((laterInput?["transcription"] as? [String: Any])?["model"] as? String, "gpt-transcribe")
        XCTAssertEqual((input["transcription"] as? [String: Any])?["model"] as? String, "gpt-live-transcribe")

        let bare = RealtimeMessages.sessionUpdate(instructions: "x", voice: "cedar", level: 2)
        let bareInput = ((bare["session"] as? [String: Any])?["audio"] as? [String: Any])?["input"] as? [String: Any]
        XCTAssertNil(bareInput?["transcription"])
        XCTAssertNotNil((bareInput?["turn_detection"] as? [String: Any])?["threshold"])

        let minimal = RealtimeMessages.sessionUpdate(instructions: "x", voice: "ash", level: 3)
        let minimalSession = try XCTUnwrap(minimal["session"] as? [String: Any])
        let minimalInput = (minimalSession["audio"] as? [String: Any])?["input"] as? [String: Any]
        XCTAssertNil(minimalInput?["transcription"])
        XCTAssertNil((minimalInput?["turn_detection"] as? [String: Any])?["threshold"])
        XCTAssertEqual(((minimalSession["audio"] as? [String: Any])?["output"] as? [String: Any])?["voice"] as? String, "ash")
        XCTAssertNotNil(minimalSession["instructions"])
        XCTAssertNotNil(minimalSession["tools"])
    }

    /// The server refuses numbers with many decimal places (seen on the device: a threshold of
    /// 0.6 went out as 0.59999999999999998 and every session setting was rejected).
    func testSettingsHaveNoLongDecimals() throws {
        for level in 0...3 {
            let msg = RealtimeMessages.sessionUpdate(instructions: "x", voice: "cedar", level: level)
            let data = try JSONSerialization.data(withJSONObject: msg)
            let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            XCTAssertNil(text.range(of: #"\d\.\d{4,}"#, options: .regularExpression), "level \(level): \(text)")
            if level < 3 { XCTAssertTrue(text.contains("\"threshold\":0.5"), text) }
            if level < 3 { XCTAssertTrue(text.contains("\"interrupt_response\":false"), text) }
        }
    }

    func testEveryEventHasALogName() {
        XCTAssertEqual(RealtimeEvent.functionCall(name: "confirm_awake", callID: "c", arguments: "{}").logName, "function.confirm_awake")
        XCTAssertEqual(RealtimeEvent.error(message: "m", code: "x", param: "session.audio").logName, "error(x, session.audio)")
    }

    func testFunctionOutputIsJSONString() throws {
        let msg = RealtimeMessages.functionOutput(callID: "c1", accepted: false, message: "עוד לא")
        let item = try XCTUnwrap(msg["item"] as? [String: Any])
        let output = try XCTUnwrap(item["output"] as? String)
        let parsed = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
        XCTAssertEqual(parsed?["accepted"] as? Bool, false)
    }
}

final class VoiceAnalysisTests: XCTestCase {
    func testClearAnswerCounts() {
        let a = VoiceAnalysis(latency: 1.2, duration: 2.0, level: 0.25)
        XCTAssertTrue(a.clear)
        XCTAssertEqual(a.loudness, .strong)
        XCTAssertTrue(a.note(clearCount: 1, required: 3).contains("נספרה כברורה"))
    }

    func testMumbleWhisperOrSlowDoesNotCount() {
        XCTAssertFalse(VoiceAnalysis(latency: 1, duration: 0.3, level: 0.3).clear)      // too short
        XCTAssertFalse(VoiceAnalysis(latency: 1, duration: 2, level: 0.02).clear)       // whisper from bed
        XCTAssertFalse(VoiceAnalysis(latency: 9, duration: 2, level: 0.3).clear)        // long pause first
        XCTAssertTrue(VoiceAnalysis(latency: nil, duration: 1, level: 0.1).clear)       // unknown latency is not held against him
        XCTAssertTrue(VoiceAnalysis(latency: 9, duration: 2, level: 0.3).note(clearCount: 0, required: 3).contains("לא נספרה"))
        // Once he has met the numbers the model is told to release him, not to keep nagging.
        XCTAssertTrue(VoiceAnalysis(latency: 1, duration: 2, level: 0.3).note(clearCount: 3, required: 3).contains("confirm_awake"))
        XCTAssertFalse(VoiceAnalysis(latency: 1, duration: 2, level: 0.3).note(clearCount: 2, required: 3).contains("confirm_awake"))
        XCTAssertEqual(RealtimeParser.parse("{\"type\":\"conversation.item.input_audio_transcription.delta\",\"delta\":\"קמ\"}"),
                       .userTranscriptDelta("קמ"))
    }

    func testKickoffNamesHimAndSetsTheTone() {
        let text = Prompts.kickoff(kind: .wake, name: "ישראל", now: Date())
        XCTAssertTrue(text.contains("ישראל"))
        XCTAssertTrue(text.contains("בלי שיחת חולין"))
        XCTAssertTrue(Prompts.instructions(Prompts.Context(kind: .wake, name: "ישראל", planText: "", wakeTime: nil,
                                                           leaveTime: nil, intensity: .nudnik, now: Date())).contains("ניתוח הקול"))
    }
}

final class ProgressTests: XCTestCase {
    func testStagesCount() {
        var p = WakeProgress()
        XCTAssertEqual(p.passedCount, 0)
        p.clearAnswers = 3
        p.thinkingOK = true
        XCTAssertEqual(p.passedCount, 2)
        p.steps = 12
        XCTAssertTrue(p.movingOK)
        p.standingOK = true
        XCTAssertEqual(p.passedCount, 4)
    }

    func testMovingNeedsRecentMovementOrSteps() {
        XCTAssertFalse(WakeProgress(steps: 0, stillFor: 60, moved: true).movingOK)
        XCTAssertTrue(WakeProgress(steps: 0, stillFor: 5, moved: true).movingOK)
        XCTAssertFalse(WakeProgress(steps: 3, stillFor: 5, moved: false).movingOK)
    }

    func testReportDuration() {
        let start = Date()
        XCTAssertEqual(WakeReport(startedAt: start, passedAt: start.addingTimeInterval(52), answers: 3, clearAnswers: 3,
                                  nudges: 0, steps: 0, averageLatency: nil).durationText, "52 שניות")
        XCTAssertEqual(WakeReport(startedAt: start, passedAt: start.addingTimeInterval(252), answers: 3, clearAnswers: 3,
                                  nudges: 0, steps: 0, averageLatency: nil).durationText, "4 דקות ו-12 שניות")
    }
}

final class VoiceAlarmTests: XCTestCase {
    func testMessagesNameHimAndEscalate() {
        let wake = Calendar.current.date(bySettingHour: 7, minute: 30, second: 0, of: Date())!
        let t = VoiceAlarmMaker.texts(name: "ישראל", wake: wake, planText: "פגישה ב-9:30", leaveTime: nil)
        XCTAssertEqual(t.count, 3)
        XCTAssertTrue(t.allSatisfy { $0.contains("ישראל") })
        XCTAssertTrue(t[0].contains("7 וחצי"))
        XCTAssertTrue(t[0].contains("פגישה ב-9:30"))
    }

    func testMixFitsTheAlarmLimit() {
        let voice = [Float](repeating: 0.3, count: 24_000 * 12)      // 12 s of speech
        let music = [Float](repeating: 0.1, count: 44_100 * 30)
        let out = VoiceAlarmMaker.mix(voice: voice, music: music)
        XCTAssertLessThanOrEqual(Double(out.count) / 44_100, VoiceAlarmMaker.maxSeconds + 0.01)
        XCTAssertLessThanOrEqual(out.map(abs).max() ?? 0, 0.971)
        let wav = PCM.wav(samples: [0, 0.5, -0.5], sampleRate: 44_100)
        XCTAssertEqual(wav.count, 44 + 6)
    }
}

final class ReactionTests: XCTestCase {
    func testReactionRule() {
        XCTAssertTrue(ReactionRule.passed([420, 510, 380]))
        XCTAssertFalse(ReactionRule.passed([420, 510]))            // too few
        XCTAssertFalse(ReactionRule.passed([700, 650, 720]))       // slow
        XCTAssertFalse(ReactionRule.passed([400, 450, 1300]))      // one lapse
        XCTAssertEqual(ReactionRule.median([300, 500, 400]), 400)
        var p = WakeProgress()
        p.reactionOK = true
        XCTAssertTrue(p.thinkingPassed)
        XCTAssertEqual(p.passedCount, 1)
    }
}

final class MotionTests: XCTestCase {
    func testMovementRule() {
        XCTAssertFalse(MotionSensor.isMovement(gravityMagnitude: 1.0))     // lying still
        XCTAssertFalse(MotionSensor.isMovement(gravityMagnitude: 1.08))
        XCTAssertTrue(MotionSensor.isMovement(gravityMagnitude: 1.3))      // picked up, walking
        XCTAssertTrue(MotionSensor.isMovement(gravityMagnitude: 0.7))
    }

    func testMotionNoteForTheModel() {
        let still = MotionSensor.Snapshot(stillFor: 45, steps: 0, movedSinceStart: false)
        XCTAssertTrue(MotionSensor.note(still).contains("לא זז"))
        let walking = MotionSensor.Snapshot(stillFor: 2, steps: 14, movedSinceStart: true)
        XCTAssertTrue(MotionSensor.note(walking).contains("14 צעדים"))
        XCTAssertEqual(MotionSensor.note(MotionSensor.Snapshot(stillFor: 5, steps: 0, movedSinceStart: false)), "")
    }
}

final class PCMTests: XCTestCase {
    func testInt16ToFloat() {
        var d = Data()
        for v: Int16 in [0, 16384, -32768, 32767] {
            var le = v.littleEndian
            d.append(Data(bytes: &le, count: 2))
        }
        let f = PCM.int16LEToFloat(d)
        XCTAssertEqual(f.count, 4)
        XCTAssertEqual(f[0], 0, accuracy: 1e-6)
        XCTAssertEqual(f[1], 0.5, accuracy: 1e-4)
        XCTAssertEqual(f[2], -1, accuracy: 1e-6)
        XCTAssertEqual(f[3], 1, accuracy: 1e-4)
    }

    func testRMSAndLevel() {
        XCTAssertEqual(PCM.rms([0.5, -0.5, 0.5, -0.5]), 0.5, accuracy: 1e-6)
        XCTAssertEqual(PCM.rms([Float]()), 0)
        XCTAssertEqual(PCM.level(fromRMS: 1), 1)
        XCTAssertEqual(PCM.level(fromRMS: 0.1), 0.4, accuracy: 1e-6)
    }

    func testSilentWAVHeader() {
        let wav = PCM.silentWAV(seconds: 2, sampleRate: 8000)
        XCTAssertEqual(wav.count, 44 + 2 * 8000 * 2)
        XCTAssertEqual(String(data: wav.prefix(4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: wav.subdata(in: 8..<12), encoding: .ascii), "WAVE")
    }
}

final class SupportTests: XCTestCase {
    func testKeyMaskNeverShowsTheMiddle() {
        XCTAssertEqual(KeyMask.mask("sk-proj-abcdefghijklmnop4f2a"), "sk-…4f2a")
        XCTAssertEqual(KeyMask.mask("short"), "••••")
        XCTAssertEqual(KeyMask.mask(""), "")
    }

    func testProvisioningExpiry() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>ExpirationDate</key><date>2026-12-24T10:00:00Z</date></dict></plist>
        """
        var data = Data([0x30, 0x82, 0x01, 0x00, 0xFF])
        data.append(xml.data(using: .utf8)!)
        data.append(Data([0x00, 0xA0, 0x82]))
        let date = Provisioning.expirationDate(fromProfile: data)
        XCTAssertEqual(date, ISO8601DateFormatter().date(from: "2026-12-24T10:00:00Z"))
        XCTAssertNil(Provisioning.expirationDate(fromProfile: Data([1, 2, 3])))
    }

    func testHebrewDurations() {
        XCTAssertEqual(HebrewTime.until(0), "עכשיו")
        XCTAssertEqual(HebrewTime.until(60), "בעוד דקה")
        XCTAssertEqual(HebrewTime.until(2 * 3600), "בעוד שעתיים")
        XCTAssertEqual(HebrewTime.until(9 * 3600 + 12 * 60), "בעוד 9 שעות ו-12 דקות")
        XCTAssertEqual(HebrewTime.until(3600 + 60), "בעוד שעה ודקה")
    }

    func testMathChallenge() {
        var rng = SystemRandomNumberGenerator()
        let m = MathChallenge.random(using: &rng)
        XCTAssertTrue(m.check(" \(m.answer) "))
        XCTAssertFalse(m.check("\(m.answer + 1)"))
        XCTAssertFalse(m.check("abc"))
    }

    func testSettingsRoundTrip() {
        let defaults = UserDefaults(suiteName: "kum.tests.\(UUID().uuidString)")!
        var s = AppSettings()
        s.name = "ישראל"
        s.repeatMinutes = 2
        // The first load also applies the one-time 1.2 migration (larger model, music, denser chain).
        s.model = ModelOption.full.rawValue
        s.sound = .anthem
        s.chainMinutes = 45
        s.save(to: defaults)
        XCTAssertEqual(AppSettings.load(from: defaults), s)
        XCTAssertEqual(AppSettings().displayName, "חבר")
    }

    func testPlanRoundTrip() {
        let defaults = UserDefaults(suiteName: "kum.tests.\(UUID().uuidString)")!
        var p = WakePlan(wakeTime: Date(timeIntervalSince1970: 1_800_000_000), planText: "בנק", leaveTime: nil, intensity: .gentle)
        p.chainIDs = [UUID(), UUID()]
        WakePlan.save(p, to: defaults)
        XCTAssertEqual(WakePlan.load(from: defaults), p)
        WakePlan.save(nil, to: defaults)
        XCTAssertNil(WakePlan.load(from: defaults))
    }
}
