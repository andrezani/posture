import XCTest
@testable import PostureCore

final class PostureEvaluatorTests: XCTestCase {
    let baseline = Baseline(
        camera: .init(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: 1),
        head: .init(pitchDegrees: -5, rollDegrees: 2)
    )
    let thresholds = Thresholds()

    func testOnBaselineScoresPerfect() throws {
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: 1),
            head: HeadReading(pitchDegrees: -5, rollDegrees: 2),
            baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.score, 100)
        XCTAssertEqual(a.issues(), [])
    }

    func testHeadDownIsFlaggedButHeadUpIsNot() throws {
        let down = try XCTUnwrap(PostureEvaluator.assess(
            camera: nil, head: HeadReading(pitchDegrees: -25, rollDegrees: 2),
            baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(down.issues(), [.headDown])
        XCTAssertEqual(down.headPitchDelta ?? 0, -20, accuracy: 0.001)

        let up = try XCTUnwrap(PostureEvaluator.assess(
            camera: nil, head: HeadReading(pitchDegrees: 20, rollDegrees: 2),
            baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(up.issues(), [])
    }

    func testHeadRollEitherWay() throws {
        for roll in [-12.0, 16.0] {
            let a = try XCTUnwrap(PostureEvaluator.assess(
                camera: nil, head: HeadReading(pitchDegrees: -5, rollDegrees: roll),
                baseline: baseline, thresholds: thresholds))
            XCTAssertEqual(a.issues(), [.headTilted], "roll \(roll)")
        }
    }

    func testSlumpAndLeanFromCamera() throws {
        // Head 0.09 lower = 0.3 face heights (limit 0.22); face 25% bigger (limit 18%).
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.51, faceHeight: 0.375, shoulderTiltDegrees: 1),
            head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(Set(a.issues()), [.slumping, .leaningIn])
        XCTAssertLessThan(a.score, 50)
    }

    func testSittingTallerOrFurtherIsFine() throws {
        let a = try XCTUnwrap(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.70, faceHeight: 0.22, shoulderTiltDegrees: 1),
            head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(a.score, 100)
    }

    func testShoulderTiltNeedsBothReadingAndBaseline() throws {
        let tilted = try XCTUnwrap(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: -9),
            head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertEqual(tilted.issues(), [.shouldersUneven])

        let hidden = try XCTUnwrap(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.60, faceHeight: 0.30, shoulderTiltDegrees: nil),
            head: nil, baseline: baseline, thresholds: thresholds))
        XCTAssertNil(hidden.ratios[.shouldersUneven])
    }

    func testNoMatchingBaselineGivesNil() {
        let headOnly = Baseline(head: .init(pitchDegrees: 0, rollDegrees: 0))
        XCTAssertNil(PostureEvaluator.assess(
            camera: CameraReading(faceCenterY: 0.5, faceHeight: 0.3), head: nil,
            baseline: headOnly, thresholds: thresholds))
        XCTAssertNil(PostureEvaluator.assess(
            camera: nil, head: nil, baseline: baseline, thresholds: thresholds))
    }

    func testSensitivityScalesLimits() throws {
        let reading = HeadReading(pitchDegrees: -5 - 12, rollDegrees: 2)
        let strict = try XCTUnwrap(PostureEvaluator.assess(
            camera: nil, head: reading, baseline: baseline, thresholds: Thresholds(sensitivity: .strict)))
        let relaxed = try XCTUnwrap(PostureEvaluator.assess(
            camera: nil, head: reading, baseline: baseline, thresholds: Thresholds(sensitivity: .relaxed)))
        XCTAssertEqual(strict.issues(), [.headDown])
        XCTAssertEqual(relaxed.issues(), [])
    }
}

final class PostureMonitorTests: XCTestCase {
    func assessment(_ ratio: Double) -> Assessment {
        Assessment(ratios: [.headDown: ratio])
    }

