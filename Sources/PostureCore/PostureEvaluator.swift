import Foundation

public enum PostureEvaluator {
    /// Compares the current readings with the baseline.
    /// Returns nil when no reading has a matching baseline (nothing can be judged).
    public static func assess(
        camera: CameraReading?,
        head: HeadReading?,
        baseline: Baseline,
        thresholds: Thresholds
    ) -> Assessment? {
        var ratios: [PostureIssue: Double] = [:]
        var result = Assessment(ratios: [:])
        var anchors: [Double] = []
        var cameraSeen = false

        if let camera, let base = baseline.camera, base.faceHeight > 0 {
            cameraSeen = true
            if isLookingAway(camera, base, thresholds) {
                // Turned to a second screen or a person: the face box says little about the spine.
                result.lookingAway = true
            } else {
                // Slump: against the shoulders when they are visible, against the frame otherwise.
                if let neck = camera.neckRatio, let baseNeck = base.neckRatio, baseNeck > 0 {
                    let sunk = 1 - neck / baseNeck
                    result.slump = sunk
                    result.slumpIsBodyRelative = true
                    let ratio = max(0, sunk) / thresholds.neckDrop
                    ratios[.slumping] = ratio
                    anchors.append(ratio)
                } else {
                    let drop = (base.faceCenterY - camera.faceCenterY) / base.faceHeight
                    result.slump = drop
                    ratios[.slumping] = max(0, drop) / thresholds.drop
                }

                if let size = camera.headSizeRatio, let baseSize = base.headSizeRatio, baseSize > 0 {
                    let forward = size / baseSize - 1
                    result.headForward = forward
                    let ratio = max(0, forward) / thresholds.headForward
                    ratios[.headForward] = ratio
                    anchors.append(ratio)
                }

                // Distance: the torso when the shoulders are visible, the face otherwise.
                let lean: Double
                if let width = camera.shoulderWidth, let baseWidth = base.shoulderWidth, baseWidth > 0 {
                    lean = width / baseWidth - 1
                } else {
                    lean = camera.faceHeight / base.faceHeight - 1
                }
                result.lean = lean
                ratios[.leaningIn] = max(0, lean) / thresholds.leanIn

                if let tilt = camera.shoulderTiltDegrees, let baseTilt = base.shoulderTiltDegrees {
                    let delta = tilt - baseTilt
                    result.shoulderTiltDelta = delta
                    ratios[.shouldersUneven] = abs(delta) / thresholds.shoulderTilt
                }

                // Sideways head tilt from the camera, only when the AirPods are not measuring it
                // and the face is square to the camera: turned faces give wild tilt readings.
                if head == nil || baseline.head == nil,
                   let roll = camera.rollDegrees, let baseRoll = base.rollDegrees,
                   let yaw = camera.yawDegrees, abs(yaw - (base.yawDegrees ?? 0)) <= thresholds.cameraRollMaxYaw {
                    let delta = roll - baseRoll
                    result.headRollDelta = delta
                    ratios[.headTilted] = abs(delta) / thresholds.headRoll
                }
            }
        }

        if let head, let base = baseline.head {
            let pitch = head.pitchDegrees - base.pitchDegrees
            let roll = head.rollDegrees - base.rollDegrees
            result.headPitchDelta = pitch
            result.headRollDelta = roll
            ratios[.headDown] = max(0, -pitch) / thresholds.headPitchDown
            ratios[.headTilted] = abs(roll) / thresholds.headRoll
        }

        // Looking away with nothing else to judge still means someone is here.
        guard !ratios.isEmpty || (cameraSeen && result.lookingAway) else { return nil }
        result.ratios = ratios
        result.anchorRatio = anchors.max()
        return result
    }

    static func isLookingAway(_ camera: CameraReading, _ base: Baseline.Camera, _ thresholds: Thresholds) -> Bool {
        guard let yaw = camera.yawDegrees else { return false }
        return abs(yaw - (base.yawDegrees ?? 0)) > thresholds.turnedAway
    }
}

/// Exponential smoothing that copes with uneven sample spacing.
public struct Smoother: Sendable {
    public private(set) var value: Double?
    private var lastTime: TimeInterval?
    private let timeConstant: TimeInterval

    public init(timeConstant: TimeInterval) {
        self.timeConstant = timeConstant
    }

    @discardableResult
    public mutating func add(_ sample: Double, at time: TimeInterval) -> Double {
        guard let current = value, let last = lastTime, time > last else {
            if value == nil || lastTime == nil {
                value = sample
                lastTime = time
            }
            return value ?? sample
        }
        let alpha = 1 - exp(-(time - last) / timeConstant)
        let next = current + (sample - current) * alpha
        value = next
        lastTime = time
        return next
    }

    public mutating func reset() {
        value = nil
        lastTime = nil
    }
}
