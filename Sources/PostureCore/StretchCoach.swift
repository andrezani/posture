import Foundation

/// Where the head points, in degrees. From the AirPods, or the camera without them.
public struct HeadPose: Equatable, Sendable {
    public var roll: Double
    public var yaw: Double
    public var pitch: Double

    public init(roll: Double, yaw: Double, pitch: Double) {
        self.roll = roll
        self.yaw = yaw
        self.pitch = pitch
    }
}

/// Walks someone through a short neck stretch and checks they really do it.
///
/// Only how far the head goes matters, not which way is left: the two sensors disagree on that.
/// So a side exercise asks for one side, then the other.
public struct StretchCoach: Sendable {
    public enum Exercise: CaseIterable, Equatable, Sendable {
        case tilt, turn, chin

        public var title: String {
            switch self {
            case .tilt: "Ear to shoulder"
            case .turn: "Look over your shoulder"
            case .chin: "Chin to chest"
            }
        }

        /// Degrees that count as a stretch. Gentle on purpose.
        var target: Double {
            switch self {
            case .tilt: 18
            case .turn: 35
            case .chin: 18
            }
        }

        public var reps: Int { self == .chin ? 2 : 4 }
        var hasSides: Bool { self != .chin }

        func angle(_ pose: HeadPose, from zero: HeadPose) -> Double {
            func turned(_ a: Double, _ b: Double) -> Double {
                var d = (a - b).truncatingRemainder(dividingBy: 360)
                if d > 180 { d -= 360 } else if d < -180 { d += 360 }
                return d
            }
            switch self {
            case .tilt: return turned(pose.roll, zero.roll)
            case .turn: return turned(pose.yaw, zero.yaw)
            case .chin: return turned(pose.pitch, zero.pitch)
            }
        }
    }

    public enum Phase: Equatable, Sendable {
        /// Sit straight: the zero is being taken.
        case settling
        case go
        case hold
        /// Back to the middle.
        case back
        case done
    }

    public static let holdSeconds: TimeInterval = 3

    public private(set) var phase: Phase = .settling
    public private(set) var index = 0
    public private(set) var reps = 0
    /// -1...1: how far towards the target, and to which side.
    public private(set) var reach = 0.0
    /// 0...1 through the hold.
    public private(set) var held = 0.0
    /// The side the next rep has to go to; 0 while either will do.
    public private(set) var side = 0.0
    public private(set) var completed = 0

    private var zero: HeadPose?
    private var settled: (sum: HeadPose, seconds: TimeInterval) = (HeadPose(roll: 0, yaw: 0, pitch: 0), 0)

    public init() {}

    public var exercise: Exercise { Exercise.allCases[min(index, Exercise.allCases.count - 1)] }

    /// Moves on without finishing this one.
    public mutating func skip() { next() }

    private mutating func next() {
        index += 1
        reps = 0
        held = 0
        side = 0
        reach = 0
        phase = index >= Exercise.allCases.count ? .done : .go
    }

    /// Returns true when a rep was just completed.
    public mutating func update(pose: HeadPose?, dt: TimeInterval) -> Bool {
        guard phase != .done, let pose, dt > 0 else { return false }
        guard let zero else {
            settled.sum.roll += pose.roll * dt
            settled.sum.yaw += pose.yaw * dt
            settled.sum.pitch += pose.pitch * dt
            settled.seconds += dt
            if settled.seconds >= 1.5 {
                let s = settled.seconds
                zero = HeadPose(roll: settled.sum.roll / s, yaw: settled.sum.yaw / s, pitch: settled.sum.pitch / s)
                phase = .go
            }
            return false
        }

        let angle = exercise.angle(pose, from: zero)
        reach = max(-1, min(1, angle / exercise.target))
        switch phase {
        case .go, .hold:
            let rightWay = side == 0 || reach * side > 0
            // Once there, a little slack so the hold does not flicker.
            if rightWay, abs(reach) >= (phase == .hold ? 0.8 : 1) {
                phase = .hold
                held = min(1, held + dt / Self.holdSeconds)
                if held >= 1 {
                    reps += 1
                    completed += 1
                    side = exercise.hasSides ? (reach > 0 ? -1 : 1) : 0
                    held = 0
                    phase = .back
                    return true
                }
            } else {
                phase = .go
                held = 0
            }
        case .back:
            if abs(reach) < 0.4 {
                if reps >= exercise.reps { next() } else { phase = .go }
            }
        case .settling, .done:
            break
        }
        return false
    }
}
