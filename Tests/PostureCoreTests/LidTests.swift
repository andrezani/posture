import XCTest
@testable import PostureCore

final class LidTests: XCTestCase {
    private let pose = Baseline.Camera(faceCenterY: 0.5, faceHeight: 0.27, shoulderWidth: 0.5, neckRatio: 0.55, yawDegrees: 0)

    private func baseline(lid: Double? = 110) -> Baseline {
        var b = Baseline(camera: pose, head: .init(pitchDegrees: 0, rollDegrees: 0))
        b.otherCameras = [.init(faceCenterY: 0.45, faceHeight: 0.25, yawDegrees: 30)]
        b.lidDegrees = lid
        return b
    }

    private func reading(_ camera: Baseline.Camera, drop: Double = 0) -> CameraReading {
        CameraReading(faceCenterY: camera.faceCenterY - drop, faceHeight: camera.faceHeight, yawDegrees: 0)
    }

    /// Runs the compensator for some seconds and returns the events.
    @discardableResult
    private func run(_ c: inout LidCompensator, _ b: inout Baseline, lid: Double?, camera: CameraReading?,
                     vouched: Bool? = true, seconds: Double) -> [LidCompensator.Event] {
        var events: [LidCompensator.Event] = []
        for _ in 0..<Int(seconds / 0.25) {
            if let e = c.update(lid: lid, camera: camera, pose: 0, vouched: vouched, baseline: &b, dt: 0.25) { events.append(e) }
        }
        return events
    }

    func testTiltingBackMovesTheFaceDownInThePicture() {
        let moved = LidGeometry.project(pose, from: 110, to: 120, fov: 40)
        XCTAssertLessThan(moved.faceCenterY, 0.35)
        XCTAssertGreaterThan(moved.faceCenterY, 0.15)
        XCTAssertEqual(moved.neckRatio, pose.neckRatio)
    }

    func testProjectionIsReversible() {
        let there = LidGeometry.project(pose, from: 110, to: 124, fov: 40)
        let back = LidGeometry.project(there, from: 124, to: 110, fov: 40)
        XCTAssertEqual(back.faceCenterY, pose.faceCenterY, accuracy: 0.01)
        XCTAssertEqual(back.faceHeight, pose.faceHeight, accuracy: 0.01)
    }

    func testLidMoveNoLongerReadsAsASlump() throws {
        var c = LidCompensator(fieldOfView: 40, learnedMoves: 3)
        var b = baseline()
        let seen = reading(LidGeometry.project(pose, from: 110, to: 120, fov: 40))
        let before = try XCTUnwrap(PostureEvaluator.assess(camera: seen, head: nil, baseline: b, thresholds: Thresholds()))
        XCTAssertGreaterThan(before.ratios[.slumping] ?? 0, 2)

        XCTAssertEqual(run(&c, &b, lid: 120, camera: seen, seconds: 3).first, .moved)
        let after = try XCTUnwrap(PostureEvaluator.assess(camera: seen, head: nil, baseline: b, thresholds: Thresholds()))
        XCTAssertLessThan(after.worstRatio, 0.1)
        XCTAssertEqual(b.lidDegrees, 120)
    }

    func testEveryScreenMovesWithTheLid() {
        var c = LidCompensator()
        var b = baseline()
        run(&c, &b, lid: 120, camera: nil, seconds: 3)
        XCTAssertLessThan(b.otherCameras?.first?.faceCenterY ?? 1, 0.35)
    }

    func testCameraIsNotJudgedWhileTheLidMoves() {
        var c = LidCompensator()
        var b = baseline()
        for lid in stride(from: 112.0, through: 130, by: 3) {
            XCTAssertNil(c.update(lid: lid, camera: nil, pose: 0, vouched: nil, baseline: &b, dt: 0.25))
            XCTAssertTrue(c.isMoving)
        }
        XCTAssertEqual(b.lidDegrees, 110)
        run(&c, &b, lid: 130, camera: nil, seconds: 2)
        XCTAssertFalse(c.isMoving)
        XCTAssertEqual(b.lidDegrees, 130)
    }

