import XCTest
@testable import PostureCore

final class FeatureTests: XCTestCase {
    // MARK: Blinks

    /// Plays openness at 15 a second. Blinks last `blink` seconds, starting every `every` seconds.
    private func countBlinks(seconds: Double, every: Double, blink: Double, open: Double = 0.32, shut: Double = 0.15) -> Int {
        var d = BlinkDetector()
        var count = 0
        for i in 0..<Int(seconds * 15) {
            let t = Double(i) / 15
            let closed = t > 1 && t.truncatingRemainder(dividingBy: every) < blink
            let noise = sin(Double(i) * 12.9) * 0.012
            if d.add(openness: (closed ? shut : open) + noise, at: t) { count += 1 }
        }
        return count
    }

    func testBlinksAreCounted() {
        XCTAssertEqual(Double(countBlinks(seconds: 60, every: 4, blink: 0.2)), 14, accuracy: 1)
        XCTAssertEqual(Double(countBlinks(seconds: 60, every: 4, blink: 0.2, open: 0.5, shut: 0.3)), 14, accuracy: 1)
    }

    func testNoiseAndLookingDownAreNotBlinks() {
        XCTAssertEqual(countBlinks(seconds: 60, every: 1000, blink: 0), 0)
        XCTAssertLessThanOrEqual(countBlinks(seconds: 60, every: 12, blink: 5, shut: 0.2), 1)
    }

    func testTenFastBlinksAreTen() {
        var d = BlinkDetector()
        var count = 0
        for i in 0..<300 {
            let t = Double(i) / 15
            // Two a second, the eye reopening only part of the way in between.
            let burst = t >= 10 && t < 15
            let phase = (t - 10).truncatingRemainder(dividingBy: 0.5)
            if d.add(openness: !burst ? 0.30 : (phase < 0.27 ? 0.17 : 0.245), at: t) { count += 1 }
        }
        XCTAssertEqual(Double(count), 10, accuracy: 1)
    }

    func testGlitchesDoNotHideBlinks() {
        var d = BlinkDetector()
        var count = 0
        for i in 0..<900 {
            let t = Double(i) / 15
            let glitch = t > 10 && t < 12
            let shut = t > 1 && t.truncatingRemainder(dividingBy: 4) < 0.2
            if d.add(openness: glitch ? 1.6 : (shut ? 0.17 : 0.32), at: t) { count += 1 }
        }
        XCTAssertEqual(Double(count), 14, accuracy: 1)
    }

