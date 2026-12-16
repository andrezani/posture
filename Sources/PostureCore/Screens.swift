import Foundation

/// Learns how the person looks to the camera when they face a screen it has not seen them at.
///
/// With two monitors the face is turned a different way for each, and sits in a different
/// place in the picture. Judging one against the other reads as a slouch. So each direction
/// gets its own reference, taken from a stretch where the AirPods say the head is level.
public struct PoseLearner: Sendable {
    public struct Config: Equatable, Sendable {
        /// Seconds facing the new direction, with the AirPods vouching, before it is kept.
        public var learnSeconds: TimeInterval = 20
        /// The same without AirPods: nothing vouches for the posture, so it takes longer.
        public var unvouchedSeconds: TimeInterval = 60
        /// The face must keep pointing within this many degrees: a new screen, not a look around.
        public var yawSpread: Double = 8

        public init() {}
    }

    public var config: Config

    private var seconds: TimeInterval = 0
    private var yawSum = 0.0
    private var sums: [Int: (sum: Double, seconds: Double)] = [:]

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        seconds = 0
        yawSum = 0
        sums = [:]
    }

    /// Feed readings only while the face matches no known pose.
    ///
    /// - Parameter vouched: true when the AirPods say the head is level, false when they say it
    ///   is not, nil when there are no AirPods to ask.
    /// - Returns: the new pose, once enough has been seen.
    public mutating func update(camera: CameraReading?, vouched: Bool?, dt: TimeInterval) -> Baseline.Camera? {
        guard let camera, let yaw = camera.yawDegrees, dt > 0 else {
            reset()
            return nil
        }
        if seconds > 0, abs(yaw - yawSum / seconds) > config.yawSpread { reset() }
        // Slouching right now: not a moment to learn from, but not a reason to start over.
        if vouched == false { return nil }

        let fields: [Double?] = [
            camera.faceCenterY, camera.faceHeight, camera.shoulderWidth, camera.neckRatio,
            camera.headSizeRatio, camera.shoulderTiltDegrees, camera.yawDegrees, camera.rollDegrees,
        ]
        for (index, value) in fields.enumerated() {
            guard let value else { continue }
            var entry = sums[index] ?? (0, 0)
            entry.sum += value * dt
            entry.seconds += dt
            sums[index] = entry
        }
        seconds += dt
        yawSum += yaw * dt

        guard seconds >= (vouched == nil ? config.unvouchedSeconds : config.learnSeconds) else { return nil }
        /// Mean of a signal that was there at least half the time.
        func mean(_ index: Int) -> Double? {
            guard let entry = sums[index], entry.seconds * 2 >= seconds else { return nil }
            return entry.sum / entry.seconds
        }
        defer { reset() }
        guard let y = mean(0), let height = mean(1) else { return nil }
        return Baseline.Camera(
            faceCenterY: y, faceHeight: height, shoulderWidth: mean(2), neckRatio: mean(3),
            headSizeRatio: mean(4), shoulderTiltDegrees: mean(5), yawDegrees: mean(6), rollDegrees: mean(7)
        )
    }
}

/// Keeps a separate zero for each AirPod.
///
/// Only one earbud sends head motion at a time, and each sits at its own angle in its ear.
/// When the other one takes over, readings jump by tens of degrees although the head has not
/// moved. The head's pose just before the switch is carried over to work out the new zero.
public struct EarbudTracker: Sendable {
    /// Seconds of readings from the new earbud averaged for its zero.
    public var settleSeconds: TimeInterval = 1.5

    public private(set) var side: String?
    /// True while the new earbud's zero is being worked out. The head should not be judged meanwhile.
    public private(set) var isSettling = false

    private var lastDelta: (pitch: Double, roll: Double)?
    private var carried = (pitch: 0.0, roll: 0.0)
    private var sum = (pitch: 0.0, roll: 0.0, seconds: 0.0)

    public init() {}

    /// Call after a manual calibration made with the given earbud.
    public mutating func noteCalibrated(side: String?) {
        self.side = side
        isSettling = false
        lastDelta = nil
        sum = (0, 0, 0)
    }

    /// - Parameter side: which earbud is sending ("left" or "right"), nil when unknown.
    /// - Returns: true when the baseline was changed.
    public mutating func update(side newSide: String?, head: HeadReading?, baseline: inout Baseline, dt: TimeInterval) -> Bool {
        guard let newSide else { return false }
        var changed = false

        if side == nil {
            // First sighting. A zero saved before sides were tracked is taken to be this earbud's.
            if let stored = baseline.headsBySide?[newSide] {
                changed = baseline.head != stored
                baseline.head = stored
            } else if let zero = baseline.head {
                baseline.headsBySide = (baseline.headsBySide ?? [:]).merging([newSide: zero]) { $1 }
                changed = true
            }
            side = newSide
        } else if let oldSide = side, oldSide != newSide {
            var zeros = baseline.headsBySide ?? [:]
            if let zero = baseline.head, !isSettling { zeros[oldSide] = zero }
            baseline.headsBySide = zeros
            side = newSide
            sum = (0, 0, 0)
            if let stored = zeros[newSide] {
                baseline.head = stored
                isSettling = false
            } else if baseline.head != nil {
                carried = lastDelta ?? (0, 0)
                isSettling = true
            }
            lastDelta = nil
            changed = true
        }

        guard let head else { return changed }
        if isSettling {
            sum.pitch += head.pitchDegrees * dt
            sum.roll += head.rollDegrees * dt
            sum.seconds += dt
            if sum.seconds >= settleSeconds {
                let zero = Baseline.Head(pitchDegrees: sum.pitch / sum.seconds - carried.pitch,
                                         rollDegrees: sum.roll / sum.seconds - carried.roll)
                baseline.head = zero
                baseline.headsBySide = (baseline.headsBySide ?? [:]).merging([newSide: zero]) { $1 }
                isSettling = false
                sum = (0, 0, 0)
                changed = true
            }
        } else if let zero = baseline.head {
            lastDelta = (head.pitchDegrees - zero.pitchDegrees, head.rollDegrees - zero.rollDegrees)
        }
        return changed
    }
}