    func testOneDegreeFlickerIsIgnored() {
        var c = LidCompensator()
        var b = baseline()
        let original = b
        for i in 0..<40 {
            XCTAssertNil(c.update(lid: i % 2 == 0 ? 110 : 111, camera: nil, pose: 0, vouched: nil, baseline: &b, dt: 0.25))
            XCTAssertFalse(c.isMoving)
        }
        XCTAssertEqual(b, original)
    }

    func testOldBaselineAdoptsTheCurrentAngle() {
        var c = LidCompensator()
        var b = baseline(lid: nil)
        XCTAssertNil(c.update(lid: 113, camera: nil, pose: 0, vouched: nil, baseline: &b, dt: 0.25))
        XCTAssertEqual(b.lidDegrees, 113)
        XCTAssertEqual(b.camera, pose)
    }

    func testClosingAndReopeningTheLidKeepsTheBaseline() {
        var c = LidCompensator()
        var b = baseline()
        let original = b
        run(&c, &b, lid: 4, camera: nil, seconds: 30)
        XCTAssertEqual(b, original)
        run(&c, &b, lid: 110, camera: nil, seconds: 3)
        XCTAssertEqual(b, original)
        XCTAssertFalse(c.isMoving)
    }

    func testNoSensorChangesNothing() {
        var c = LidCompensator()
        var b = baseline()
        let original = b
        XCTAssertEqual(run(&c, &b, lid: nil, camera: reading(pose), seconds: 10), [])
        XCTAssertEqual(b, original)
    }

    func testFieldOfViewIsLearnedFromAMove() {
        for real in [33.0, 52.0] {
            for vouched in [true, nil] as [Bool?] {
                var c = LidCompensator()
                var b = baseline()
                let target = LidGeometry.project(pose, from: 110, to: 120, fov: real)
                let events = run(&c, &b, lid: 120, camera: reading(target), vouched: vouched, seconds: 12)
                XCTAssertEqual(events, [.moved, .refined])
                XCTAssertEqual(c.fieldOfView, real, accuracy: 1)
                XCTAssertEqual(b.camera?.faceCenterY ?? 0, target.faceCenterY, accuracy: 0.01)
            }
        }
    }

    func testASlouchAfterAMoveIsNotLearned() throws {
        var c = LidCompensator(fieldOfView: 40, learnedMoves: 2)
        var b = baseline()
        // Sinks by well over the limit right after tilting the screen.
        let seen = reading(LidGeometry.project(pose, from: 110, to: 118, fov: 40), drop: 0.27 * 0.35)
        XCTAssertEqual(run(&c, &b, lid: 118, camera: seen, vouched: nil, seconds: 20), [.moved])
        XCTAssertEqual(c.fieldOfView, 40)
        let after = try XCTUnwrap(PostureEvaluator.assess(camera: seen, head: nil, baseline: b, thresholds: Thresholds()))
        XCTAssertGreaterThan(after.ratios[.slumping] ?? 0, 1)
    }

    func testNothingIsLearnedWhileTheAirPodsSeeASlouch() {
        var c = LidCompensator()
        var b = baseline()
        let seen = reading(LidGeometry.project(pose, from: 110, to: 120, fov: 50))
        XCTAssertEqual(run(&c, &b, lid: 120, camera: seen, vouched: false, seconds: 20), [.moved])
        XCTAssertEqual(c.learnedMoves, 0)
    }

    func testLidAngleSurvivesSavingAndOldDataStillLoads() throws {
        let saved = try JSONDecoder().decode(Baseline.self, from: JSONEncoder().encode(baseline()))
        XCTAssertEqual(saved.lidDegrees, 110)
        let old = try JSONDecoder().decode(Baseline.self, from: Data(#"{"camera":{"faceCenterY":0.5,"faceHeight":0.3}}"#.utf8))
        XCTAssertNil(old.lidDegrees)
    }
}
