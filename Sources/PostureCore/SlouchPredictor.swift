import Foundation

/// Sees a slouch coming, in two ways: from how long this person usually lasts after sitting
/// down, and from posture that is sinking right now.
public struct SlouchPredictor: Sendable {
    public enum Warning: Equatable, Sendable {
        /// They usually sink after about this many minutes.
        case usualTime(minutes: Int)
        /// Posture is drifting towards the limit.
        case sinking
    }

    /// Minutes after sitting down at which past slouches began, newest last. Saved.
    public private(set) var onsets: [Double]
    public static let keptOnsets = 30
    static let neededOnsets = 5

    /// How long before the usual time to speak up.
    public var lead: TimeInterval = 2 * 60
    /// Seconds between warnings about sinking.
    public var sinkingRepeat: TimeInterval = 10 * 60

    private var slouchedThisSit = false
    private var warnedThisSit = false
    private var sinceSinking: TimeInterval = .infinity
    private var smooth: Double?
    private var sinceSample: TimeInterval = 0
    private var samples: [Double] = []
    private static let sampleEvery: TimeInterval = 15
    private static let sampleCount = 12

    public init(onsets: [Double] = []) {
        self.onsets = onsets.suffix(Self.keptOnsets)
    }

    /// The usual time, when past slouches agree well enough to have one.
    public var usualMinutes: Double? {
        guard onsets.count >= Self.neededOnsets else { return nil }
        let sorted = onsets.sorted()
        func quantile(_ q: Double) -> Double { sorted[Int((Double(sorted.count - 1) * q).rounded())] }
        let median = quantile(0.5)
        // All over the place: there is no usual time.
        guard median >= 4, quantile(0.75) - quantile(0.25) <= max(10, median * 0.8) else { return nil }
        return median
    }

    /// - Parameters:
    ///   - sitting: seconds since sitting down.
    ///   - ratio: drift against the limit (1 = at the limit), nil when not judged.
    ///   - slouchConfirmed: true on the update where a lasting slouch is confirmed.
    public mutating func update(sitting: TimeInterval, ratio: Double?, slouchConfirmed: Bool, dt: TimeInterval) -> Warning? {
        sinceSinking += dt
        if sitting <= 0 {
            slouchedThisSit = false
            warnedThisSit = false
        }
        if slouchConfirmed {
            if !slouchedThisSit, sitting > 60 {
                onsets = (onsets + [sitting / 60]).suffix(Self.keptOnsets)
            }
            slouchedThisSit = true
        }
        guard let ratio else {
            smooth = nil
            samples = []
            sinceSample = 0
            return nil
        }
        let level = smooth.map { $0 + (ratio - $0) * (1 - exp(-dt / 20)) } ?? ratio
        smooth = level
        sinceSample += dt
        if sinceSample >= Self.sampleEvery {
            sinceSample = 0
            samples = (samples + [level]).suffix(Self.sampleCount)
        }
        guard ratio < 1 else { return nil }

        if !slouchedThisSit, !warnedThisSit, let usual = usualMinutes,
           sitting >= max(usual * 60 - lead, 60), sitting < usual * 60 + lead {
            warnedThisSit = true
            return .usualTime(minutes: Int(usual.rounded()))
        }

        if samples.count == Self.sampleCount, level >= 0.5, sinceSinking >= sinkingRepeat {
            // Straight line through the last three minutes.
            let n = Double(samples.count), meanX = (n - 1) / 2, meanY = samples.reduce(0, +) / n
            var top = 0.0, bottom = 0.0
            for (index, value) in samples.enumerated() {
                top += (Double(index) - meanX) * (value - meanY)
                bottom += (Double(index) - meanX) * (Double(index) - meanX)
            }
            let perSecond = top / bottom / Self.sampleEvery
            if perSecond > 0.0015, (1 - level) / perSecond <= 120 {
                sinceSinking = 0
                return .sinking
            }
        }
        return nil
    }
}
