import XCTest
@testable import PostureCore

/// A person sitting well, as the camera sees them with shoulders in view.
private func tall(
    y: Double = 0.60, face: Double = 0.30, shoulders: Double = 0.55,
    neck: Double = 0.55, headSize: Double = 0.545, yaw: Double = 0
) -> CameraReading {
    CameraReading(faceCenterY: y, faceHeight: face, shoulderWidth: shoulders, neckRatio: neck,
                  headSizeRatio: headSize, shoulderTiltDegrees: 0, yawDegrees: yaw, rollDegrees: 0)
}

final class BodyRelativeTests: XCTestCase {
    let baseline = Baseline(camera: .init(tall()), head: nil)
    let thresholds = Thresholds()

    func testMovingTheLaptopIsNotASlump() throws {
        // Camera lower and further away: everything shifts in the frame, the body ratios hold.
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(y: 0.45, face: 0.24, shoulders: 0.44), head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.issues(), [])
        XCTAssertTrue(a.slumpIsBodyRelative)
        XCTAssertEqual(a.anchorRatio ?? 1, 0, accuracy: 0.001)
    }

    func testHeadSinkingTowardsShouldersIsASlump() throws {
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(neck: 0.55 * 0.82), head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.issues(), [.slumping])
        XCTAssertEqual(a.slump ?? 0, 0.18, accuracy: 0.001)
    }

    func testHeadForwardOfShouldersIsItsOwnIssue() throws {
        // Face bigger against the shoulders, shoulders where they were: only the head moved.
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(face: 0.345, headSize: 0.545 * 1.15), head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.issues(), [.headForward])
    }

    func testLeaningInUsesTheTorsoWhenVisible() throws {
        // Whole body 25% closer: shoulders and face grow together, ratios hold.
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(face: 0.375, shoulders: 0.6875), head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.issues(), [.leaningIn])
        XCTAssertEqual(a.anchorRatio ?? 1, 0, accuracy: 0.001)
    }

    func testLookingAwayIsPresentButNotJudged() throws {
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(y: 0.40, neck: 0.30, yaw: 45), head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertTrue(a.lookingAway)
        XCTAssertEqual(a.ratios, [:])
        XCTAssertNil(a.anchorRatio)
        XCTAssertEqual(a.score, 100)
    }

    func testCameraRollStandsInForAirPodsOnlyWhenTheyAreAbsent() throws {
        var reading = tall()
        reading.rollDegrees = 15
        let alone = try XCTUnwrap(PostureEvaluator.assess(
            camera: reading, head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(alone.issues(), [.headTilted])

        var both = baseline
        both.head = .init(pitchDegrees: 0, rollDegrees: 0)
        let withAirPods = try XCTUnwrap(PostureEvaluator.assess(
            camera: reading, head: HeadReading(pitchDegrees: 0, rollDegrees: 1), baseline: both, thresholds: thresholds))
        XCTAssertEqual(withAirPods.issues(), [])
        XCTAssertEqual(withAirPods.headRollDelta ?? 0, 1, accuracy: 0.001)
    }

    func testOlderBaselineFallsBackToTheFrame() throws {
        let old = Baseline(camera: .init(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: 0))
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: tall(y: 0.51), head: nil, baseline: old, thresholds: thresholds))
        XCTAssertEqual(a.issues(), [.slumping])
        XCTAssertFalse(a.slumpIsBodyRelative)
        XCTAssertNil(a.anchorRatio)
    }
}

final class BaselineTunerTests: XCTestCase {
    let thresholds = Thresholds()

    /// Runs the tuner for `seconds` at four updates a second and collects what it reports.
    private func run(
        _ tuner: inout BaselineTuner, _ baseline: inout Baseline, seconds: Double,
        camera: CameraReading?, head: HeadReading?
    ) -> [BaselineTuner.Event] {
        var events: [BaselineTuner.Event] = []
        for _ in 0..<Int(seconds * 4) {
            events += tuner.update(camera: camera, head: head, baseline: &baseline, thresholds: thresholds, dt: 0.25)
        }
        return events
    }

