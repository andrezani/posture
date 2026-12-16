import Foundation

/// How blurred the screen is: creeps up while a slouch lasts, clears as soon as it ends.
public struct ScreenBlurRamp: Sendable {
    /// Seconds of slouching before anything shows, so a glance down does nothing.
    public var grace: TimeInterval = 4
    /// Seconds from clear to fully blurred.
    public var rise: TimeInterval = 20
    /// Seconds from fully blurred to clear.
    public var fall: TimeInterval = 0.8
    /// Never fully opaque: the screen stays just readable.
    public var maximum = 0.9

    public private(set) var level = 0.0
    private var badFor: TimeInterval = 0

    public init() {}

    public mutating func update(isBad: Bool, allowed: Bool, dt: TimeInterval) -> Double {
        if isBad, allowed {
            badFor += dt
            if badFor > grace { level = min(maximum, level + maximum * dt / rise) }
        } else {
            badFor = 0
            level = max(0, level - maximum * dt / fall)
        }
        return level
    }
}
