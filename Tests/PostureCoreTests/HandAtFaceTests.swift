import XCTest
@testable import PostureCore

final class HandAtFaceTests: XCTestCase {
    private func touches(_ points: [(Double, Double)]) -> Bool {
        HandAtFace.touches(joints: points.map { .init(x: $0.0, y: $0.1) },
                           faceX: 0.5, faceWidth: 0.2, faceBottom: 0.3, faceHeight: 0.25)
    }

    func testHandUnderTheChinCounts() {
        XCTAssertTrue(touches([(0.5, 0.28), (0.48, 0.3), (0.52, 0.33), (0.55, 0.25), (0.6, 0.1)]))
    }

    func testHandElsewhereDoesNot() {
        // On the desk, beside the head, and above it.
        XCTAssertFalse(touches([(0.5, 0.05), (0.48, 0.08), (0.52, 0.1), (0.55, 0.02), (0.5, 0.0)]))
        XCTAssertFalse(touches([(0.8, 0.4), (0.82, 0.42), (0.84, 0.38), (0.81, 0.35), (0.79, 0.4)]))
        XCTAssertFalse(touches([(0.5, 0.6), (0.48, 0.62), (0.52, 0.65), (0.55, 0.6), (0.5, 0.7)]))
        XCTAssertFalse(touches([]))
    }

    func testOneFrameIsNotEnough() {
        var h = HandAtFace()
        h.add(handSeen: true, at: 0)
        XCTAssertFalse(h.isActive(at: 0))
        h.add(handSeen: false, at: 0.3)
        h.add(handSeen: true, at: 0.6)
        XCTAssertFalse(h.isActive(at: 0.6))
        h.add(handSeen: true, at: 0.9)
        XCTAssertTrue(h.isActive(at: 0.9))
    }

    func testMissedFramesDoNotEndItButTakingTheHandAwayDoes() {
        var h = HandAtFace()
        for i in 0..<30 { h.add(handSeen: i < 2 || i % 4 == 0, at: Double(i) * 0.3) }
        XCTAssertTrue(h.isActive(at: 8.7))
        for i in 30..<45 { h.add(handSeen: false, at: Double(i) * 0.3) }
        XCTAssertFalse(h.isActive(at: 13.2))
        // Starting over needs two frames again.
        h.add(handSeen: true, at: 13.5)
        XCTAssertFalse(h.isActive(at: 13.5))
    }
}
