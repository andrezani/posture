import Foundation

/// Turns a stream of assessments into a status and decides when to nudge.
///
/// A slouch has to last `nudgeDelay` before the first nudge, so glancing at the
/// keyboard does not beep. While it continues, a nudge repeats every `repeatInterval`.
public struct PostureMonitor: Sendable {
    public struct Config: Equatable, Sendable {
        /// Seconds of continuous bad posture before the first nudge.
        public var nudgeDelay: TimeInterval = 10
        /// Seconds between nudges while the slouch continues.
        public var repeatInterval: TimeInterval = 45
        /// Seconds of good posture needed to clear a slouch.
        public var recoverDelay: TimeInterval = 2
        /// Once bad, the drift must fall below this fraction of the limit to count as good again.
        public var exitFactor: Double = 0.85

        public init() {}
    }

    public struct Output: Equatable, Sendable {
        public var status: PostureStatus
        public var issues: [PostureIssue]
        public var shouldNudge: Bool
    }

    public var config: Config

    private var isBad = false
    private var badSince: TimeInterval?
    private var goodSince: TimeInterval?
    private var lastNudge: TimeInterval?

    public init(config: Config = Config()) {
        self.config = config
    }

    public mutating func reset() {
        isBad = false
        badSince = nil
        goodSince = nil
        lastNudge = nil
    }

    /// - Parameters:
    ///   - assessment: nil when nobody is in front of the sensors.
    ///   - now: a monotonic clock, in seconds.
    public mutating func update(assessment: Assessment?, now: TimeInterval) -> Output {
        guard let assessment else {
            reset()
            return Output(status: .away, issues: [], shouldNudge: false)
        }

        // Hysteresis: once bad, hovering just under the limit still counts as bad.
        let limit = isBad ? config.exitFactor : 1
        let overLimit = assessment.worstRatio >= limit

        if overLimit {
            goodSince = nil
            if !isBad {
                isBad = true
                badSince = now
            }
        } else if isBad {
            let since = goodSince ?? now
            goodSince = since
            if now - since >= config.recoverDelay {
                reset()
            }
        }

        guard isBad, let badSince else {
            return Output(status: .good, issues: [], shouldNudge: false)
        }

        let issues = assessment.issues(above: config.exitFactor)
        var shouldNudge = false
        if let lastNudge {
            shouldNudge = overLimit && now - lastNudge >= config.repeatInterval
        } else {
            shouldNudge = overLimit && now - badSince >= config.nudgeDelay
        }
        if shouldNudge { lastNudge = now }

        return Output(
            status: lastNudge == nil ? .slipping : .slouching,
            issues: issues,
            shouldNudge: shouldNudge
        )
    }
}
