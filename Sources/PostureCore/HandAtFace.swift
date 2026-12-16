import Foundation

/// Tells a chin resting on a hand, or fingers on the mouth, from a hand that is just in view.
///
/// A hand there changes the face box and tilts the head, so every number is off while the
/// posture itself may be fine.
public struct HandAtFace: Sendable {
    /// Hand joints in Vision's normalised image space.
    public struct Point: Equatable, Sendable {
        public var x: Double
        public var y: Double
        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }
    }

    /// True when enough joints of one hand lie on or just under the face box.
    public static func touches(joints: [Point], faceX: Double, faceWidth: Double, faceBottom: Double, faceHeight: Double) -> Bool {
        guard faceWidth > 0, faceHeight > 0 else { return false }
        let near = joints.filter {
            let up = ($0.y - faceBottom) / faceHeight
            return abs($0.x - faceX) / faceWidth < 0.75 && up > -0.35 && up < 0.8
        }
        return near.count >= 4
    }

    /// Frames in a row with a hand there before it counts: a scratch or a passing wave does not.
    public var framesToStart = 2
    /// Seconds without a hand before judging again. Covers frames where the hand is missed, and
    /// lets the smoothed numbers recover.
    public var releaseSeconds: TimeInterval = 3

    private var run = 0
    private var active = false
    private var lastSeen: TimeInterval = -.infinity

    public init() {}

    /// Feed every analysed camera frame that has a face.
    public mutating func add(handSeen: Bool, at now: TimeInterval) {
        guard handSeen else {
            run = 0
            return
        }
        run += 1
        if isActive(at: now) || run >= framesToStart {
            active = true
            lastSeen = now
        }
    }

    public func isActive(at now: TimeInterval) -> Bool {
        active && now - lastSeen < releaseSeconds
    }
}
