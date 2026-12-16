import XCTest
@testable import PostureCore

final class ScreensTests: XCTestCase {
    private func pose(yaw: Double, y: Double = 0.5, used: Double? = nil) -> Baseline.Camera {
        var pose = Baseline.Camera(faceCenterY: y, faceHeight: 0.2, yawDegrees: yaw)
        pose.usedSeconds = used
        return pose
    }

    // MARK: Poses

    func testTheFaceIsMatchedToTheScreenItIsTurnedTo() {
        var baseline = Baseline(camera: pose(yaw: 4), head: nil)
        baseline.otherCameras = [pose(yaw: 30)]
        XCTAssertEqual(baseline.poseIndex(forYaw: 8, current: nil), 0)
        XCTAssertEqual(baseline.poseIndex(forYaw: 27, current: nil), 1)
        XCTAssertNil(baseline.poseIndex(forYaw: -25, current: nil), "a direction nobody calibrated")
        XCTAssertEqual(baseline.view(pose: 1).camera?.yawDegrees, 30)
        XCTAssertNil(baseline.view(pose: nil).camera)
    }

    func testTheChoiceDoesNotFlickerBetweenTwoScreens() {
        var baseline = Baseline(camera: pose(yaw: 0), head: nil)
        baseline.otherCameras = [pose(yaw: 24)]
        // 13 degrees is nearer the second screen, but still within reach of the one in use.
        XCTAssertEqual(baseline.poseIndex(forYaw: 13, current: 0), 0)
        XCTAssertEqual(baseline.poseIndex(forYaw: 13, current: 1), 1)
        XCTAssertEqual(baseline.poseIndex(forYaw: 22, current: 0), 1)
    }

    func testAnOlderBaselineHasOnePoseAndNoYaw() {
        let baseline = Baseline(camera: .init(faceCenterY: 0.5, faceHeight: 0.2), head: nil)
        XCTAssertEqual(baseline.poseIndex(forYaw: 40, current: nil), 0, "no yaw on record: everything is that pose")
        XCTAssertEqual(Baseline().poseIndex(forYaw: 0, current: nil), nil)
    }

    func testTheLeastUsedScreenMakesRoomForANewOne() {
        var baseline = Baseline(camera: pose(yaw: 0, used: 10), head: nil)
        XCTAssertEqual(baseline.store(pose: pose(yaw: 20, used: 900), at: nil), 1)
        XCTAssertEqual(baseline.store(pose: pose(yaw: -20, used: 5), at: nil), 2)
        XCTAssertEqual(baseline.store(pose: pose(yaw: 40, used: 700), at: nil), 3)
        XCTAssertEqual(baseline.store(pose: pose(yaw: -40, used: 300), at: nil), 4)
        XCTAssertEqual(baseline.store(pose: pose(yaw: 60), at: nil), 2, "replaces the glance to the left")
        XCTAssertEqual(baseline.cameraPoses.count, Baseline.maxPoses)
        XCTAssertEqual(baseline.camera?.yawDegrees, 0, "the calibrated pose is never replaced")
        XCTAssertEqual(baseline.store(pose: pose(yaw: 21, used: 901), at: 1), 1)
        XCTAssertEqual(baseline.otherCameras?[0].usedSeconds, 901)
    }

