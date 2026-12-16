import Foundation

/// What the camera sees of the person, in Vision's normalised image space
/// (0 = bottom of the frame, 1 = top).
///
/// The first group depends on where the camera is: move the laptop and they change.
/// The second group is measured against the person's own shoulders, so it does not.
public struct CameraReading: Equatable, Sendable {
    // Relative to the frame
    public var faceCenterY: Double
    /// Face box height as a fraction of the frame height. Grows when the head comes closer.
    public var faceHeight: Double
    /// Distance between the shoulders as a fraction of the frame height. Grows when the torso comes closer.
    public var shoulderWidth: Double?

    // Relative to the body
    /// How far the face sits above the shoulder line, in shoulder widths. Shrinks when slumping.
    public var neckRatio: Double?
    /// Face height in shoulder widths. Grows when the head pushes forward of the shoulders.
    public var headSizeRatio: Double?
    /// Angle of the line between the shoulders, in degrees.
    public var shoulderTiltDegrees: Double?

    // Where the face points
    public var yawDegrees: Double?
    public var rollDegrees: Double?
    /// Only used to follow stretches. Not part of the baseline.
    public var pitchDegrees: Double?

    public init(
        faceCenterY: Double,
        faceHeight: Double,
        shoulderWidth: Double? = nil,
        neckRatio: Double? = nil,
        headSizeRatio: Double? = nil,
        shoulderTiltDegrees: Double? = nil,
        yawDegrees: Double? = nil,
        rollDegrees: Double? = nil
    ) {
        self.faceCenterY = faceCenterY
        self.faceHeight = faceHeight
        self.shoulderWidth = shoulderWidth
        self.neckRatio = neckRatio
        self.headSizeRatio = headSizeRatio
        self.shoulderTiltDegrees = shoulderTiltDegrees
        self.yawDegrees = yawDegrees
        self.rollDegrees = rollDegrees
    }
}

/// Head attitude from the AirPods. Pitch is positive when looking up.
public struct HeadReading: Equatable, Sendable {
    public var pitchDegrees: Double
    public var rollDegrees: Double
    /// How much the head is being shaken about, as RMS acceleration in g. Walking is around 0.1.
    public var motion: Double
    /// Which way the head is turned, from an arbitrary start. Only used to follow stretches.
    public var yawDegrees: Double?

    public init(pitchDegrees: Double, rollDegrees: Double, motion: Double = 0, yawDegrees: Double? = nil) {
        self.yawDegrees = yawDegrees
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.motion = motion
    }
}

/// The "sitting tall" reference. Set by calibration, then kept current by `BaselineTuner`.
public struct Baseline: Codable, Equatable, Sendable {
    public struct Camera: Codable, Equatable, Sendable {
        public var faceCenterY: Double
        public var faceHeight: Double
        public var shoulderWidth: Double?
        public var neckRatio: Double?
        public var headSizeRatio: Double?
        public var shoulderTiltDegrees: Double?
        public var yawDegrees: Double?
        public var rollDegrees: Double?
        /// Seconds spent facing this way. When there are too many poses the least used one goes.
        public var usedSeconds: Double?

        public init(
            faceCenterY: Double,
            faceHeight: Double,
            shoulderWidth: Double? = nil,
            neckRatio: Double? = nil,
            headSizeRatio: Double? = nil,
            shoulderTiltDegrees: Double? = nil,
            yawDegrees: Double? = nil,
            rollDegrees: Double? = nil
        ) {
            self.faceCenterY = faceCenterY
            self.faceHeight = faceHeight
            self.shoulderWidth = shoulderWidth
            self.neckRatio = neckRatio
            self.headSizeRatio = headSizeRatio
            self.shoulderTiltDegrees = shoulderTiltDegrees
            self.yawDegrees = yawDegrees
            self.rollDegrees = rollDegrees
        }

        public init(_ reading: CameraReading) {
            self.init(
                faceCenterY: reading.faceCenterY,
                faceHeight: reading.faceHeight,
                shoulderWidth: reading.shoulderWidth,
                neckRatio: reading.neckRatio,
                headSizeRatio: reading.headSizeRatio,
                shoulderTiltDegrees: reading.shoulderTiltDegrees,
                yawDegrees: reading.yawDegrees,
                rollDegrees: reading.rollDegrees
            )
        }
    }

    public struct Head: Codable, Equatable, Sendable {
        public var pitchDegrees: Double
        public var rollDegrees: Double

        public init(pitchDegrees: Double, rollDegrees: Double) {
            self.pitchDegrees = pitchDegrees
            self.rollDegrees = rollDegrees
        }
    }

    /// How the person looks to the camera when facing the screen they calibrated at.
    public var camera: Camera?
    public var head: Head?
    /// The same person facing other screens: each is matched by how far the face is turned.
    public var otherCameras: [Camera]?
    /// The AirPods' zero as measured by the other earbud. Each bud sits differently in its ear.
    public var headsBySide: [String: Head]?
    /// Degrees the head is bent down in the calibrated working pose, against looking straight
    /// ahead with the chin level. Nil until the neutral step of calibration has been done.
    public var workingFlexion: Double?
    /// Lid angle the camera poses belong to. Nil without a lid sensor, or calibrated before it was used.
    public var lidDegrees: Double?

