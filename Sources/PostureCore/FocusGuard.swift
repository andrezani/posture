import Foundation

/// Spots deep work: facing the screen and using the Mac without a pause for a good while.
public struct FocusGuard: Sendable {
    /// Seconds of steady work before it counts.
    public var enterAfter: TimeInterval = 10 * 60
    /// Looking away for longer than this ends it.
    public var lookAwayTolerance: TimeInterval = 20
    /// No typing or pointing for longer than this ends it.
    public var idleTolerance: TimeInterval = 90
    /// Nudges are not held for longer than this in one go.
    public var longest: TimeInterval = 25 * 60

    public private(set) var isDeep = false
    private var steadyFor: TimeInterval = 0
    private var awayFor: TimeInterval = 0
    private var deepFor: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        isDeep = false
        steadyFor = 0
        awayFor = 0
        deepFor = 0
    }

    public mutating func update(atScreen: Bool, inputIdle: TimeInterval, dt: TimeInterval) {
        awayFor = atScreen ? 0 : awayFor + dt
        guard awayFor <= lookAwayTolerance, inputIdle <= idleTolerance else {
            reset()
            return
        }
        steadyFor += dt
        if isDeep {
            deepFor += dt
            if deepFor >= longest { reset() }
        } else if steadyFor >= enterAfter {
            isDeep = true
            deepFor = 0
        }
    }
}

/// Decides when an empty chair means the Mac should lock.
public struct WalkAwayLock: Sendable {
    public enum Output: Equatable, Sendable {
        case stay
        /// Counting down, with the whole seconds left.
        case warn(Int)
        case lock
    }

    /// Seconds with nobody seen and nothing touched before the countdown.
    public var waitSeconds: TimeInterval = 20
    public var warnSeconds: TimeInterval = 10
    /// Someone has to have been seen for this long first, so a covered camera never locks anyone out.
    public var seenSeconds: TimeInterval = 30

    private var seenFor: TimeInterval = 0
    private var goneFor: TimeInterval = 0

    public init() {}

    public mutating func reset() {
        seenFor = 0
        goneFor = 0
    }

    /// - Parameters:
    ///   - present: a face is in view, or AirPods are on a head that is not walking.
    ///   - inputIdle: seconds since the keyboard or pointer was last used.
    ///   - keepAwake: something is holding the display on: a film, a call, a presentation.
    public mutating func update(present: Bool, inputIdle: TimeInterval, keepAwake: Bool, dt: TimeInterval) -> Output {
        if present {
            seenFor = min(seenFor + dt, seenSeconds)
            goneFor = 0
            return .stay
        }
        guard seenFor >= seenSeconds, !keepAwake else {
            goneFor = 0
            return .stay
        }
        goneFor = min(goneFor + dt, max(0, inputIdle))
        if goneFor < waitSeconds { return .stay }
        let left = waitSeconds + warnSeconds - goneFor
        if left <= 0 {
            reset()
            return .lock
        }
        return .warn(Int(left.rounded(.up)))
    }
}
