import Foundation

/// Keeps the baseline current without the person recalibrating.
///
/// The camera's body-relative signals (neck length and head size against the shoulders) do not
/// change when the laptop moves or the AirPods are put back in, so they act as the anchor.
/// While they say the posture is fine, everything else is re-zeroed against them:
///
/// - AirPods that come back after a gap sit differently in the ears, so their zero is taken again.
/// - Signals the baseline does not have yet (a sensor added later, an older calibration) are learned.
/// - Small offsets are followed slowly; a lasting change of distance counts as the desk having moved.
///
/// The anchors themselves are never adjusted, so a slow slide into a slouch is not learned.
public struct BaselineTuner: Sendable {
    public struct Config: Equatable, Sendable {
        /// Seconds for a small offset to be mostly absorbed.
        public var driftTimeConstant: TimeInterval = 300
        /// Seconds of calm readings needed to take a new zero.
        public var syncSeconds: TimeInterval = 3
        /// Seconds a change of distance must last, with a straight spine, to count as a new setup.
        public var setupMovedSeconds: TimeInterval = 120
        /// Below this fraction of its limit a signal counts as calm.
        public var calmRatio: Double = 0.5
        /// A signal only drifts while it is below this fraction of its limit.
        public var driftRatio: Double = 0.6
        /// AirPods missing for this long are treated as taken out and put back.
        public var reseatGap: TimeInterval = 5
        /// How long to wait for the camera to vouch for the posture before trusting the old zero.
        public var syncPatience: TimeInterval = 10

        public init() {}
    }

    public enum Event: Equatable, Sendable {
        /// The AirPods' zero was taken again.
        case headSynced
        /// The camera was not in the baseline and has been added.
        case cameraLearned
        /// Body-relative signals were missing from the baseline and have been added.
        case bodyLearned
        /// The distance to the screen changed for good; the frame-relative zero moved with it.
        case setupMoved
    }

    public var config: Config

    /// True while the AirPods are back in but not yet re-zeroed. They should not be judged meanwhile.
    public private(set) var headNeedsSync = false

    private var headGap: TimeInterval = .infinity
    private var headWait: TimeInterval = 0
    private var headSum = (pitch: 0.0, roll: 0.0, seconds: 0.0)
    private var learned: [CameraField: (sum: Double, seconds: Double)] = [:]
    private var movedFor: TimeInterval = 0

    public init(config: Config = Config()) {
        self.config = config
    }

    /// Call after a manual calibration: the baseline is fresh, nothing needs re-zeroing.
    public mutating func noteCalibrated() {
        headNeedsSync = false
        headGap = 0
        headWait = 0
        headSum = (0, 0, 0)
        learned = [:]
        movedFor = 0
    }

    /// The AirPods' zero is no longer trusted (a different earbud took over): take it again.
    public mutating func requestHeadSync() {
        headNeedsSync = true
        headWait = 0
        headSum = (0, 0, 0)
    }

    /// The camera is now being judged against a different pose: forget what was being gathered.
    public mutating func noteViewChanged() {
        learned = [:]
        movedFor = 0
        headSum = (0, 0, 0)
    }

