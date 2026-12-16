import Foundation

/// A pattern found in the saved history, phrased for the panel.
public struct Insight: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case trend(up: Bool)
        case worstHour
        case topIssue
        case longestSit
        case neckStrain
        case screenHeight
        case tension
        case eyes
    }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public enum Insights {
    /// Up to a few findings, most useful first. Empty until there is enough data to mean something.
    public static func generate(history: StatsHistory, now: Date, calendar: Calendar = .current) -> [Insight] {
        var result: [Insight] = []
        let thisWeek = days(0..<7, history: history, now: now, calendar: calendar)
        let lastWeek = days(7..<14, history: history, now: now, calendar: calendar)

        // This week against the one before.
        if let current = fraction(thisWeek, minimumSeconds: 3600),
           let previous = fraction(lastWeek, minimumSeconds: 3600) {
            let points = Int(((current - previous) * 100).rounded())
            if abs(points) >= 3 {
                result.append(Insight(
                    kind: .trend(up: points > 0),
                    text: "\(percent(current)) upright this week, \(points > 0 ? "up" : "down") \(abs(points)) points on last week"
                ))
            }
        }

        // The hour of the day that goes worst, over the last two weeks.
        var byHour: [Int: (upright: Double, slouch: Double)] = [:]
        for day in thisWeek + lastWeek {
            for (index, bucket) in day.buckets {
                let hour = index * DayStats.bucketMinutes / 60
                var entry = byHour[hour] ?? (0, 0)
                entry.upright += bucket.uprightSeconds
                entry.slouch += bucket.slouchSeconds
                byHour[hour] = entry
            }
        }
        let hours = byHour.filter { $0.value.upright + $0.value.slouch >= 30 * 60 }
        if hours.count >= 3 {
            let upright = hours.values.reduce(0) { $0 + $1.upright }
            let total = hours.values.reduce(0) { $0 + $1.upright + $1.slouch }
            let overall = upright / total
            let worst = hours.min { a, b in
                let fa = a.value.upright / (a.value.upright + a.value.slouch)
                let fb = b.value.upright / (b.value.upright + b.value.slouch)
                return (fa, a.key) < (fb, b.key)
            }
            if let worst {
                let share = worst.value.upright / (worst.value.upright + worst.value.slouch)
                if share <= overall - 0.08 {
                    result.append(Insight(
                        kind: .worstHour,
                        text: "You slump most around \(String(format: "%02d:00", worst.key)) (\(percent(share)) upright)"
                    ))
                }
            }
        }

        if let tension = tension(in: thisWeek) { result.append(tension) }

        // What goes wrong most often.
        var issueSeconds: [String: TimeInterval] = [:]
        for day in thisWeek {
            for (issue, seconds) in day.issueSeconds { issueSeconds[issue, default: 0] += seconds }
        }
        if let top = issueSeconds.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), top.value >= 5 * 60,
           let issue = PostureIssue(rawValue: top.key) {
            result.append(Insight(
                kind: .topIssue,
                text: "Most common this week: \(issue.phrase) (\(duration(top.value)))"
            ))
        }

        // Time with the neck well bent today.
        if let today = thisWeek.first, today.neckStrainSeconds >= 10 * 60 {
            result.append(Insight(
                kind: .neckStrain,
                text: "Neck bent past 20° for \(duration(today.neckStrainSeconds)) today"
            ))
        }

        // Sitting too long today.
        if let today = thisWeek.first, today.longestSitSeconds >= 60 * 60 {
            result.append(Insight(
                kind: .longestSit,
                text: "Longest stretch without a break today: \(duration(today.longestSitSeconds))"
            ))
        }

        return result
    }

    /// The app with clearly more tension than the rest, counting time spent in each.
    static func tension(in days: [DayStats]) -> Insight? {
        var apps: [String: (tense: Double, total: Double)] = [:]
        var kinds: [String: Double] = [:]
        for day in days {
            for (app, seconds) in day.appSeconds { apps[app, default: (0, 0)].total += seconds }
            for (app, seconds) in day.tensionByApp { apps[app, default: (0, 0)].tense += seconds }
            for (kind, seconds) in day.tensionSeconds { kinds[kind, default: 0] += seconds }
        }
        let tense = apps.values.reduce(0) { $0 + $1.tense }, total = apps.values.reduce(0) { $0 + $1.total }
        guard tense >= 120, total >= 3600,
              let top = kinds.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }).flatMap({ TensionKind(rawValue: $0.key) }) else { return nil }
        let candidates = apps.filter { $0.value.total >= 20 * 60 && $0.value.tense >= 60 }
        if let worst = candidates.max(by: { ($0.value.tense / $0.value.total, $0.key) < ($1.value.tense / $1.value.total, $1.key) }) {
            let rest = (tense: tense - worst.value.tense, total: total - worst.value.total)
            if rest.total >= 20 * 60 {
                let times = (worst.value.tense / worst.value.total) / max(rest.tense / rest.total, 0.001)
                if times >= 1.5 {
                    return Insight(kind: .tension, text: "\(worst.key) makes you tense: \(top.phrase), \(times >= 10 ? "10+" : String(format: "%.1f", times))× more than elsewhere")
                }
            }
        }
        return Insight(kind: .tension, text: "Tension this week: mostly \(top.phrase) (\(duration(kinds[top.rawValue] ?? 0)))")
    }

    /// Days counted back from today: offset 0 is today.
    private static func days(_ offsets: Range<Int>, history: StatsHistory, now: Date, calendar: Calendar) -> [DayStats] {
        offsets.compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: now).map { history.stats(on: $0, calendar: calendar) }
        }
    }

    private static func fraction(_ days: [DayStats], minimumSeconds: TimeInterval) -> Double? {
        let upright = days.reduce(0) { $0 + $1.uprightSeconds }
        let tracked = days.reduce(0) { $0 + $1.trackedSeconds }
        return tracked >= minimumSeconds ? upright / tracked : nil
    }

    private static func percent(_ fraction: Double) -> String {
        "\(Int((fraction * 100).rounded()))%"
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}