    func testNudgesOnlyAfterDelayThenRepeats() {
        var monitor = PostureMonitor()
        XCTAssertEqual(monitor.update(assessment: assessment(0.2), now: 0).status, .good)

        let start = monitor.update(assessment: assessment(1.3), now: 1)
        XCTAssertEqual(start.status, .slipping)
        XCTAssertFalse(start.shouldNudge)
        XCTAssertEqual(start.issues, [.headDown])

        XCTAssertFalse(monitor.update(assessment: assessment(1.3), now: 10.5).shouldNudge)

        let first = monitor.update(assessment: assessment(1.3), now: 11)
        XCTAssertTrue(first.shouldNudge)
        XCTAssertEqual(first.status, .slouching)

        XCTAssertFalse(monitor.update(assessment: assessment(1.3), now: 30).shouldNudge)
        XCTAssertTrue(monitor.update(assessment: assessment(1.3), now: 56).shouldNudge)
    }

    func testShortGlanceDoesNotNudge() {
        var monitor = PostureMonitor()
        _ = monitor.update(assessment: assessment(1.5), now: 0)
        _ = monitor.update(assessment: assessment(1.5), now: 4)
        // Back upright for longer than the recover delay.
        XCTAssertEqual(monitor.update(assessment: assessment(0.1), now: 5).status, .slipping)
        XCTAssertEqual(monitor.update(assessment: assessment(0.1), now: 7.5).status, .good)
        // A new slouch starts its own countdown.
        _ = monitor.update(assessment: assessment(1.5), now: 8)
        XCTAssertFalse(monitor.update(assessment: assessment(1.5), now: 12).shouldNudge)
        XCTAssertTrue(monitor.update(assessment: assessment(1.5), now: 18).shouldNudge)
    }

    func testHysteresisKeepsSlouchUntilClearlyBetter() {
        var monitor = PostureMonitor()
        _ = monitor.update(assessment: assessment(1.1), now: 0)
        // 0.9 is under the limit but above the exit level: still bad.
        XCTAssertEqual(monitor.update(assessment: assessment(0.9), now: 5).status, .slipping)
        XCTAssertEqual(monitor.update(assessment: assessment(0.9), now: 9).status, .slipping)
        // Hovering there long enough is a slouch like any other.
        XCTAssertTrue(monitor.update(assessment: assessment(0.9), now: 20).shouldNudge)
        // Clearly better, but only counts once it has lasted the recover delay.
        let recovering = monitor.update(assessment: assessment(0.5), now: 21)
        XCTAssertEqual(recovering.status, .slouching)
        XCTAssertFalse(recovering.shouldNudge)
        XCTAssertEqual(monitor.update(assessment: assessment(0.5), now: 23.1).status, .good)
    }

    func testBriefDipBelowLimitDoesNotRestartCountdown() {
        var monitor = PostureMonitor()
        _ = monitor.update(assessment: assessment(1.4), now: 0)
        _ = monitor.update(assessment: assessment(0.5), now: 6)
        _ = monitor.update(assessment: assessment(1.4), now: 7)
        XCTAssertTrue(monitor.update(assessment: assessment(1.4), now: 10).shouldNudge)
    }

    func testAwayResetsEverything() {
        var monitor = PostureMonitor()
        _ = monitor.update(assessment: assessment(1.4), now: 0)
        XCTAssertEqual(monitor.update(assessment: nil, now: 9).status, .away)
        let back = monitor.update(assessment: assessment(1.4), now: 11)
        XCTAssertEqual(back.status, .slipping)
        XCTAssertFalse(back.shouldNudge)
        XCTAssertFalse(monitor.update(assessment: assessment(1.4), now: 20).shouldNudge)
        XCTAssertTrue(monitor.update(assessment: assessment(1.4), now: 21).shouldNudge)
    }
}