    /// Feed the current readings. Adjusts `baseline` in place and reports anything notable.
    ///
    /// - Parameter tunesHead: false when facing a screen other than the calibrated one. The
    ///   AirPods' zero belongs to the calibrated pose and must not be re-taken looking elsewhere.
    public mutating func update(
        camera: CameraReading?,
        head: HeadReading?,
        baseline: inout Baseline,
        thresholds: Thresholds,
        tunesHead: Bool = true,
        dt: TimeInterval
    ) -> [Event] {
        guard dt > 0, !baseline.isEmpty else { return [] }
        var events: [Event] = []

        // AirPods back after a gap.
        if head != nil {
            if headGap >= config.reseatGap, baseline.head != nil {
                headNeedsSync = true
                headWait = 0
                headSum = (0, 0, 0)
            }
            headGap = 0
        } else {
            headGap += dt
        }

        let assessment = PostureEvaluator.assess(
            camera: camera, head: headNeedsSync ? nil : head, baseline: baseline, thresholds: thresholds)
        let lookingAway = assessment?.lookingAway ?? false
        /// What the anchors say: true = fine, false = slouching, nil = cannot tell.
        let anchorsCalm: Bool? = lookingAway ? nil : assessment?.anchorRatio.map { $0 < config.calmRatio }
        let everythingCalm = assessment.map {
            !$0.ratios.isEmpty && !lookingAway && $0.worstRatio < config.calmRatio
        } ?? false

        /// The AirPods vouching for the posture, when the camera's body signals cannot.
        let headCalm = !headNeedsSync && head != nil && baseline.head != nil && assessment.map {
            ($0.ratios[.headDown] ?? 1) < config.calmRatio && ($0.ratios[.headTilted] ?? 1) < config.calmRatio
        } ?? false

        // Take the AirPods' zero from a moment the camera vouches for.
        if let head, headNeedsSync || baseline.head == nil {
            switch tunesHead ? anchorsCalm : nil {
            case true?:
                headSum.pitch += head.pitchDegrees * dt
                headSum.roll += head.rollDegrees * dt
                headSum.seconds += dt
                if headSum.seconds >= config.syncSeconds {
                    baseline.head = .init(pitchDegrees: headSum.pitch / headSum.seconds,
                                          rollDegrees: headSum.roll / headSum.seconds)
                    headNeedsSync = false
                    headSum = (0, 0, 0)
                    events.append(.headSynced)
                }
            case false?:
                // Slouching right now: wait for a better moment.
                headSum = (0, 0, 0)
            case nil:
                headSum = (0, 0, 0)
                if headNeedsSync {
                    // No camera to check against. Without one at all, the old zero is all there is.
                    headWait += camera == nil ? config.syncPatience : dt
                    if headWait >= config.syncPatience { headNeedsSync = false }
                }
            }
        }

        // Learn what the baseline lacks, while everything that can be judged is calm.
        if let camera, everythingCalm {
            let missing = CameraField.allCases.filter { field in
                baseline.camera.map { field.value(in: $0) == nil } ?? true
            }
            for field in missing {
                guard let value = field.value(in: camera) else { continue }
                var entry = learned[field] ?? (0, 0)
                entry.sum += value * dt
                entry.seconds += dt
                learned[field] = entry
            }
            let ready = learned.filter { $0.value.seconds >= config.syncSeconds }
            if var existing = baseline.camera {
                if !ready.isEmpty {
                    for (field, entry) in ready {
                        field.set(entry.sum / entry.seconds, in: &existing)
                        learned[field] = nil
                    }
                    baseline.camera = existing
                    events.append(.bodyLearned)
                }
            } else if let y = ready[.faceCenterY], let height = ready[.faceHeight] {
                var new = Baseline.Camera(faceCenterY: y.sum / y.seconds, faceHeight: height.sum / height.seconds)
                for (field, entry) in learned where entry.seconds >= config.syncSeconds / 2 {
                    field.set(entry.sum / entry.seconds, in: &new)
                }
                baseline.camera = new
                learned = [:]
                events.append(.cameraLearned)
            }
        } else {
            learned = [:]
        }

        // Follow small offsets, and notice a desk that moved, only while something vouches for the
        // posture: the camera's body signals, or the AirPods when the shoulders are out of view.
        if anchorsCalm == true || (anchorsCalm == nil && headCalm && !lookingAway),
           let camera, var base = baseline.camera, let assessment {
            let follow = 1 - exp(-dt / config.driftTimeConstant)
            let leanRatio = assessment.ratios[.leaningIn] ?? 0

            if leanRatio >= 1 {
                movedFor += dt
                if movedFor >= config.setupMovedSeconds {
                    base.faceCenterY = camera.faceCenterY
                    base.faceHeight = camera.faceHeight
                    if let width = camera.shoulderWidth { base.shoulderWidth = width }
                    movedFor = 0
                    events.append(.setupMoved)
                }
            } else {
                movedFor = max(0, movedFor - dt)
                if leanRatio < config.driftRatio {
                    base.faceCenterY += (camera.faceCenterY - base.faceCenterY) * follow
                    base.faceHeight += (camera.faceHeight - base.faceHeight) * follow
                    if let width = camera.shoulderWidth, let baseWidth = base.shoulderWidth {
                        base.shoulderWidth = baseWidth + (width - baseWidth) * follow
                    }
                }
            }
            baseline.camera = base

            // The AirPods' zero only follows the camera's body signals, never itself.
            if tunesHead, anchorsCalm == true, !headNeedsSync, let head, var headBase = baseline.head,
               (assessment.ratios[.headDown] ?? 0) < config.driftRatio,
               (assessment.ratios[.headTilted] ?? 0) < config.driftRatio {
                headBase.pitchDegrees += (head.pitchDegrees - headBase.pitchDegrees) * follow
                headBase.rollDegrees += (head.rollDegrees - headBase.rollDegrees) * follow
                baseline.head = headBase
            }
        } else {
            movedFor = max(0, movedFor - dt)
        }

        return events
    }
}