    public init(camera: Camera? = nil, head: Head? = nil) {
        self.camera = camera
        self.head = head
    }

    public var isEmpty: Bool { camera == nil && head == nil }

    // MARK: Screens

    /// Faces turned further than this from a known pose are facing a different screen.
    public static let poseTolerance = 14.0
    public static let maxPoses = 5

    /// Every known pose: the calibrated one first.
    public var cameraPoses: [Camera] {
        (camera.map { [$0] } ?? []) + (otherCameras ?? [])
    }

    /// The pose that matches how far the face is turned, or nil when it faces somewhere new.
    /// `current` is kept a little past the tolerance so the choice does not flicker at the edge.
    public func poseIndex(forYaw yaw: Double?, current: Int?, stickiness: Double = 5) -> Int? {
        let poses = cameraPoses
        guard !poses.isEmpty else { return nil }
        guard let yaw else { return current.flatMap { poses.indices.contains($0) ? $0 : nil } ?? 0 }
        if let current, poses.indices.contains(current),
           abs((poses[current].yawDegrees ?? yaw) - yaw) <= Self.poseTolerance + stickiness {
            return current
        }
        var best: (index: Int, distance: Double)?
        for (index, pose) in poses.enumerated() {
            let distance = abs((pose.yawDegrees ?? yaw) - yaw)
            if distance <= Self.poseTolerance, best.map({ distance < $0.distance }) ?? true {
                best = (index, distance)
            }
        }
        return best?.index
    }

    /// This baseline with only the given pose as its camera, for judging one direction.
    public func view(pose index: Int?) -> Baseline {
        var view = self
        let poses = cameraPoses
        view.camera = index.flatMap { poses.indices.contains($0) ? poses[$0] : nil }
        view.otherCameras = nil
        return view
    }

    /// Writes a pose back. A nil index adds a new one. Returns where it ended up.
    @discardableResult
    public mutating func store(pose: Camera, at index: Int?) -> Int {
        guard camera != nil else {
            camera = pose
            return 0
        }
        if index == 0 {
            camera = pose
            return 0
        }
        var others = otherCameras ?? []
        if let index, others.indices.contains(index - 1) {
            others[index - 1] = pose
            otherCameras = others
            return index
        }
        if others.count >= Self.maxPoses - 1,
           let leastUsed = others.indices.min(by: { (others[$0].usedSeconds ?? 0) < (others[$1].usedSeconds ?? 0) }) {
            others[leastUsed] = pose
            otherCameras = others
            return leastUsed + 1
        }
        others.append(pose)
        otherCameras = others
        return others.count
    }
}

/// Limits taken from the person's own slouch instead of the built-in guesses.
public struct PersonalLimits: Codable, Equatable, Sendable {
    public var headPitchDown: Double?
    public var neckDrop: Double?
    public var headForward: Double?
    public var drop: Double?
    public var leanIn: Double?

    public init() {}

    public var isEmpty: Bool {
        headPitchDown == nil && neckDrop == nil && headForward == nil && drop == nil && leanIn == nil
    }

    /// Sets each limit part of the way from sitting tall to the recorded slouch.
    ///
    /// A signal that barely moved between the two poses is not part of this person's slouch and
    /// keeps its standard limit. Limits stay within half to 1.6 times the standard, so one odd
    /// recording cannot make the app deaf or jumpy.
    public static func derive(
        tall: Baseline,
        slouchCamera: CameraReading?,
        slouchHead: HeadReading?,
        standard: Thresholds = Thresholds(),
        share: Double = 0.6
    ) -> PersonalLimits {
        var limits = PersonalLimits()
        guard let slouch = PostureEvaluator.assess(camera: slouchCamera, head: slouchHead, baseline: tall, thresholds: standard) else {
            return limits
        }
        func limit(_ movement: Double?, _ standardLimit: Double) -> Double? {
            guard let movement, movement >= standardLimit * 0.5 else { return nil }
            return min(max(movement * share, standardLimit * 0.5), standardLimit * 1.6)
        }
        limits.headPitchDown = limit(slouch.headPitchDelta.map { -$0 }, standard.headPitchDown)
        if slouch.slumpIsBodyRelative {
            limits.neckDrop = limit(slouch.slump, standard.neckDrop)
        } else {
            limits.drop = limit(slouch.slump, standard.drop)
        }
        limits.headForward = limit(slouch.headForward, standard.headForward)
        limits.leanIn = limit(slouch.lean, standard.leanIn)
        return limits
    }
}

public enum Sensitivity: String, Codable, CaseIterable, Sendable {
    case relaxed, normal, strict

    /// Multiplier applied to every threshold. Bigger = more tolerant.
    public var factor: Double {
        switch self {
        case .relaxed: 1.4
        case .normal: 1.0
        case .strict: 0.7
        }
    }