    func testPosesSurviveSaving() throws {
        var baseline = Baseline(camera: pose(yaw: 0, used: 12), head: .init(pitchDegrees: 20, rollDegrees: 16))
        baseline.otherCameras = [pose(yaw: 25)]
        baseline.headsBySide = ["left": .init(pitchDegrees: 22, rollDegrees: -18)]
        baseline.workingFlexion = 14
        let decoded = try JSONDecoder().decode(Baseline.self, from: JSONEncoder().encode(baseline))
        XCTAssertEqual(decoded, baseline)
        let old = try JSONDecoder().decode(Baseline.self, from: Data(#"{"camera":{"faceCenterY":0.5,"faceHeight":0.2}}"#.utf8))
        XCTAssertEqual(old.cameraPoses.count, 1)
        XCTAssertNil(old.workingFlexion)
    }

    // MARK: Learning a screen

    private func reading(yaw: Double, y: Double = 0.4) -> CameraReading {
        CameraReading(faceCenterY: y, faceHeight: 0.22, yawDegrees: yaw, rollDegrees: -30)
    }

    func testANewScreenIsLearnedWhileTheAirPodsSayTheHeadIsLevel() {
        var learner = PoseLearner()
        var learned: Baseline.Camera?
        for step in 0..<90 where learned == nil {
            learned = learner.update(camera: reading(yaw: 27 + (step % 2 == 0 ? 1 : -1)), vouched: true, dt: 0.25)
            if step < 76 { XCTAssertNil(learned, "20 seconds are needed") }
        }
        XCTAssertEqual(learned?.yawDegrees ?? 0, 27, accuracy: 0.5)
        XCTAssertEqual(learned?.faceCenterY ?? 0, 0.4, accuracy: 0.001)
        XCTAssertNil(learned?.neckRatio, "shoulders were never in view")
    }

    func testAGlanceAroundIsNotAScreen() {
        var learner = PoseLearner()
        for step in 0..<400 {
            // Looks somewhere else every ten seconds.
            let yaw = 25.0 + Double((step / 40) % 3) * 15
            XCTAssertNil(learner.update(camera: reading(yaw: yaw), vouched: true, dt: 0.25))
        }
    }

    func testNothingIsLearnedFromASlouch() {
        var learner = PoseLearner()
        for _ in 0..<400 {
            XCTAssertNil(learner.update(camera: reading(yaw: 27), vouched: false, dt: 0.25))
        }
        // Sitting up again: the clock starts from what was good, not from the slouch.
        var learned: Baseline.Camera?
        var steps = 0
        while learned == nil, steps < 200 {
            learned = learner.update(camera: reading(yaw: 27, y: 0.45), vouched: true, dt: 0.25)
            steps += 1
        }
        XCTAssertEqual(steps, 80)
        XCTAssertEqual(learned?.faceCenterY ?? 0, 0.45, accuracy: 0.001)
    }

    func testWithoutAirPodsItTakesLonger() {
        var learner = PoseLearner()
        var steps = 0
        while learner.update(camera: reading(yaw: 27), vouched: nil, dt: 0.25) == nil, steps < 1000 { steps += 1 }
        XCTAssertEqual(steps, 239)
    }

    // MARK: Earbuds

    func testTheOtherEarbudGetsItsOwnZero() {
        var baseline = Baseline(camera: nil, head: .init(pitchDegrees: 27, rollDegrees: 16))
        var tracker = EarbudTracker()
        // The right earbud, head 5 degrees down from the zero.
        XCTAssertTrue(tracker.update(side: "right", head: .init(pitchDegrees: 22, rollDegrees: 16), baseline: &baseline, dt: 0.25))
        XCTAssertEqual(baseline.headsBySide?["right"]?.pitchDegrees, 27)
        XCTAssertFalse(tracker.isSettling)

        // The left one takes over. Same head, very different numbers.
        let left = HeadReading(pitchDegrees: 26, rollDegrees: -20)
        _ = tracker.update(side: "left", head: left, baseline: &baseline, dt: 0.25)
        XCTAssertTrue(tracker.isSettling)
        for _ in 0..<6 { _ = tracker.update(side: "left", head: left, baseline: &baseline, dt: 0.25) }
        XCTAssertFalse(tracker.isSettling)
        XCTAssertEqual(baseline.head?.pitchDegrees ?? 0, 31, accuracy: 0.01, "still reads as 5 degrees down")
        XCTAssertEqual(baseline.head?.rollDegrees ?? 0, -20, accuracy: 0.01)
        let thresholds = Thresholds()
        let judged = PostureEvaluator.assess(camera: nil, head: left, baseline: baseline, thresholds: thresholds)
        XCTAssertEqual(judged?.headRollDelta ?? 99, 0, accuracy: 0.01, "no false sideways tilt")

        // Back to the right one: its own zero is waiting, nothing to work out.
        XCTAssertTrue(tracker.update(side: "right", head: .init(pitchDegrees: 27, rollDegrees: 16), baseline: &baseline, dt: 0.25))
        XCTAssertFalse(tracker.isSettling)
        XCTAssertEqual(baseline.head, .init(pitchDegrees: 27, rollDegrees: 16))
        XCTAssertEqual(baseline.headsBySide?.count, 2)
    }

    func testAnUnknownSideChangesNothing() {
        var baseline = Baseline(camera: nil, head: .init(pitchDegrees: 27, rollDegrees: 16))
        var tracker = EarbudTracker()
        XCTAssertFalse(tracker.update(side: nil, head: .init(pitchDegrees: 0, rollDegrees: 0), baseline: &baseline, dt: 0.25))
        XCTAssertNil(baseline.headsBySide)
    }

    // MARK: Personal limits

    func testLimitsComeFromThePersonsOwnSlouch() {
        let tall = Baseline(camera: .init(faceCenterY: 0.5, faceHeight: 0.2, yawDegrees: 0),
                            head: .init(pitchDegrees: 20, rollDegrees: 0))
        // Their slouch: head 30 degrees down, face a third of its height lower, hardly any closer.
        let limits = PersonalLimits.derive(
            tall: tall,
            slouchCamera: CameraReading(faceCenterY: 0.5 - 0.2 * 0.33, faceHeight: 0.205, yawDegrees: 0),
            slouchHead: HeadReading(pitchDegrees: -10, rollDegrees: 0))
        XCTAssertEqual(limits.headPitchDown ?? 0, 18, accuracy: 0.01)
        XCTAssertEqual(limits.drop ?? 0, 0.198, accuracy: 0.001)
        XCTAssertNil(limits.leanIn, "they do not lean in when they slouch: the standard limit stays")
        XCTAssertNil(limits.neckDrop)

        let thresholds = Thresholds(sensitivity: .normal, personal: limits)
        XCTAssertEqual(thresholds.headPitchDown, 18, accuracy: 0.01)
        XCTAssertEqual(thresholds.leanIn, Thresholds().leanIn)
        XCTAssertEqual(Thresholds(sensitivity: .strict, personal: limits).headPitchDown, 18 * 0.7, accuracy: 0.01)
    }

    func testAnExaggeratedOrMissingSlouchCannotBreakTheLimits() {
        let tall = Baseline(camera: nil, head: .init(pitchDegrees: 20, rollDegrees: 0))
        let huge = PersonalLimits.derive(tall: tall, slouchCamera: nil, slouchHead: .init(pitchDegrees: -60, rollDegrees: 0))
        XCTAssertEqual(huge.headPitchDown ?? 0, Thresholds().headPitchDown * 1.6, accuracy: 0.01)
        let none = PersonalLimits.derive(tall: tall, slouchCamera: nil, slouchHead: .init(pitchDegrees: 18, rollDegrees: 0))
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(PersonalLimits.derive(tall: tall, slouchCamera: nil, slouchHead: nil).isEmpty)
    }

    // MARK: Sideways to the camera

    func testATurnedFacesTiltReadingIsNotBelieved() throws {
        let baseline = Baseline(camera: .init(faceCenterY: 0.5, faceHeight: 0.2, yawDegrees: 4, rollDegrees: -8), head: nil)
        let turned = CameraReading(faceCenterY: 0.5, faceHeight: 0.2, yawDegrees: 20, rollDegrees: -55)
        XCTAssertNil(try XCTUnwrap(PostureEvaluator.assess(camera: turned, head: nil, baseline: baseline, thresholds: Thresholds())).ratios[.headTilted])
        let square = CameraReading(faceCenterY: 0.5, faceHeight: 0.2, yawDegrees: 6, rollDegrees: -26)
        XCTAssertEqual(try XCTUnwrap(PostureEvaluator.assess(camera: square, head: nil, baseline: baseline, thresholds: Thresholds())).ratios[.headTilted] ?? 0, 1.5, accuracy: 0.01)
    }

    func testAirPodsVouchForTheFrameWhenShouldersAreOutOfView() {
        var baseline = Baseline(camera: .init(faceCenterY: 0.5, faceHeight: 0.2, yawDegrees: 0),
                                head: .init(pitchDegrees: 20, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let level = HeadReading(pitchDegrees: 20, rollDegrees: 0)
        // The face sits a little lower than calibrated, head level: followed slowly.
        let lower = CameraReading(faceCenterY: 0.49, faceHeight: 0.2, yawDegrees: 0)
        for _ in 0..<2400 { _ = tuner.update(camera: lower, head: level, baseline: &baseline, thresholds: Thresholds(), dt: 0.25) }
        XCTAssertEqual(baseline.camera?.faceCenterY ?? 0, 0.49, accuracy: 0.003)

        // Head down: nothing vouches any more, so a sinking face is not followed.
        let down = HeadReading(pitchDegrees: 5, rollDegrees: 0)
        let sunk = CameraReading(faceCenterY: 0.47, faceHeight: 0.2, yawDegrees: 0)
        let before = baseline.camera?.faceCenterY
        for _ in 0..<2400 { _ = tuner.update(camera: sunk, head: down, baseline: &baseline, thresholds: Thresholds(), dt: 0.25) }
        XCTAssertEqual(baseline.camera?.faceCenterY, before)
        XCTAssertEqual(baseline.head?.pitchDegrees, 20, "the AirPods never re-zero against themselves")
    }

    func testTheAirPodsZeroIsLeftAloneFacingAnotherScreen() {
        var baseline = Baseline(
            camera: .init(faceCenterY: 0.5, faceHeight: 0.2, shoulderWidth: 0.5, neckRatio: 0.5, headSizeRatio: 0.4, yawDegrees: 25),
            head: .init(pitchDegrees: 20, rollDegrees: 0))
        var tuner = BaselineTuner()
        tuner.noteCalibrated()
        let camera = CameraReading(faceCenterY: 0.5, faceHeight: 0.2, shoulderWidth: 0.5, neckRatio: 0.5, headSizeRatio: 0.4, yawDegrees: 25)
        let lowerScreen = HeadReading(pitchDegrees: 13, rollDegrees: 0)
        for _ in 0..<2400 {
            _ = tuner.update(camera: camera, head: lowerScreen, baseline: &baseline, thresholds: Thresholds(), tunesHead: false, dt: 0.25)
        }
        XCTAssertEqual(baseline.head?.pitchDegrees, 20)
    }

    // MARK: Neck strain

    func testNeckStrainTimeSurvivesSavingAndShowsUp() throws {
        var history = StatsHistory()
        let now = Date()
        history.update(on: now) { $0.neckStrainSeconds = 25 * 60 }
        let decoded = try JSONDecoder().decode(StatsHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(decoded.stats(on: now).neckStrainSeconds, 25 * 60)
        let insights = Insights.generate(history: decoded, now: now)
        XCTAssertTrue(insights.contains { $0.kind == .neckStrain }, "\(insights.map(\.text))")
    }
}
