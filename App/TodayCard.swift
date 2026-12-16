import PostureCore
import SwiftUI

/// Today's numbers, a timeline of the day, and the last seven days.
struct TodayCard: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let today = model.today
        VStack(alignment: .leading, spacing: 10) {
            if let fraction = today.uprightFraction {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: fraction))
                    Text("upright today")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(Self.duration(today.trackedSeconds)) tracked")
                        Text("\(today.nudges) \(today.nudges == 1 ? "nudge" : "nudges")")
                    }
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                }
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    SectionLabel("Today")
                    Text("Your day will build up here as you work")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            DayRibbon(buckets: today.buckets, currentBucket: DayStats.bucketIndex(for: Date()))

            let week = model.recentDays(7)
            if week.dropLast().contains(where: { $0.stats.trackedSeconds > 0 }) {
                Divider().opacity(0.6)
                WeekBars(days: week)
            }
        }
        .card(fills: true)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

/// One bar per 15 minutes. Height is how much of the slot was tracked, colour is how upright it was.
struct DayRibbon: View {
    let buckets: [Int: DayStats.Bucket]
    let currentBucket: Int

    private static let perHour = 60 / DayStats.bucketMinutes

    /// Whole hours, at least eight of them, covering everything tracked today and the present.
    private var hours: Range<Int> {
        let currentHour = currentBucket / Self.perHour
        let firstHour = (buckets.keys.min() ?? currentBucket) / Self.perHour
        let lastHour = max(buckets.keys.max() ?? currentBucket, currentBucket) / Self.perHour
        var start = min(firstHour, currentHour)
        var end = lastHour + 1
        if end - start < 8 {
            end = min(24, start + 8)
            start = max(0, end - 8)
        }
        return start..<end
    }

    var body: some View {
        let hours = hours
        let range = (hours.lowerBound * Self.perHour)..<(hours.upperBound * Self.perHour)
        let labelStep = hours.count > 12 ? 3 : 2

        VStack(spacing: 4) {
            // Takes whatever height the panel has to spare.
            GeometryReader { geometry in
                HStack(alignment: .bottom, spacing: 1.5) {
                    ForEach(range, id: \.self) { index in
                        bar(for: buckets[index], isNow: index == currentBucket, height: geometry.size.height)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .bottom)
            }
            .frame(minHeight: 36, idealHeight: 44, maxHeight: .infinity)

            GeometryReader { geometry in
                let hourWidth = geometry.size.width / CGFloat(hours.count)
                ForEach(Array(hours), id: \.self) { hour in
                    if (hour - hours.lowerBound) % labelStep == 0 {
                        Text("\(hour)")
                            .font(.system(size: 9, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                            .position(x: CGFloat(hour - hours.lowerBound) * hourWidth + 6, y: 5)
                    }
                }
            }
            .frame(height: 10)
        }
        .accessibilityElement()
        .accessibilityLabel("Timeline of today's posture")
    }

    @ViewBuilder
    private func bar(for bucket: DayStats.Bucket?, isNow: Bool, height: CGFloat) -> some View {
        let slot = Double(DayStats.bucketMinutes * 60)
        if let bucket, let fraction = bucket.uprightFraction, bucket.trackedSeconds >= 20 {
            let fill = min(bucket.trackedSeconds / slot, 1)
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Quality.color(uprightFraction: fraction).gradient)
                .frame(height: 5 + max(0, height - 5) * fill)
                .frame(maxWidth: .infinity)
        } else {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(Color.primary.opacity(isNow ? 0.3 : 0.1))
                .frame(height: 3)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Seven small columns, one per day, filled by how upright the day was.
struct WeekBars: View {
    let days: [(date: Date, stats: DayStats)]

    private var average: Double? {
        let upright = days.reduce(0) { $0 + $1.stats.uprightSeconds }
        let tracked = days.reduce(0) { $0 + $1.stats.trackedSeconds }
        return tracked > 0 ? upright / tracked : nil
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                SectionLabel("7 days")
                Text(average.map { "\(Int(($0 * 100).rounded()))%" } ?? "–")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            Spacer(minLength: 12)
            HStack(alignment: .bottom, spacing: 9) {
                ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                    column(day.date, day.stats, isToday: index == days.count - 1)
                }
            }
        }
    }

    private func column(_ date: Date, _ stats: DayStats, isToday: Bool) -> some View {
        let fraction = stats.uprightFraction
        let height: CGFloat = 30
        return VStack(spacing: 3) {
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.primary.opacity(0.08))
                if let fraction {
                    Capsule()
                        .fill(Quality.color(uprightFraction: fraction).gradient)
                        .frame(height: max(8, height * fraction))
                }
            }
            .frame(width: 8, height: height)
            Text(date.formatted(.dateTime.weekday(.narrow)))
                .font(.system(size: 9, weight: isToday ? .bold : .medium))
                .foregroundStyle(isToday ? .primary : .tertiary)
        }
        .help(fraction.map {
            "\(date.formatted(.dateTime.weekday(.wide))): \(Int(($0 * 100).rounded()))% upright, \(TodayCard.duration(stats.trackedSeconds)) tracked"
        } ?? "\(date.formatted(.dateTime.weekday(.wide))): nothing tracked")
    }
}
