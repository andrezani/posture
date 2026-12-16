import Foundation

/// Time spent upright and slouching on one calendar day.
public struct DayStats: Codable, Equatable, Sendable {
    /// One slice of the day, for the timeline.
    public struct Bucket: Codable, Equatable, Sendable {
        public var uprightSeconds: TimeInterval = 0
        public var slouchSeconds: TimeInterval = 0

        public init() {}

        public var trackedSeconds: TimeInterval { uprightSeconds + slouchSeconds }
        public var uprightFraction: Double? {
            trackedSeconds > 0 ? uprightSeconds / trackedSeconds : nil
        }
    }

    public static let bucketMinutes = 15
    public static let bucketsPerDay = 24 * 60 / bucketMinutes

    public var uprightSeconds: TimeInterval = 0
    public var slouchSeconds: TimeInterval = 0
    public var nudges: Int = 0
    /// Keyed by bucket index (0 = midnight to 00:15). Only buckets with tracked time are stored.
    public var buckets: [Int: Bucket] = [:]
    /// Seconds spent with each issue as the main one, keyed by `PostureIssue.rawValue`.
    public var issueSeconds: [String: TimeInterval] = [:]
    /// Times the person got up after sitting for a while.
    public var breaks: Int = 0
    /// Longest stretch at the desk without a break.
    public var longestSitSeconds: TimeInterval = 0
    /// Seconds with the neck bent more than 20 degrees from neutral (the band ergonomic
    /// checklists such as RULA score as high load).
    public var neckStrainSeconds: TimeInterval = 0

    // Eyes
    public var blinks: Int = 0
    /// Time the eyes were visible well enough to count blinks.
    public var blinkWatchSeconds: TimeInterval = 0
    public var eyeBreaks: Int = 0

    // Tension, keyed by `TensionKind.rawValue` or by app name
    public var tensionSeconds: [String: TimeInterval] = [:]
    public var tensionCounts: [String: Int] = [:]
    public var tensionByApp: [String: TimeInterval] = [:]
    /// Time at the Mac per app, so tension can be compared fairly.
    public var appSeconds: [String: TimeInterval] = [:]

    public var stretches: Int = 0
    public var focusSeconds: TimeInterval = 0

    public init() {}

    public var blinksPerMinute: Double? {
        blinkWatchSeconds >= 120 ? Double(blinks) / blinkWatchSeconds * 60 : nil
    }

    private enum CodingKeys: String, CodingKey {
        case uprightSeconds, slouchSeconds, nudges, buckets, issueSeconds, breaks, longestSitSeconds, neckStrainSeconds
        case blinks, blinkWatchSeconds, eyeBreaks, tensionSeconds, tensionCounts, tensionByApp, appSeconds, stretches, focusSeconds
    }

    // Days saved by older versions lack the newer fields.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uprightSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .uprightSeconds) ?? 0
        slouchSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .slouchSeconds) ?? 0
        nudges = try container.decodeIfPresent(Int.self, forKey: .nudges) ?? 0
        buckets = try container.decodeIfPresent([Int: Bucket].self, forKey: .buckets) ?? [:]
        issueSeconds = try container.decodeIfPresent([String: TimeInterval].self, forKey: .issueSeconds) ?? [:]
        breaks = try container.decodeIfPresent(Int.self, forKey: .breaks) ?? 0
        longestSitSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .longestSitSeconds) ?? 0
        neckStrainSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .neckStrainSeconds) ?? 0
        blinks = try container.decodeIfPresent(Int.self, forKey: .blinks) ?? 0
        blinkWatchSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .blinkWatchSeconds) ?? 0
        eyeBreaks = try container.decodeIfPresent(Int.self, forKey: .eyeBreaks) ?? 0
        tensionSeconds = try container.decodeIfPresent([String: TimeInterval].self, forKey: .tensionSeconds) ?? [:]
        tensionCounts = try container.decodeIfPresent([String: Int].self, forKey: .tensionCounts) ?? [:]
        tensionByApp = try container.decodeIfPresent([String: TimeInterval].self, forKey: .tensionByApp) ?? [:]
        appSeconds = try container.decodeIfPresent([String: TimeInterval].self, forKey: .appSeconds) ?? [:]
        stretches = try container.decodeIfPresent(Int.self, forKey: .stretches) ?? 0
        focusSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .focusSeconds) ?? 0
    }

    public var trackedSeconds: TimeInterval { uprightSeconds + slouchSeconds }

    /// Share of tracked time spent upright, 0...1. Nil before anything is tracked.
    public var uprightFraction: Double? {
        trackedSeconds > 0 ? uprightSeconds / trackedSeconds : nil
    }

    public static func bucketIndex(for date: Date, calendar: Calendar = .current) -> Int {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let minutes = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return min(minutes / bucketMinutes, bucketsPerDay - 1)
    }

    public mutating func add(seconds: TimeInterval, status: PostureStatus, bucket: Int? = nil, issue: PostureIssue? = nil) {
        guard seconds > 0 else { return }
        switch status {
        case .good:
            uprightSeconds += seconds
            if let bucket { buckets[bucket, default: Bucket()].uprightSeconds += seconds }
        case .slipping, .slouching:
            slouchSeconds += seconds
            if let bucket { buckets[bucket, default: Bucket()].slouchSeconds += seconds }
            if let issue { issueSeconds[issue.rawValue, default: 0] += seconds }
        case .away:
            break
        }
    }
}

/// Per-day stats keyed by local date ("2026-12-15"), trimmed to the most recent days.
public struct StatsHistory: Codable, Equatable, Sendable {
    public private(set) var days: [String: DayStats] = [:]
    public static let keptDays = 30

    public init() {}

    public static func key(for date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public func stats(on date: Date, calendar: Calendar = .current) -> DayStats {
        days[Self.key(for: date, calendar: calendar)] ?? DayStats()
    }

    public mutating func update(on date: Date, calendar: Calendar = .current, _ change: (inout DayStats) -> Void) {
        let key = Self.key(for: date, calendar: calendar)
        var day = days[key] ?? DayStats()
        change(&day)
        days[key] = day
        if days.count > Self.keptDays {
            for old in days.keys.sorted().dropLast(Self.keptDays) {
                days[old] = nil
            }
        }
    }
}
