import Foundation

/// Where the built-in camera is and which way it points, for a given lid angle.
///
/// The camera sits at the top of the lid, so tilting the screen turns the camera and carries it
/// along an arc. Both move the person in the picture although they have not moved at all.
public enum LidGeometry {
    /// Hinge to camera, in metres. Close enough for every MacBook size.
    static let hingeToCamera = 0.21
    /// Height of Vision's face box on an adult, in metres. Only used to estimate the distance.
    static let faceBoxHeight = 0.17

    /// The same person seen with the lid at another angle.
    ///
    /// Angles are in degrees between keyboard and screen. `fov` is the camera's vertical field of view.
    /// Measurements against the person's own body do not depend on the camera and are left alone.
    public static func project(_ pose: Baseline.Camera, from: Double, to: Double, fov: Double) -> Baseline.Camera {
        guard from != to, pose.faceHeight > 0, fov > 0, fov < 180 else { return pose }
        let frame = 2 * tan(fov / 2 * .pi / 180)
        let distance = faceBoxHeight / (pose.faceHeight * frame)

        // Seen from the side: x towards the person, y up, the hinge at the origin.
        func axes(_ degrees: Double) -> (up: SIMD2<Double>, forward: SIMD2<Double>) {
            let a = degrees * .pi / 180
            return (SIMD2(cos(a), sin(a)), SIMD2(sin(a), -cos(a)))
        }
        func dot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.x + a.y * b.y }

        let old = axes(from), new = axes(to)
        let face = old.up * hingeToCamera
            + (old.forward + old.up * ((pose.faceCenterY - 0.5) * frame)) * distance
        let seen = face - new.up * hingeToCamera
        let depth = dot(seen, new.forward)
        guard depth > 0.1 else { return pose }

        var moved = pose
        moved.faceCenterY = 0.5 + dot(seen, new.up) / depth / frame
        moved.faceHeight = pose.faceHeight * distance / depth
        moved.shoulderWidth = pose.shoulderWidth.map { $0 * distance / depth }
        return moved
    }
}

extension Baseline {
    /// This baseline as it looks with the lid at another angle.
    public func moved(toLid degrees: Double, fov: Double) -> Baseline {
        var result = self
        result.lidDegrees = degrees
        guard let from = lidDegrees else { return result }
        func project(_ pose: Camera) -> Camera { LidGeometry.project(pose, from: from, to: degrees, fov: fov) }
        result.camera = camera.map(project)
        result.otherCameras = otherCameras?.map(project)
        return result
    }
}

/// Keeps the camera baseline right when the screen is tilted, using the Mac's lid angle sensor.
///
/// While the lid moves the camera is not judged. Once it rests, every pose is moved by what the
/// geometry says. The camera's field of view is not published on the Mac, so it starts as a guess
/// and is worked out from how far the face really moved in the picture.
public struct LidCompensator: Sendable {
    public struct Config: Equatable, Sendable {
        /// The sensor reports whole degrees and can flicker by one, so smaller changes are ignored.
        public var moveDegrees: Double = 2
        /// Seconds the lid must rest before the baseline is moved.
        public var settleSeconds: TimeInterval = 1.5
        /// Nobody works with the lid further closed than this: it is being opened or shut.
        public var smallestWorkingAngle: Double = 60
        /// Only moves at least this big say anything useful about the field of view.
        public var learnDegrees: Double = 6
        /// Seconds of face readings averaged for that, with the AirPods saying the head is level.
        public var learnSeconds: TimeInterval = 4
        /// The same without AirPods.
        public var unvouchedSeconds: TimeInterval = 8
        /// Give up learning from a move after this long.
        public var learnTimeout: TimeInterval = 60
        /// Fields of view a laptop camera can have.
        public var fovRange: ClosedRange<Double> = 28...65

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        /// The lid came to rest at a new angle and the baseline was moved with it.
        case moved
        /// The field of view was worked out and the last move corrected with it.
        case refined
    }

    public static let defaultFieldOfView = 40.0

    public var config: Config
    /// Vertical, in degrees.
    public private(set) var fieldOfView: Double
    /// How many lid moves the field of view has been learned from. 0 means it is still a guess.
    public private(set) var learnedMoves: Int
    /// True while the lid is moving: the camera should not be judged.
    public private(set) var isMoving = false

    private var candidate: Double?
    private var restedFor: TimeInterval = 0
    private var lesson: Lesson?