    public var label: String {
        switch self {
        case .relaxed: "Relaxed"
        case .normal: "Normal"
        case .strict: "Strict"
        }
    }
}

/// How far each measurement may drift from the baseline before it counts as bad posture.
public struct Thresholds: Equatable, Sendable {
    /// Head tilted down, in degrees (AirPods).
    public var headPitchDown: Double = 15
    /// Head tilted towards a shoulder, in degrees (AirPods, or the camera without them).
    public var headRoll: Double = 12
    /// Neck shortened by this fraction: the head sank towards the shoulders (camera, body-relative).
    public var neckDrop: Double = 0.13
    /// Head grew by this fraction against the shoulders: it moved forward of them (camera, body-relative).
    public var headForward: Double = 0.12
    /// Head dropped in the frame, in face heights (camera, when the shoulders are not visible).
    public var drop: Double = 0.22
    /// Came closer to the screen by this fraction (camera).
    public var leanIn: Double = 0.18
    /// Shoulder line rotated, in degrees (camera).
    public var shoulderTilt: Double = 8
    /// Face turned this far from the screen, in degrees: the camera stops judging. Not scaled by sensitivity.
    public var turnedAway: Double = 32
    /// The camera's own sideways-tilt reading is only believed when the face is turned less than this.
    public var cameraRollMaxYaw: Double = 10

    public init() {}

    public init(sensitivity: Sensitivity, personal: PersonalLimits? = nil) {
        if let personal {
            headPitchDown = personal.headPitchDown ?? headPitchDown
            neckDrop = personal.neckDrop ?? neckDrop
            headForward = personal.headForward ?? headForward
            drop = personal.drop ?? drop
            leanIn = personal.leanIn ?? leanIn
        }
        let f = sensitivity.factor
        headPitchDown *= f
        headRoll *= f
        neckDrop *= f
        headForward *= f
        drop *= f
        leanIn *= f
        shoulderTilt *= f
    }
}

public enum PostureIssue: String, CaseIterable, Sendable {
    case headDown, headTilted, slumping, headForward, leaningIn, shouldersUneven

    public var message: String {
        switch self {
        case .headDown: "Head tilted down"
        case .headTilted: "Head tilted sideways"
        case .slumping: "Slumping down"
        case .headForward: "Head pushed forward"
        case .leaningIn: "Leaning into the screen"
        case .shouldersUneven: "Shoulders uneven"
        }
    }

    public var advice: String {
        switch self {
        case .headDown: "Lift your chin, eyes on the horizon"
        case .headTilted: "Level your head"
        case .slumping: "Sit tall, lengthen your spine"
        case .headForward: "Tuck your chin, ears over shoulders"
        case .leaningIn: "Lean back from the screen"
        case .shouldersUneven: "Level your shoulders"
        }
    }

    /// Lower case, for use inside a sentence.
    public var phrase: String {
        switch self {
        case .headDown: "head tilted down"
        case .headTilted: "head tilted sideways"
        case .slumping: "slumping"
        case .headForward: "head pushed forward"
        case .leaningIn: "leaning into the screen"
        case .shouldersUneven: "uneven shoulders"
        }
    }
}

/// One evaluation of the current readings against the baseline.
public struct Assessment: Equatable, Sendable {
    /// Per-issue drift as a fraction of its threshold: 1.0 means exactly at the limit.
    public var ratios: [PostureIssue: Double]

    // Raw drifts, for display.
    public var headPitchDelta: Double?
    public var headRollDelta: Double?
    /// Fraction the head has sunk (positive = lower).
    public var slump: Double?
    /// True when `slump` was measured against the shoulders, not the frame.
    public var slumpIsBodyRelative = false
    /// Fraction the head has moved forward of the shoulders.
    public var headForward: Double?
    /// Fraction closer to the screen (negative = further).
    public var lean: Double?
    public var shoulderTiltDelta: Double?
    /// The face is turned away from the screen, so the camera was not judged.
    public var lookingAway = false

    /// Worst drift among the body-relative camera signals. Nil when none could be measured.
    /// These are trusted to say "posture is fine" when the other signals need re-zeroing.
    public var anchorRatio: Double?

    public init(ratios: [PostureIssue: Double]) {
        self.ratios = ratios
    }

    public var worstRatio: Double { ratios.values.max() ?? 0 }

    /// 100 = on the baseline, 50 = at the limit, 0 = twice past it.
    public var score: Int {
        Int((100 * (1 - min(worstRatio, 2) / 2)).rounded())
    }

    /// Issues at or beyond `level` (as a fraction of the threshold), worst first.
    public func issues(above level: Double = 1) -> [PostureIssue] {
        ratios
            .filter { $0.value >= level }
            .sorted { ($0.value, $0.key.rawValue) > ($1.value, $1.key.rawValue) }
            .map(\.key)
    }
}

public enum PostureStatus: String, Equatable, Sendable {
    /// Nobody in front of the sensors.
    case away
    case good
    /// Past a limit, but not yet for long enough to nudge.
    case slipping
    /// Past a limit long enough that a nudge has been sent.
    case slouching
}