final class SmootherTests: XCTestCase {
    func testFirstSampleIsTakenAsIs() {
        var s = Smoother(timeConstant: 1)
        XCTAssertEqual(s.add(10, at: 5), 10)
    }

    func testConvergesTowardsNewValue() {
        var s = Smoother(timeConstant: 1)
        s.add(0, at: 0)
        XCTAssertEqual(s.add(10, at: 1), 10 * (1 - exp(-1)), accuracy: 0.0001)
        for t in 2...12 { s.add(10, at: Double(t)) }
        XCTAssertEqual(s.value ?? 0, 10, accuracy: 0.01)
    }

    func testOutOfOrderSampleIsIgnored() {
        var s = Smoother(timeConstant: 1)
        s.add(4, at: 10)
        XCTAssertEqual(s.add(100, at: 9), 4)
    }
}

final class StatsTests: XCTestCase {
    func testAwayTimeIsNotCounted() {
        var day = DayStats()
        day.add(seconds: 60, status: .good)
        day.add(seconds: 20, status: .slouching)
        day.add(seconds: 20, status: .slipping)
        day.add(seconds: 500, status: .away)
        XCTAssertEqual(day.trackedSeconds, 100)
        XCTAssertEqual(day.uprightFraction ?? 0, 0.6, accuracy: 0.0001)
        XCTAssertNil(DayStats().uprightFraction)
    }

    func testBucketsFollowTheClock() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let at = { (hour: Int, minute: Int) in
            calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: hour, minute: minute))!
        }
        XCTAssertEqual(DayStats.bucketIndex(for: at(0, 0), calendar: calendar), 0)
        XCTAssertEqual(DayStats.bucketIndex(for: at(9, 14), calendar: calendar), 36)
        XCTAssertEqual(DayStats.bucketIndex(for: at(9, 15), calendar: calendar), 37)
        XCTAssertEqual(DayStats.bucketIndex(for: at(23, 59), calendar: calendar), 95)

        var day = DayStats()
        day.add(seconds: 30, status: .good, bucket: 36)
        day.add(seconds: 10, status: .slouching, bucket: 36)
        day.add(seconds: 99, status: .away, bucket: 37)
        XCTAssertEqual(day.buckets[36]?.uprightFraction ?? 0, 0.75, accuracy: 0.0001)
        XCTAssertNil(day.buckets[37])
        XCTAssertEqual(day.trackedSeconds, 40)
    }

    func testStatsSavedBeforeTheTimelineStillLoad() throws {
        let old = #"{"days":{"2026-12-15":{"uprightSeconds":120,"slouchSeconds":30,"nudges":2}}}"#
        let history = try JSONDecoder().decode(StatsHistory.self, from: Data(old.utf8))
        let day = try XCTUnwrap(history.days["2026-12-15"])
        XCTAssertEqual(day.uprightSeconds, 120)
        XCTAssertEqual(day.nudges, 2)
        XCTAssertEqual(day.buckets, [:])

        var updated = day
        updated.add(seconds: 60, status: .good, bucket: 40)
        let roundTrip = try JSONDecoder().decode(DayStats.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(roundTrip, updated)
    }

    func testHistoryKeepsOnlyRecentDays() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        let start = calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12))!
        var history = StatsHistory()
        for offset in 0..<40 {
            let date = calendar.date(byAdding: .day, value: offset, to: start)!
            history.update(on: date, calendar: calendar) { $0.nudges = offset }
        }
        XCTAssertEqual(history.days.count, StatsHistory.keptDays)
        XCTAssertNil(history.days["2026-01-01"])
        XCTAssertEqual(history.days["2026-02-09"]?.nudges, 39)
    }

    func testDayKeyUsesLocalDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Paris")!
        // 23:30 UTC on the 14th is already the 15th in Paris.
        let date = ISO8601DateFormatter().date(from: "2026-12-14T23:30:00Z")!
        XCTAssertEqual(StatsHistory.key(for: date, calendar: calendar), "2026-12-15")
    }
}
