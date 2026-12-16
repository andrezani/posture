import Foundation

/// Times how long the person has been at the desk without a real break, and says when to stand up.
///
/// A break is being away for a couple of minutes, or walking for a few seconds. Leaning out of
/// the camera's view for a moment is neither: the clock just waits.
public struct SittingTracker: Sendable {
    public struct Config: Equatable, Sendable {
        /// Seconds at the desk before the first reminder. Nil turns reminders off.
        public var remindAfter: TimeInterval? = 45 * 60
        /// Seconds between reminders while the person stays seated.
        public var repeatEvery: TimeInterval = 10 * 60
        /// Seconds away that count as a break.
        public var breakAway: TimeInterval = 120
        /// Seconds of walking that count as a break.
        public var breakWalking: TimeInterval = 20

        public init() {}
    }

    public struct Output: Equatable, Sendable {
        /// Length of the current stretch at the desk.
        public var sittingSeconds: TimeInterval
        public var shouldRemind: Bool
        /// Set on the update where a break is recognised: how long the stretch before it was.
        public var endedSit: TimeInterval?
        /// Past the reminder time and still sitting.
        public var isOverdue: Bool
    }

    /// AirPods shaking this hard (RMS, in g) with nobody in front of the camera means walking.
    public static let walkingMotion = 0.10

    public var config: Config

    private var sitting: TimeInterval = 0
    private var awayFor: TimeInterval = 0
    private var walkingFor: TimeInterval = 0
    private var remindedAt: TimeInterval?

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        sitting = 0
        awayFor = 0
        walkingFor = 0
        remindedAt = nil
    }

    /// - Parameters:
    ///   - present: someone is at the desk (a sensor sees them).
    ///   - walking: the AirPods say they are on the move.
    public mutating func update(present: Bool, walking: Bool, dt: TimeInterval) -> Output {
        guard dt > 0 else {
            return Output(sittingSeconds: sitting, shouldRemind: false, endedSit: nil, isOverdue: isOverdue)
        }

        if walking {
            walkingFor += dt
            awayFor += dt
        } else {
            walkingFor = max(0, walkingFor - dt)
            if present {
                sitting += dt
                awayFor = 0
            } else {
                awayFor += dt
            }
        }

        var endedSit: TimeInterval?
        if awayFor >= config.breakAway || walkingFor >= config.breakWalking {
            if sitting > 0 { endedSit = sitting }
            sitting = 0
            walkingFor = 0
            remindedAt = nil
        }

        var shouldRemind = false
        if present, !walking, let after = config.remindAfter, sitting >= after {
            if remindedAt.map({ sitting - $0 >= config.repeatEvery }) ?? true {
                shouldRemind = true
                remindedAt = sitting
            }
        }

        return Output(sittingSeconds: sitting, shouldRemind: shouldRemind, endedSit: endedSit, isOverdue: isOverdue)
    }

    private var isOverdue: Bool {
        config.remindAfter.map { sitting >= $0 } ?? false
    }
}