    private struct Lesson: Sendable {
        var before: Baseline
        var to: Double
        var age: TimeInterval = 0
        var pose: Int?
        var y = 0.0
        var seconds: TimeInterval = 0
    }

    public init(fieldOfView: Double? = nil, learnedMoves: Int = 0, config: Config = Config()) {
        self.config = config
        self.fieldOfView = fieldOfView ?? Self.defaultFieldOfView
        self.learnedMoves = fieldOfView == nil ? 0 : learnedMoves
    }

    /// Call when the baseline is replaced (calibration, switching between sitting and standing).
    public mutating func reset() {
        isMoving = false
        candidate = nil
        restedFor = 0
        lesson = nil
    }

    /// - Parameters:
    ///   - lid: the lid angle in degrees, nil when there is no sensor or the camera is not in the lid.
    ///   - pose: which of the baseline's poses the face matches.
    ///   - vouched: whether the AirPods say the head is level; nil without AirPods.
    public mutating func update(
        lid: Double?, camera: CameraReading?, pose: Int?, vouched: Bool?,
        baseline: inout Baseline, dt: TimeInterval
    ) -> Event? {
        guard let lid, !baseline.cameraPoses.isEmpty else {
            reset()
            return nil
        }
        guard let settled = baseline.lidDegrees else {
            // Calibrated before lid angles were recorded: take it as it is now.
            if lid >= config.smallestWorkingAngle { baseline.lidDegrees = lid }
            return nil
        }

        if abs(lid - settled) >= config.moveDegrees {
            isMoving = true
            lesson = nil
            guard lid >= config.smallestWorkingAngle else {
                candidate = nil
                return nil
            }
            if let candidate, abs(lid - candidate) < config.moveDegrees {
                restedFor += dt
            } else {
                candidate = lid
                restedFor = 0
            }
            guard restedFor >= config.settleSeconds else { return nil }
            if abs(lid - settled) >= config.learnDegrees { lesson = Lesson(before: baseline, to: lid) }
            baseline = baseline.moved(toLid: lid, fov: fieldOfView)
            isMoving = false
            candidate = nil
            restedFor = 0
            return .moved
        }
        isMoving = false
        candidate = nil
        restedFor = 0
        return learn(camera: camera, pose: pose, vouched: vouched, baseline: &baseline, dt: dt)
    }

    /// Compares where the face went with where the geometry put it.
    private mutating func learn(
        camera: CameraReading?, pose: Int?, vouched: Bool?, baseline: inout Baseline, dt: TimeInterval
    ) -> Event? {
        guard var current = lesson else { return nil }
        current.age += dt
        guard current.age < config.learnTimeout else {
            lesson = nil
            return nil
        }
        if let camera, let pose, vouched != false, current.before.cameraPoses.indices.contains(pose) {
            if current.pose != pose {
                current.pose = pose
                current.y = 0
                current.seconds = 0
            }
            current.y += camera.faceCenterY * dt
            current.seconds += dt
        }
        lesson = current
        guard let index = current.pose,
              current.seconds >= (vouched == nil ? config.unvouchedSeconds : config.learnSeconds),
              let from = current.before.lidDegrees else { return nil }
        lesson = nil

        // Once known, only small corrections are believed: the rest is the person, not the camera.
        let range = learnedMoves == 0 ? config.fovRange
            : max(fieldOfView * 0.9, config.fovRange.lowerBound)...min(fieldOfView * 1.1, config.fovRange.upperBound)
        let seen = current.y / current.seconds
        let start = current.before.cameraPoses[index]
        var best = (fov: fieldOfView, error: Double.infinity)
        for fov in stride(from: range.lowerBound, through: range.upperBound, by: 0.25) {
            let error = abs(LidGeometry.project(start, from: from, to: current.to, fov: fov).faceCenterY - seen)
            if error < best.error { best = (fov, error) }
        }
        // No field of view explains it: the person moved too. Keep the geometry's answer.
        guard best.error < 0.01 else { return nil }

        fieldOfView = learnedMoves == 0 ? best.fov : fieldOfView * 0.7 + best.fov * 0.3
        learnedMoves += 1
        let corrected = current.before.moved(toLid: current.to, fov: best.fov)
        baseline.camera = corrected.camera
        if let others = corrected.otherCameras {
            // Poses learned since the move are already right.
            baseline.otherCameras = others + (baseline.otherCameras ?? []).dropFirst(others.count)
        }
        return .refined
    }
}