private enum CameraField: CaseIterable, Sendable {
    case faceCenterY, faceHeight, shoulderWidth, neckRatio, headSizeRatio, shoulderTilt, yaw, roll

    func value(in reading: CameraReading) -> Double? {
        switch self {
        case .faceCenterY: reading.faceCenterY
        case .faceHeight: reading.faceHeight
        case .shoulderWidth: reading.shoulderWidth
        case .neckRatio: reading.neckRatio
        case .headSizeRatio: reading.headSizeRatio
        case .shoulderTilt: reading.shoulderTiltDegrees
        case .yaw: reading.yawDegrees
        case .roll: reading.rollDegrees
        }
    }

    func value(in baseline: Baseline.Camera) -> Double? {
        switch self {
        case .faceCenterY: baseline.faceCenterY
        case .faceHeight: baseline.faceHeight
        case .shoulderWidth: baseline.shoulderWidth
        case .neckRatio: baseline.neckRatio
        case .headSizeRatio: baseline.headSizeRatio
        case .shoulderTilt: baseline.shoulderTiltDegrees
        case .yaw: baseline.yawDegrees
        case .roll: baseline.rollDegrees
        }
    }

    func set(_ value: Double, in baseline: inout Baseline.Camera) {
        switch self {
        case .faceCenterY: baseline.faceCenterY = value
        case .faceHeight: baseline.faceHeight = value
        case .shoulderWidth: baseline.shoulderWidth = value
        case .neckRatio: baseline.neckRatio = value
        case .headSizeRatio: baseline.headSizeRatio = value
        case .shoulderTilt: baseline.shoulderTiltDegrees = value
        case .yaw: baseline.yawDegrees = value
        case .roll: baseline.rollDegrees = value
        }
    }
}

/// Tells AirPods on a head from AirPods lying on the desk.
///
/// A head is never perfectly still: breathing alone moves it. Earbuds on a desk do not move at
/// all, and usually lie at an angle no neck could hold.
public struct WornDetector: Sendable {
    public struct Config: Equatable, Sendable {
        /// Seconds of history looked at.
        public var window: TimeInterval = 8
        /// Pitch and roll both staying within this many degrees for the whole window means "on the desk".
        public var stillRange: Double = 0.12
        /// Sideways tilt from the baseline beyond which no one is sitting like that.
        public var maxRoll: Double = 55
        public var maxPitchDown: Double = 75
        public var maxPitchUp: Double = 65

        public init() {}
    }

    public var config: Config
    public private(set) var isWorn = true

    private var samples: [(time: TimeInterval, pitch: Double, roll: Double)] = []

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        samples = []
        isWorn = true
    }

    /// Feed every raw sample (not smoothed: smoothing hides the small movements this looks for).
    @discardableResult
    public mutating func add(pitch: Double, roll: Double, at time: TimeInterval, baseline: Baseline.Head?) -> Bool {
        if let last = samples.last, time < last.time { samples = [] }
        samples.append((time, pitch, roll))
        let cutoff = time - config.window
        if let firstKept = samples.firstIndex(where: { $0.time >= cutoff }), firstKept > 0 {
            samples.removeFirst(firstKept)
        }

        if let baseline {
            let pitchDelta = pitch - baseline.pitchDegrees
            if abs(roll - baseline.rollDegrees) > config.maxRoll
                || pitchDelta < -config.maxPitchDown || pitchDelta > config.maxPitchUp {
                isWorn = false
                return false
            }
        }

        guard let first = samples.first, time - first.time >= config.window * 0.9 else {
            // Not enough history to call it still. Movement is what proves a head.
            if !isWorn, range(\.pitch) > config.stillRange || range(\.roll) > config.stillRange { isWorn = true }
            return isWorn
        }
        isWorn = range(\.pitch) > config.stillRange || range(\.roll) > config.stillRange
        return isWorn
    }

    private func range(_ keyPath: KeyPath<(time: TimeInterval, pitch: Double, roll: Double), Double>) -> Double {
        var low = Double.infinity, high = -Double.infinity
        for sample in samples {
            let value = sample[keyPath: keyPath]
            low = min(low, value)
            high = max(high, value)
        }
        return samples.isEmpty ? 0 : high - low
    }
}