    /// Replays a recording made with diagnostics on: `EYE_TRACE=/path/to/eyes.json swift test`.
    func testRecordedTrace() throws {
        guard let path = ProcessInfo.processInfo.environment["EYE_TRACE"] else { throw XCTSkip("no recording given") }
        let trace = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [[Double]])
        var d = BlinkDetector()
        let blinks = trace.filter { d.add(openness: $0[1], at: $0[0]) }.map { String(format: "%.1f", $0[0] - trace[0][0]) }
        print("TRACE \(blinks.count) blinks at \(blinks)")
    }

    // MARK: Eye care

    private func run(_ eyes: inout EyeCare, seconds: Double, atScreen: Bool, perMinute: Double = 15) -> [EyeCare.Event] {
        var events: [EyeCare.Event] = []
        var due = 0.0
        for _ in 0..<Int(seconds * 4) {
            due += perMinute / 60 / 4
            let blinks = Int(due)
            due -= Double(blinks)
            events += eyes.update(atScreen: atScreen, eyesWatched: atScreen, blinks: blinks, dt: 0.25)
        }
        return events
    }

    func testLooksAwayAfterTwentyMinutesThenSnoozes() {
        var eyes = EyeCare()
        XCTAssertEqual(run(&eyes, seconds: 19.9 * 60, atScreen: true), [])
        XCTAssertEqual(run(&eyes, seconds: 60, atScreen: true), [.lookAway])
        XCTAssertEqual(run(&eyes, seconds: 3 * 60, atScreen: true), [])
        XCTAssertEqual(run(&eyes, seconds: 2 * 60, atScreen: true), [.lookAway])
        XCTAssertEqual(run(&eyes, seconds: 25, atScreen: false), [.rested])
        XCTAssertEqual(eyes.screenSeconds, 0)
    }

    func testAGlanceAwayIsNotARest() {
        var eyes = EyeCare()
        _ = run(&eyes, seconds: 600, atScreen: true)
        XCTAssertEqual(run(&eyes, seconds: 10, atScreen: false), [])
        XCTAssertGreaterThan(eyes.screenSeconds, 590)
    }

    func testStaringIsMeasuredAgainstTheirOwnRate() {
        var eyes = EyeCare()
        eyes.config.breakAfter = nil
        XCTAssertEqual(run(&eyes, seconds: 20 * 60, atScreen: true, perMinute: 14), [])
        XCTAssertEqual(eyes.blinksPerMinute ?? 0, 14, accuracy: 1.5)
        XCTAssertEqual(run(&eyes, seconds: 4 * 60, atScreen: true, perMinute: 3), [.staring])
        // Someone who always blinks little is not nagged.
        var calm = EyeCare()
        calm.config.breakAfter = nil
        XCTAssertEqual(run(&calm, seconds: 40 * 60, atScreen: true, perMinute: 5), [])
    }

    // MARK: Blur

    func testBlurCreepsInAndClearsFast() {
        var blur = ScreenBlurRamp()
        for _ in 0..<12 { XCTAssertEqual(blur.update(isBad: true, allowed: true, dt: 0.25), 0) }
        for _ in 0..<100 { _ = blur.update(isBad: true, allowed: true, dt: 0.25) }
        XCTAssertEqual(blur.level, 0.9, accuracy: 0.001)
        for _ in 0..<4 { _ = blur.update(isBad: false, allowed: true, dt: 0.25) }
        XCTAssertEqual(blur.level, 0)
        for _ in 0..<100 { XCTAssertEqual(blur.update(isBad: true, allowed: false, dt: 0.25), 0) }
    }

    // MARK: Prediction

    func testWarnsBeforeTheUsualTimeOncePerSit() {
        var p = SlouchPredictor(onsets: [24, 25, 26, 25, 27])
        var warnings: [(Double, SlouchPredictor.Warning)] = []
        for i in 1...(40 * 60) {
            if let w = p.update(sitting: Double(i), ratio: 0.1, slouchConfirmed: false, dt: 1) { warnings.append((Double(i) / 60, w)) }
        }
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings.first?.0 ?? 0, 23, accuracy: 0.1)
        XCTAssertEqual(warnings.first?.1, .usualTime(minutes: 25))
    }

    func testLearnsOneOnsetPerSitAndNeedsAgreement() {
        var p = SlouchPredictor()
        for sit in 0..<5 {
            _ = p.update(sitting: 0, ratio: 0.1, slouchConfirmed: false, dt: 1)
            _ = p.update(sitting: 1200 + Double(sit) * 30, ratio: 1.2, slouchConfirmed: true, dt: 1)
            _ = p.update(sitting: 1500, ratio: 1.2, slouchConfirmed: true, dt: 1)
        }
        XCTAssertEqual(p.onsets.count, 5)
        XCTAssertEqual(p.usualMinutes ?? 0, 21, accuracy: 0.6)
        XCTAssertNil(SlouchPredictor(onsets: [2, 60, 8, 90, 30, 45]).usualMinutes)
    }

    func testNoticesASlowSink() {
        var p = SlouchPredictor()
        var warnedAt: Double?
        for i in 0..<600 {
            let ratio = min(0.2 + Double(i) * 0.002, 0.99)
            if p.update(sitting: Double(i + 1), ratio: ratio, slouchConfirmed: false, dt: 1) == .sinking { warnedAt = warnedAt ?? ratio }
        }
        XCTAssertNotNil(warnedAt)
        XCTAssertLessThan(warnedAt ?? 1, 0.95)
        var steady = SlouchPredictor()
        for i in 0..<900 { XCTAssertNil(steady.update(sitting: Double(i + 1), ratio: 0.6, slouchConfirmed: false, dt: 1)) }
    }

    // MARK: Focus and locking

    func testDeepWorkStartsEndsAndIsCapped() {
        var f = FocusGuard()
        func run(_ s: Int, _ at: Bool = true, idle: Double = 1) { for _ in 0..<s { f.update(atScreen: at, inputIdle: idle, dt: 1) } }
        run(590); XCTAssertFalse(f.isDeep)
        run(15); XCTAssertTrue(f.isDeep)
        run(10, false); XCTAssertTrue(f.isDeep)
        run(5); run(25, false); XCTAssertFalse(f.isDeep)
        run(610); XCTAssertTrue(f.isDeep)
        run(1, idle: 100); XCTAssertFalse(f.isDeep)
        run(601); run(25 * 60); XCTAssertFalse(f.isDeep)
    }

    func testLocksOnlyAnEmptyUntouchedDesk() {
        var w = WalkAwayLock()
        func go(_ s: Int, present: Bool, idle: (Int) -> Double, awake: Bool = false) -> [WalkAwayLock.Output] {
            (0..<s).map { w.update(present: present, inputIdle: idle($0), keepAwake: awake, dt: 1) }
        }
        // Never seen anyone: a covered camera.
        XCTAssertFalse(go(100, present: false, idle: { Double($0) }).contains { $0 != .stay })
        _ = go(40, present: true, idle: { _ in 0 })
        // Out of view but typing, or a film playing.
        XCTAssertFalse(go(100, present: false, idle: { _ in 1 }).contains { $0 != .stay })
        XCTAssertFalse(go(100, present: false, idle: { Double($0 + 50) }, awake: true).contains { $0 != .stay })
        let gone = go(32, present: false, idle: { Double($0 + 50) })
        XCTAssertEqual(gone.firstIndex { $0 != .stay }, 19)
        XCTAssertEqual(gone.firstIndex(of: .lock), 29)
        XCTAssertEqual(gone.filter { $0 == .lock }.count, 1)
    }

    func testTouchingTheMacCancelsTheCountdown() {
        var w = WalkAwayLock()
        for _ in 0..<40 { _ = w.update(present: true, inputIdle: 0, keepAwake: false, dt: 1) }
        for i in 0..<25 { _ = w.update(present: false, inputIdle: Double(i + 5), keepAwake: false, dt: 1) }
        XCTAssertEqual(w.update(present: false, inputIdle: 0.2, keepAwake: false, dt: 1), .stay)
    }

    // MARK: Tension

    func testZones() {
        func zone(_ tips: [(Double, Double)]) -> TensionKind? {
            let palm = [(0.5, 0.28), (0.52, 0.27), (0.48, 0.29), (0.5, 0.25)].map { HandAtFace.Point(x: $0.0, y: $0.1) }
            let t = tips.map { HandAtFace.Point(x: $0.0, y: $0.1) }
            return HandAtFace.zone(joints: palm + t, tips: t, faceX: 0.5, faceWidth: 0.2, faceBottom: 0.3, faceHeight: 0.25)
        }
        XCTAssertEqual(zone([(0.5, 0.35)]), .mouth)
        XCTAssertEqual(zone([(0.59, 0.36), (0.6, 0.34)]), .jaw)
        XCTAssertEqual(zone([(0.5, 0.45), (0.53, 0.47)]), .face)
        XCTAssertNil(HandAtFace.zone(joints: [], tips: [], faceX: 0.5, faceWidth: 0.2, faceBottom: 0.3, faceHeight: 0.25))
    }

    func testEpisodesAreCountedOnce() {
        var r = TensionRadar()
        var total = 0.0, started = 0
        func run(_ n: Int, _ active: Set<TensionKind>) {
            for _ in 0..<n { let o = r.update(active: active, dt: 0.25); total += o.seconds[.mouth] ?? 0; started += o.started.count }
        }
        run(2, [.mouth]); run(40, [])
        XCTAssertEqual(started, 0)
        run(20, [.mouth]); run(4, []); run(20, [.mouth])
        XCTAssertEqual(started, 1)
        XCTAssertEqual(total, 10, accuracy: 0.3)
    }

    func testRaisedShouldersAreNotASlump() {
        let base = Baseline.Camera(faceCenterY: 0.6, faceHeight: 0.25, shoulderWidth: 0.5, neckRatio: 0.55)
        var seen = CameraReading(faceCenterY: 0.6, faceHeight: 0.25, shoulderWidth: 0.5, neckRatio: 0.47)
        XCTAssertTrue(TensionRadar.shouldersRaised(camera: seen, baseline: base))
        seen.faceCenterY = 0.55
        XCTAssertFalse(TensionRadar.shouldersRaised(camera: seen, baseline: base))
    }

    func testTenseAppIsFound() {
        var day = DayStats()
        day.appSeconds = ["Mail": 3600, "Xcode": 3600]
        day.tensionByApp = ["Mail": 300, "Xcode": 60]
        day.tensionSeconds = ["mouth": 360]
        XCTAssertEqual(Insights.tension(in: [day])?.text, "Mail makes you tense: fingers at your mouth, 5.0× more than elsewhere")
        XCTAssertNil(Insights.tension(in: [DayStats()]))
    }

    // MARK: Stretching

    func testAFullStretchIsFollowed() {
        var c = StretchCoach()
        func go(_ s: Double, roll: Double = 0, yaw: Double = 0, pitch: Double = 0) -> Int {
            (0..<Int(s * 4)).filter { _ in c.update(pose: .init(roll: 5 + roll, yaw: 100 + yaw, pitch: -10 + pitch), dt: 0.25) }.count
        }
        _ = go(2)
        XCTAssertEqual(c.phase, .go)
        XCTAssertEqual(go(4, roll: 22), 1)
        _ = go(1)
        // The same side again does not count.
        XCTAssertEqual(go(4, roll: 22), 0)
        for side in [-22.0, 22, -22] { XCTAssertEqual(go(4, roll: side), 1); _ = go(1) }
        XCTAssertEqual(c.exercise, .turn)
        for side in [-40.0, 40, -40, 40] { XCTAssertEqual(go(4, yaw: side), 1); _ = go(1) }
        XCTAssertEqual(c.exercise, .chin)
        for _ in 0..<2 { XCTAssertEqual(go(4, pitch: -25), 1); _ = go(1) }
        XCTAssertEqual(c.phase, .done)
        XCTAssertEqual(c.completed, 10)
    }

    func testAShortStretchDoesNotCount() {
        var c = StretchCoach()
        for _ in 0..<8 { _ = c.update(pose: .init(roll: 0, yaw: 0, pitch: 0), dt: 0.25) }
        for _ in 0..<8 { XCTAssertFalse(c.update(pose: .init(roll: 25, yaw: 0, pitch: 0), dt: 0.25)) }
        XCTAssertFalse(c.update(pose: .init(roll: 0, yaw: 0, pitch: 0), dt: 0.25))
        XCTAssertEqual(c.reps, 0)
    }

    // MARK: Saving

    func testNewStatsSurviveSavingAndOldDaysLoad() throws {
        var day = DayStats()
        day.blinks = 12
        day.tensionByApp = ["Mail": 4]
        day.focusSeconds = 9
        XCTAssertEqual(try JSONDecoder().decode(DayStats.self, from: JSONEncoder().encode(day)), day)
        XCTAssertEqual(try JSONDecoder().decode(DayStats.self, from: Data(#"{"uprightSeconds":5}"#.utf8)).blinks, 0)
    }
}