    func testAirPodsPutBackInAreReZeroedAgainstTheCamera() {
        var baseline = Baseline(camera: .init(tall()), head: .init(pitchDegrees: 0, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()

        // Out for a while, then back in sitting 11 degrees differently in the ears.
        _ = run(&tuner, &baseline, seconds: 8, camera: tall(), head: nil)
        let reseated = HeadReading(pitchDegrees: -11, rollDegrees: 4)
        let first = tuner.update(camera: tall(), head: reseated, baseline: &baseline, thresholds: thresholds, dt: 0.25)
        XCTAssertEqual(first, [])
        XCTAssertTrue(tuner.headNeedsSync, "not judged until re-zeroed")

        let events = run(&tuner, &baseline, seconds: 4, camera: tall(), head: reseated)
        XCTAssertEqual(events, [.headSynced])
        XCTAssertFalse(tuner.headNeedsSync)
        XCTAssertEqual(baseline.head?.pitchDegrees ?? 0, -11, accuracy: 0.2)
        XCTAssertEqual(baseline.head?.rollDegrees ?? 0, 4, accuracy: 0.2)
    }

    func testNoReZeroWhileTheCameraSeesASlouch() {
        var baseline = Baseline(camera: .init(tall()), head: .init(pitchDegrees: 0, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        _ = run(&tuner, &baseline, seconds: 8, camera: tall(), head: nil)

        let slouched = tall(neck: 0.55 * 0.8)
        let events = run(&tuner, &baseline, seconds: 20, camera: slouched, head: HeadReading(pitchDegrees: -25, rollDegrees: 0))
        XCTAssertEqual(events, [])
        XCTAssertTrue(tuner.headNeedsSync)
        XCTAssertEqual(baseline.head?.pitchDegrees, 0)
    }

    func testWithoutACameraTheOldZeroIsKept() {
        var baseline = Baseline(head: .init(pitchDegrees: 2, rollDegrees: 0))
        var tuner = BaselineTuner()
        let events = run(&tuner, &baseline, seconds: 1, camera: nil, head: HeadReading(pitchDegrees: -9, rollDegrees: 0))
        XCTAssertEqual(events, [])
        XCTAssertFalse(tuner.headNeedsSync)
        XCTAssertEqual(baseline.head?.pitchDegrees, 2)
    }

    func testAirPodsMissingFromTheBaselineAreLearned() {
        var baseline = Baseline(camera: .init(tall()))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let events = run(&tuner, &baseline, seconds: 4, camera: tall(), head: HeadReading(pitchDegrees: 6, rollDegrees: -2))
        XCTAssertEqual(events, [.headSynced])
        XCTAssertEqual(baseline.head?.pitchDegrees ?? 0, 6, accuracy: 0.2)
    }

    func testBodySignalsAreAddedToAnOlderBaseline() {
        var baseline = Baseline(camera: .init(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let events = run(&tuner, &baseline, seconds: 4, camera: tall(), head: nil)
        XCTAssertEqual(events, [.bodyLearned])
        XCTAssertEqual(baseline.camera?.neckRatio ?? 0, 0.55, accuracy: 0.001)
        XCTAssertEqual(baseline.camera?.headSizeRatio ?? 0, 0.545, accuracy: 0.001)
        XCTAssertEqual(baseline.camera?.shoulderWidth ?? 0, 0.55, accuracy: 0.001)
    }

    func testNothingIsLearnedWhileSlouching() {
        var baseline = Baseline(camera: .init(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let events = run(&tuner, &baseline, seconds: 10, camera: tall(y: 0.50, neck: 0.40), head: nil)
        XCTAssertEqual(events, [])
        XCTAssertNil(baseline.camera?.neckRatio)
    }

    func testCameraAddedLaterIsLearnedFromCalmAirPods() {
        var baseline = Baseline(head: .init(pitchDegrees: 0, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let events = run(&tuner, &baseline, seconds: 4, camera: tall(), head: HeadReading(pitchDegrees: 1, rollDegrees: 0))
        XCTAssertEqual(events, [.cameraLearned])
        XCTAssertEqual(baseline.camera?.faceHeight ?? 0, 0.30, accuracy: 0.001)
        XCTAssertEqual(baseline.camera?.neckRatio ?? 0, 0.55, accuracy: 0.001)
    }

    func testAMovedDeskIsAcceptedAfterAWhileButASlouchNeverIs() {
        var baseline = Baseline(camera: .init(tall()))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()

        // 30% closer with a straight spine.
        let closer = tall(face: 0.39, shoulders: 0.715)
        XCTAssertEqual(run(&tuner, &baseline, seconds: 100, camera: closer, head: nil), [])
        XCTAssertEqual(baseline.camera?.shoulderWidth ?? 0, 0.55, accuracy: 0.001)
        XCTAssertEqual(run(&tuner, &baseline, seconds: 25, camera: closer, head: nil), [.setupMoved])
        XCTAssertEqual(baseline.camera?.shoulderWidth ?? 0, 0.715, accuracy: 0.001)

        // An hour slumped: the anchors must not follow.
        let slumped = tall(face: 0.39, shoulders: 0.715, neck: 0.44)
        XCTAssertEqual(run(&tuner, &baseline, seconds: 3600, camera: slumped, head: nil), [])
        XCTAssertEqual(baseline.camera?.neckRatio ?? 0, 0.55, accuracy: 0.0001)
    }

    func testSmallOffsetsAreFollowedSlowly() {
        var baseline = Baseline(camera: .init(tall()), head: .init(pitchDegrees: 0, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let nudged = HeadReading(pitchDegrees: -5, rollDegrees: 0)
        _ = run(&tuner, &baseline, seconds: 30, camera: tall(), head: nudged)
        let early = baseline.head?.pitchDegrees ?? 0
        XCTAssertLessThan(early, -0.2)
        XCTAssertGreaterThan(early, -1.0, "half a minute should barely move it")
        _ = run(&tuner, &baseline, seconds: 1200, camera: tall(), head: nudged)
        XCTAssertEqual(baseline.head?.pitchDegrees ?? 0, -5, accuracy: 0.3)
    }

    func testHeadDownIsNotAbsorbedAsDrift() {
        var baseline = Baseline(camera: .init(tall()), head: .init(pitchDegrees: 0, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        _ = run(&tuner, &baseline, seconds: 1200, camera: tall(), head: HeadReading(pitchDegrees: -20, rollDegrees: 0))
        XCTAssertEqual(baseline.head?.pitchDegrees, 0)
    }
}

final class WornDetectorTests: XCTestCase {
    private let base = Baseline.Head(pitchDegrees: 0, rollDegrees: 0)

    func testAHeadIsNeverPerfectlyStill() {
        var detector = WornDetector()
        var worn = true
        for i in 0..<500 {
            let t = Double(i) / 25
            // Breathing: a slow sway of a fifth of a degree.
            worn = detector.add(pitch: -4 + 0.1 * sin(t * 1.6), roll: 1 + 0.05 * cos(t), at: t, baseline: base)
            XCTAssertTrue(worn, "at \(t)s")
        }
    }

    func testEarbudsOnTheDeskAreNoticedAndPickedUpAgain() {
        var detector = WornDetector()
        var t = 0.0
        // Worn, moving.
        for i in 0..<100 { t = Double(i) / 25; detector.add(pitch: sin(t * 2), roll: 0, at: t, baseline: base) }
        XCTAssertTrue(detector.isWorn)
        // Put down at a believable angle: dead still, sensor noise only.
        let down = t
        while t < down + 10 {
            t += 0.04
            detector.add(pitch: -12 + 0.01 * sin(t * 40), roll: 6, at: t, baseline: base)
        }
        XCTAssertFalse(detector.isWorn)
        // Picked up: movement proves a head at once.
        t += 0.04
        detector.add(pitch: -9, roll: 6, at: t, baseline: base)
        XCTAssertTrue(detector.isWorn)
    }

    func testAnImpossibleAngleIsNotAHead() {
        var detector = WornDetector()
        XCTAssertFalse(detector.add(pitch: 3, roll: 85, at: 0, baseline: base))
        XCTAssertFalse(detector.add(pitch: -80, roll: 0, at: 0.04, baseline: base))
        // Without a baseline there is nothing to compare with.
        var fresh = WornDetector()
        XCTAssertTrue(fresh.add(pitch: 3, roll: 85, at: 0, baseline: nil))
    }
}

final class SittingTrackerTests: XCTestCase {
    private func run(_ tracker: inout SittingTracker, minutes: Double, present: Bool, walking: Bool = false) -> [SittingTracker.Output] {
        (0..<Int(minutes * 60)).map { _ in tracker.update(present: present, walking: walking, dt: 1) }
    }

    func testRemindsAtTheLimitThenAgainLater() {
        var tracker = SittingTracker()
        let first = run(&tracker, minutes: 46, present: true)
        XCTAssertEqual(first.filter(\.shouldRemind).count, 1)
        XCTAssertEqual(first.firstIndex(where: \.shouldRemind), 45 * 60 - 1)
        XCTAssertTrue(first.last!.isOverdue)

        let later = run(&tracker, minutes: 20, present: true)
        XCTAssertEqual(later.filter(\.shouldRemind).count, 2, "every ten minutes while still seated")
    }

    func testLeaningOutOfViewPausesTheClockButIsNotABreak() {
        var tracker = SittingTracker()
        _ = run(&tracker, minutes: 30, present: true)
        let gone = run(&tracker, minutes: 1.5, present: false)
        XCTAssertNil(gone.compactMap(\.endedSit).first)
        XCTAssertEqual(gone.last!.sittingSeconds, 30 * 60)
        let back = run(&tracker, minutes: 1, present: true)
        XCTAssertEqual(back.last!.sittingSeconds, 31 * 60)
    }

    func testTwoMinutesAwayIsABreak() {
        var tracker = SittingTracker()
        _ = run(&tracker, minutes: 50, present: true)
        let gone = run(&tracker, minutes: 3, present: false)
        XCTAssertEqual(gone.compactMap(\.endedSit), [50 * 60])
        XCTAssertEqual(gone.last!.sittingSeconds, 0)
        XCTAssertFalse(gone.last!.isOverdue)
        // The next stretch gets its own reminder.
        XCTAssertEqual(run(&tracker, minutes: 46, present: true).filter(\.shouldRemind).count, 1)
    }

    func testAShortWalkIsABreakEvenWithAirPodsStillIn() {
        var tracker = SittingTracker()
        _ = run(&tracker, minutes: 40, present: true)
        let walk = run(&tracker, minutes: 0.5, present: true, walking: true)
        XCTAssertEqual(walk.compactMap(\.endedSit), [40 * 60])
        XCTAssertEqual(walk.firstIndex(where: { $0.endedSit != nil }), 19)
    }

    func testRemindersCanBeTurnedOff() {
        var tracker = SittingTracker()
        tracker.config.remindAfter = nil
        let outputs = run(&tracker, minutes: 120, present: true)
        XCTAssertFalse(outputs.contains(where: \.shouldRemind))
        XCTAssertFalse(outputs.last!.isOverdue)
        XCTAssertEqual(outputs.last!.sittingSeconds, 120 * 60)
    }
}

final class InsightsTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Paris")!
        return c
    }()

    private lazy var now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 18))!

    private func day(_ offset: Int) -> Date {
        calendar.date(byAdding: .day, value: -offset, to: now)!
    }

    func testNothingToSayWithoutData() {
        XCTAssertEqual(Insights.generate(history: StatsHistory(), now: now, calendar: calendar), [])
    }

    func testTrendAgainstLastWeek() {
        var history = StatsHistory()
        history.update(on: day(1), calendar: calendar) { $0.uprightSeconds = 8200; $0.slouchSeconds = 1800 }
        history.update(on: day(9), calendar: calendar) { $0.uprightSeconds = 7400; $0.slouchSeconds = 2600 }
        let insights = Insights.generate(history: history, now: now, calendar: calendar)
        XCTAssertEqual(insights, [Insight(kind: .trend(up: true), text: "82% upright this week, up 8 points on last week")])
    }

    func testWorstHourNeedsEnoughHoursAndARealGap() {
        var history = StatsHistory()
        // Three days, four hours each: 15:00 is clearly the bad one.
        for offset in 0..<3 {
            history.update(on: day(offset), calendar: calendar) { stats in
                for hour in [9, 10, 15, 16] {
                    let quality = hour == 15 ? 0.55 : 0.9
                    for quarter in 0..<4 {
                        stats.add(seconds: 900 * quality, status: .good, bucket: hour * 4 + quarter)
                        stats.add(seconds: 900 * (1 - quality), status: .slouching, bucket: hour * 4 + quarter)
                    }
                }
            }
        }
        let insights = Insights.generate(history: history, now: now, calendar: calendar)
        XCTAssertEqual(insights.first { $0.kind == .worstHour }?.text, "You slump most around 15:00 (55% upright)")

        // An even day has no worst hour worth mentioning.
        var even = StatsHistory()
        even.update(on: day(0), calendar: calendar) { stats in
            for bucket in 36..<60 { stats.add(seconds: 800, status: .good, bucket: bucket); stats.add(seconds: 100, status: .slouching, bucket: bucket) }
        }
        XCTAssertNil(Insights.generate(history: even, now: now, calendar: calendar).first { $0.kind == .worstHour })
    }

    func testMostCommonIssueAndLongestSit() {
        var history = StatsHistory()
        history.update(on: day(0), calendar: calendar) { stats in
            stats.add(seconds: 1500, status: .slouching, issue: .headDown)
            stats.add(seconds: 400, status: .slouching, issue: .leaningIn)
            stats.add(seconds: 240, status: .slipping, issue: .headDown)
            stats.longestSitSeconds = 95 * 60
        }
        let insights = Insights.generate(history: history, now: now, calendar: calendar)
        XCTAssertEqual(insights.map(\.text), [
            "Most common this week: head tilted down (29m)",
            "Longest stretch without a break today: 1h 35m",
        ])
    }

    func testNewStatsFieldsSurviveSaving() throws {
        var stats = DayStats()
        stats.add(seconds: 60, status: .slouching, bucket: 40, issue: .headForward)
        stats.breaks = 3
        stats.longestSitSeconds = 1234
        let copy = try JSONDecoder().decode(DayStats.self, from: JSONEncoder().encode(stats))
        XCTAssertEqual(copy, stats)
        XCTAssertEqual(copy.issueSeconds["headForward"], 60)
    }
}
